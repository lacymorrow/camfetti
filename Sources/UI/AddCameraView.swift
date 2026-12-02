import SwiftUI

/// Adding a camera ends with live video in the sheet, so what you add is proven to work.
struct AddCameraView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let finder: CameraFinder
    var start: AddStart = .pick

    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var name = ""
    @State private var picked: FoundCamera?
    @State private var testing = false
    @State private var errorText: String?
    @State private var result: CameraProber.Result?
    @State private var preview: LiveStream?
    @State private var showsAddress = false
    /// What the found camera has said about each login tried on it. Memory only.
    @State private var check = SignInCheck()
    /// The camera as the last accepted login found it, ready to add.
    @State private var verified: CameraProber.Result?
    /// Bumped whenever the person leaves a camera, so a late answer can't land on the wrong screen.
    @State private var session = 0
    /// The person asked to check while the saved password was still out; check theirs when it's back.
    @State private var checkWhenFree = false
    @State private var quietNote = ""
    /// The person tapped Add on a password not checked yet: check it, then add if the camera takes it.
    @State private var addWhenVerified = false

    private var candidates: [FoundCamera] {
        finder.found.filter { !model.store.contains(host: $0.host) }
    }

    /// Cameras still to add come first; ones already in the app follow, checked.
    private var listed: [FoundCamera] {
        candidates + finder.found.filter { model.store.contains(host: $0.host) }
    }

    /// The typing form opens on its own when there's nothing to tap instead.
    private var addressOpen: Bool {
        showsAddress || finder.isBlocked || (candidates.isEmpty && !finder.isSearching)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let result {
                    previewStep(result)
                } else if let picked {
                    signInStep(picked)
                } else {
                    pickStep
                }
            }
            .navigationTitle(result != nil ? "Looks Good" : "Add Camera")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if picked != nil, result == nil, case .pick = start {
                        Button("Back") { leave(); picked = nil; password = "" }
                    } else {
                        Button("Cancel") { preview?.stop(); dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if let result {
                        Button("Add") { save(result) }
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("saveCameraButton")
                    } else if let picked {
                        addButton(picked)
                    }
                }
            }
        }
        .onAppear {
            finder.start()
            switch start {
            case .pick: break
            case .address: showsAddress = true
            case .camera(let camera): pick(camera)
            }
        }
        .onDisappear { preview?.stop() }
    }

    // MARK: Step 1, pick or type

    private var pickStep: some View {
        Form {
            if finder.isBlocked {
                Section { LocalNetworkNote() }
            } else {
                Section {
                    ForEach(listed) { camera in
                        FoundCameraRow(camera: camera, others: finder.found,
                                       addedAs: model.store.camera(host: camera.host)?.name) { pick(camera) }
                    }
                    if finder.isSearching {
                        HStack(spacing: Theme.Space.sm) {
                            ProgressView()
                            Text("Looking on your Wi-Fi").foregroundStyle(Theme.secondaryText)
                        }
                    } else if finder.found.isEmpty {
                        Text("No cameras found on this Wi-Fi.").foregroundStyle(Theme.secondaryText)
                    }
                } header: {
                    Text("On Your Wi-Fi")
                } footer: {
                    if !finder.isSearching {
                        HStack {
                            #if !os(tvOS)
                            FindHelpLink()
                            #endif
                            Spacer()
                            Button("Search Again") { finder.searchAgain() }
                                .font(Theme.footnoteFont)
                                .accessibilityIdentifier("searchAgainButton")
                        }
                    }
                }
            }
            if addressOpen {
                Section {
                    TextField("Address or rtsp:// link", text: $address)
                        .plainTextEntry(url: true)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("addressField")
                    TextField("Username", text: $username)
                        .plainTextEntry()
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("usernameField")
                    SecureField("Password", text: $password)
                        .accessibilityIdentifier("passwordField")
                    testButton {
                        run(.init(address: address, username: username, password: password))
                    }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || testing)
                } header: {
                    Text("Add by Address")
                } footer: {
                    Text(errorText ?? "Works with Thingino, ONVIF and RTSP cameras. CamFetti figures out the rest.")
                        .foregroundStyle(Theme.noteColor(isError: errorText != nil))
                }
            } else {
                Section {
                    Button("Add by Address") { showsAddress = true }
                        .accessibilityIdentifier("showAddressButton")
                }
            }
        }
    }

    // MARK: Step 2, sign in to a found camera, see it, add it

    /// Everything happens on this one screen: the picture appears above the fields as soon as a
    /// login works, and nothing moves or closes until the person taps Add.
    private func signInStep(_ camera: FoundCamera) -> some View {
        let login = login(for: camera)
        let status = check.status(for: login)
        let busy = checkWhenFree || status == .checking || status == .tryingSaved
        // A camera that signs in by itself never shows a password row. It appears only when the
        // camera needs one: the guess missed, or the picture works but the controls don't yet.
        let asksPassword = !camera.isThingino || checkWhenFree
            || !(status == .tryingSaved || (status == .verified && verified?.apiKey != nil))
        return Form {
            Section {
                signInPreview(waiting: busy ? note(status, camera: camera) : nil)
                    .listRowInsets(EdgeInsets())
            }
            Section {
                LabeledContent("Name") {
                    TextField("Camera name", text: $name)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("nameField")
                }
                LabeledContent("Address", value: camera.host)
                if !camera.isThingino {
                    LabeledContent("Username") {
                        TextField("Username", text: $username)
                            .multilineTextAlignment(.trailing)
                            .plainTextEntry()
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("usernameField")
                    }
                }
                if asksPassword {
                    LabeledContent(camera.isThingino ? "Web Password" : "Password") {
                        SecureField("Required", text: $password)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("passwordField")
                            .onSubmit { checkPassword(camera) }
                    }
                }
            } footer: {
                if !busy {
                    Text(note(status, camera: camera))
                        .foregroundStyle(Theme.noteColor(isError: Self.isError(status)))
                        .accessibilityIdentifier("signInNote")
                }
            }
        }
        .animation(.default, value: asksPassword)
    }

    /// The picture, or what the app is doing to get it. `waiting` says so in words under the spinner.
    private func signInPreview(waiting: String?) -> some View {
        ZStack {
            Rectangle().fill(Theme.tileBackground)
            if let preview {
                VideoSurface(stream: preview, fill: false)
            }
            if let waiting {
                VStack(spacing: 10) {
                    ProgressView().tint(Theme.onVideo)
                    Text(waiting).font(.footnote).foregroundStyle(Theme.onVideo)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("signInNote")
                }
                .padding(.horizontal)
            } else if preview != nil && preview?.phase != .live {
                ProgressView().tint(Theme.onVideo)
            } else if preview == nil {
                Image(systemName: "video").font(.title2).foregroundStyle(Theme.onVideo.opacity(Theme.dimmedOpacity))
                    .accessibilityHidden(true)
            }
        }
        .frame(height: Theme.signInPreviewHeight)
        .accessibilityIdentifier("previewVideo")
    }

    /// The one action, top right. Ready as soon as the picture works, so a camera on its saved or
    /// default password adds without typing. A different password in the field is checked once first.
    @ViewBuilder private func addButton(_ camera: FoundCamera) -> some View {
        let login = login(for: camera)
        let status = check.status(for: login)
        let busy = addWhenVerified || checkWhenFree || status == .checking
        let typedSomething = !(camera.isThingino && password.isEmpty)
        let canAdd: Bool = switch status {
        case .verified: true
        case .rejected: false
        case .tryingSaved: false
        case .checking: false
        case .ready, .failed: typedSomething && check.canCheck(login)
        }
        if busy {
            ProgressView().accessibilityLabel("Checking")
        } else {
            Button("Add") { addTapped(camera) }
                .fontWeight(.semibold)
                .disabled(!canAdd)
                .accessibilityIdentifier("saveCameraButton")
        }
    }

    private func note(_ status: SignInCheck.Status, camera: FoundCamera) -> String {
        if checkWhenFree { return "Checking with the camera." }
        switch status {
        case .checking: return "Checking with the camera."
        case .tryingSaved: return quietNote
        case .verified: return verified.map(Self.verifiedNote) ?? "Signed in."
        case .rejected: return Self.words(for: .wrongPassword, asksUsername: !camera.isThingino)
        case .failed(let failure): return Self.words(for: failure, asksUsername: !camera.isThingino)
        case .ready:
            return verified == nil ? Self.loginHint(for: camera) : "Tap Add to sign in with this password instead."
        }
    }

    static func isError(_ status: SignInCheck.Status) -> Bool {
        switch status {
        case .rejected, .failed: true
        default: false
        }
    }

    static func verifiedNote(_ result: CameraProber.Result) -> String {
        if result.camera.kind == .thingino && result.apiKey == nil {
            return "Live video works. Add the camera's web password to use day/night and pan, here or later in Details."
        }
        if result.password == "thingino" || result.password == "root" || result.webPassword == "root" {
            return "Signed in. This camera still uses its default password. You can change it on the camera's web page."
        }
        return "Signed in."
    }

    private func testButton(perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack {
                Text(testing ? "Connecting" : "Connect").fontWeight(.semibold)
                if testing { Spacer(); ProgressView() }
            }
        }
        .accessibilityIdentifier("connectButton")
    }

    // MARK: Step 3 for a typed address: see it, name it, add it

    private func previewStep(_ result: CameraProber.Result) -> some View {
        Form {
            Section {
                ZStack {
                    Rectangle().fill(Theme.tileBackground)
                    if let preview {
                        VideoSurface(stream: preview, fill: false)
                        if preview.phase != .live { ProgressView().tint(Theme.onVideo) }
                    }
                }
                .aspectRatio(Theme.tileAspect, contentMode: .fit)
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("previewVideo")
            }
            Section {
                TextField("Name", text: $name)
                    .accessibilityIdentifier("nameField")
            } footer: {
                if result.camera.kind == .thingino && result.apiKey == nil {
                    Text("Live video works. Add the camera's web password in Details to use day/night and pan.")
                } else if result.password == "thingino" || result.password == "root" {
                    Text("This camera still uses its default password. You can change it on the camera's web page.")
                }
            }
        }
    }

    // MARK: Logic

    private func pick(_ camera: FoundCamera) {
        leave()
        picked = camera
        errorText = nil
        name = camera.name
        username = camera.brand == "Reolink" || camera.brand == "Hikvision" || camera.brand == "Dahua" || camera.brand == "Amcrest" ? "admin" : ""
        password = ""
        let known = camera.brand.flatMap { model.lastLogin[$0] }
        if let known, !camera.isThingino {
            username = known.username
            password = known.password
        }
        // A second Thingino camera usually shares the first one's password (saved in the Keychain),
        // and a fresh one uses root. One quiet try saves typing; a miss just leaves the field empty.
        // Either way the screen stays put: a working guess shows the picture and waits for Add.
        if camera.isThingino {
            let saved = model.savedCameraPasswords.first
            password = saved ?? known?.password ?? "root"
            #if DEBUG
            // `-quietGuess <password>` swaps the first guess, for screenshots of a guess that misses.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-quietGuess"), i + 1 < args.count { password = args[i + 1] }
            #endif
            quietNote = saved != nil ? "Trying the password your other camera uses."
                : known != nil ? "Trying the password you just used." : "Trying the camera's default password."
            var attempt = input(for: camera)
            attempt.fallbackToDefaultStream = true
            probe(attempt, login: login(for: camera), camera: camera, quiet: true)
        }
    }

    /// Forgets the camera on screen. Logins it refused stay refused.
    private func leave() {
        session += 1
        check.abandon()
        checkWhenFree = false
        addWhenVerified = false
        verified = nil
        preview?.stop()
        preview = nil
    }

    private func login(for camera: FoundCamera) -> SignInCheck.Login {
        .init(host: camera.host, username: camera.isThingino ? "" : username, password: password)
    }

    private func input(for camera: FoundCamera) -> CameraProber.Input {
        .init(address: camera.host, username: username, password: password, isThingino: camera.isThingino,
              httpPort: camera.httpPort, streamer: camera.streamer, name: camera.name)
    }

    /// The person's own try: their exact login, once. Thingino checks the web login (which mints the
    /// API key) and then the video login; other cameras check the video login.
    private func checkPassword(_ camera: FoundCamera) {
        let login = login(for: camera)
        if let out = check.inFlight {
            if check.inFlightIsQuiet && out != login && !check.rejected.contains(login) { checkWhenFree = true }
            return
        }
        guard check.canCheck(login), !(camera.isThingino && password.isEmpty) else { return }
        probe(input(for: camera), login: login, camera: camera, quiet: false)
    }

    private func probe(_ input: CameraProber.Input, login: SignInCheck.Login, camera: FoundCamera, quiet: Bool) {
        guard check.begin(login, quiet: quiet) else {
            if quiet { password = "" }
            return
        }
        let mine = session
        Task {
            #if DEBUG
            // `-slowProbe <seconds>` holds each check open, for screenshots of the waiting states.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-slowProbe"), i + 1 < args.count, let delay = Double(args[i + 1]) {
                try? await Task.sleep(for: .seconds(delay))
            }
            #endif
            let outcome: Swift.Result<CameraProber.Result, CameraProber.Failure>
            do {
                outcome = .success(try await CameraProber().probe(input))
            } catch let failure as CameraProber.Failure {
                outcome = .failure(failure)
            } catch {
                outcome = .failure(.unreachable)
            }
            guard mine == session else { return }
            switch outcome {
            case .success(let found):
                var accepted = login
                var refused: SignInCheck.Login?
                if quiet && camera.isThingino && found.apiKey == nil {
                    // The guessed web password was wrong; only the default video login worked.
                    refused = login
                    accepted.password = ""
                    if password == login.password { password = "" }
                }
                check.succeeded(accepted, refused: refused)
                verified = found
                showPreview(found)
            case .failure(let failure):
                check.failed(login, failure)
                if quiet && password == login.password { password = "" }
            }
            if checkWhenFree {
                checkWhenFree = false
                checkPassword(camera)
            } else if addWhenVerified {
                addWhenVerified = false
                add(camera)
            }
        }
    }

    private func showPreview(_ found: CameraProber.Result) {
        preview?.stop()
        let stream = LiveStream(urls: [found.camera.gridURL], username: found.camera.username, password: found.password)
        preview = stream
        stream.start()
    }

    private func addTapped(_ camera: FoundCamera) {
        if check.status(for: login(for: camera)) == .verified { add(camera); return }
        addWhenVerified = true
        checkPassword(camera)
        // Nothing was sent and nothing is out for this login: there's nothing to wait for.
        if check.inFlight == nil && !checkWhenFree { addWhenVerified = false }
    }

    private func add(_ camera: FoundCamera) {
        guard let verified, check.status(for: login(for: camera)) == .verified else { return }
        save(verified)
    }

    private func save(_ result: CameraProber.Result) {
        var camera = result.camera
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { camera.name = trimmed }
        model.store.add(camera, password: result.password, apiKey: result.apiKey, webPassword: result.webPassword)
        if let brand = picked?.brand, !password.isEmpty {
            model.lastLogin[brand] = (username, password)
        }
        preview?.stop()
        model.celebrate = true
        dismiss()
    }

    /// Typed address: an explicit Connect, then the preview step.
    private func run(_ input: CameraProber.Input) {
        testing = true
        errorText = nil
        Task {
            defer { testing = false }
            do {
                let found = try await CameraProber().probe(input)
                name = found.camera.name
                let stream = LiveStream(urls: [found.camera.gridURL], username: found.camera.username, password: found.password)
                preview = stream
                stream.start()
                result = found
            } catch let failure as CameraProber.Failure {
                errorText = Self.words(for: failure)
            } catch {
                errorText = Self.words(for: .unreachable)
            }
        }
    }

    /// Where this camera's password comes from, in the words its owner would recognize.
    static func loginHint(for camera: FoundCamera) -> String {
        if camera.isThingino { return "The password you use for the camera's web page." }
        if let brand = camera.brand { return "The login you set up in the \(brand) app or on the camera's web page." }
        return "The username and password you set up for this camera."
    }

    static func words(for failure: CameraProber.Failure, asksUsername: Bool = true) -> String {
        switch failure {
        case .wrongPassword: asksUsername ? "That username or password didn't work." : "That password didn't work."
        case .unreachable: "Couldn't reach that camera. Check the address and that you're on the same network."
        case .noStream: "Found the device, but no video stream. Try pasting its full rtsp:// link."
        case .invalidAddress: "That doesn't look like an address."
        }
    }
}
