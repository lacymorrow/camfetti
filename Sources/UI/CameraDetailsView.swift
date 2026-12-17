import SwiftUI

struct CameraDetailsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var camera: Camera
    @State private var password = ""
    @State private var webPassword = ""
    @State private var webError: String?
    /// The last password the camera refused. Cameras lock out, so it isn't sent again.
    @State private var refusedPassword: String?
    @State private var saving = false
    @State private var confirmRemove = false
    @State private var confirmFormat = false

    @State private var recording: RecordingSettings?

    private var needsWebPassword: Bool {
        camera.kind == .thingino && (CameraSecrets(id: camera.id).apiKey == nil || recording?.phase == .needsWebPassword)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $camera.name)
                }
                Section {
                    TextField("Tailscale name or address", text: Binding(
                        get: { camera.awayHost ?? "" },
                        set: { camera.awayHost = $0.isEmpty ? nil : $0 }))
                        .plainTextEntry(url: true)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("awayField")
                } header: {
                    Text("Away from Home")
                } footer: {
                    Text("Used when the home address doesn't answer. Any address your phone can reach works, including Tailscale or WireGuard.")
                }
                // Thingino: the web password is the only one. Signing in reads the video login from the camera.
                if camera.kind != .thingino {
                    Section {
                        SecureField("New password", text: $password)
                    } header: {
                        Text("Password")
                    } footer: {
                        Text("Leave blank to keep the current one. Update it here if the camera's password changed.")
                    }
                }
                if camera.kind == .thingino {
                    Section {
                        SecureField(needsWebPassword ? "Camera password" : "New password", text: $webPassword)
                            .textContentType(.password)
                            .accessibilityIdentifier("webPasswordField")
                    } header: {
                        Text("Password")
                    } footer: {
                        Text(webError ?? (needsWebPassword
                             ? "The password you use for the camera's web page. It turns on recordings, night mode and pan, here and on your other cameras that share it. Saved in your Keychain."
                             : "Leave blank to keep the current one. Update it here if the camera's password changed."))
                            .foregroundStyle(Theme.noteColor(isError: webError != nil))
                            .accessibilityIdentifier("passwordNote")
                    }
                }
                if let recording { recordingSection(recording) }
                Section("Camera") {
                    LabeledContent("Address", value: camera.host)
                    LabeledContent("Type", value: typeName)
                    if let streamer = camera.streamer { LabeledContent("Streamer", value: streamer) }
                    if camera.username.isEmpty == false { LabeledContent("User", value: camera.username) }
                }
                Section {
                    Button("Remove Camera", role: .destructive) { confirmRemove = true }
                }
            }
            .navigationTitle("Details")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView().accessibilityIdentifier("savingProgress")
                    } else {
                        Button("Save") { Task { await save() } }
                            .fontWeight(.semibold)
                    }
                }
            }
            // An alert sits in the middle of the screen. A confirmation dialog on iOS 26 points at
            // whatever view it hangs from, which put this one at the top of the sheet.
            .alert("Remove \(camera.name)?", isPresented: $confirmRemove) {
                Button("Remove", role: .destructive) {
                    model.remove(camera)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Recordings on the camera's card stay where they are.")
            }
            .task {
                guard recording == nil else { return }
                let settings: RecordingSettings
                if camera.kind == .thingino {
                    settings = RecordingSettings(client: model.thinginoClient(for: camera))
                } else {
                    // Asked without a password, so finding out never counts against the sign-in limit.
                    guard let base = camera.webBase(),
                          await ReolinkClient(base: base, username: "", password: "").isReolink() else { return }
                    settings = RecordingSettings(reolink: model.reolinkClients(for: camera), cameraID: camera.id)
                }
                recording = settings
                await settings.load()
            }
        }
    }

    /// One switch. It changes the camera right away, so it isn't part of Save.
    private func recordingSection(_ recording: RecordingSettings) -> some View {
        Section {
            HStack {
                Toggle("Record to SD Card", isOn: Binding(
                    get: { recording.isOn },
                    set: { on in Task { await recording.set(on) } }))
                    .disabled(!Self.canToggle(recording.phase) || recording.busy)
                    .accessibilityIdentifier("recordToggle")
                if recording.phase == .checking || recording.busy, recording.format != .formatting {
                    ProgressView().padding(.leading, Theme.Space.sm)
                }
            }
            if recording.showsFormat { formatRow(recording) }
            if case .failed = recording.phase, recording.format == .idle, !recording.busy {
                Button("Check Again") { Task { await recording.load() } }
                    .accessibilityIdentifier("recordRetry")
            }
            if recording.isOn, !recording.modes.isEmpty {
                Picker("Record", selection: Binding(
                    get: { recording.mode },
                    set: { mode in if let mode { Task { await recording.choose(mode) } } })) {
                    ForEach(recording.modes, id: \.self) { mode in
                        Text(Self.modeName(mode, ai: recording.aiTriggers)).tag(Optional(mode))
                    }
                    if recording.mode == nil { Text("Custom").tag(ReolinkClient.RecordMode?.none) }
                }
                .disabled(recording.busy)
                .accessibilityIdentifier("recordMode")
            }
        } header: {
            Text("Recording")
        } footer: {
            let note = recording.isReolink
                ? Self.reolinkNote(recording.phase, mode: recording.mode, hasModes: !recording.modes.isEmpty,
                                   card: recording.cardBytes, ai: recording.aiTriggers)
                : Self.formatNote(recording.format, phase: recording.phase)
            Text(note.text)
                .foregroundStyle(Theme.noteColor(isError: note.isError))
                .accessibilityIdentifier("recordNote")
        }
    }

    /// Erases the card after a confirmation. While it runs, the row says so in place of the button.
    @ViewBuilder
    private func formatRow(_ recording: RecordingSettings) -> some View {
        if recording.format == .formatting {
            HStack {
                Text("Formatting SD Card")
                Spacer()
                ProgressView()
            }
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("formatProgress")
        } else {
            // In the accent color when formatting would fix the card; plain on a card that already works.
            let failed = if case .failed = recording.format { true } else { false }
            Button(failed ? "Try Again" : "Format SD Card") { confirmFormat = true }
                .tint(!failed && !RecordingSettings.offersFormat(recording.phase) ? .primary : nil)
                .disabled(recording.busy)
                .accessibilityIdentifier("formatCard")
                .alert("Format SD Card?", isPresented: $confirmFormat) {
                    Button("Format", role: .destructive) { Task { await recording.formatCard() } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This erases every recording on the card.")
                }
        }
    }

    /// The format step speaks first while it runs, when it's done, and when it fails. Otherwise the recording note.
    nonisolated static func formatNote(_ step: RecordingSettings.FormatStep,
                                       phase: RecordingSettings.Phase) -> (text: String, isError: Bool) {
        switch step {
        case .idle: return recordingNote(phase)
        case .formatting: return ("Erasing the card and setting it up. This can take a minute.", false)
        case .done(let usable):
            let size = usable.formatted(.byteCount(style: .file))
            return ("Card formatted. All \(size) is ready for recordings. " + recordingNote(phase).text, recordingNote(phase).isError)
        case .failed(let message): return (message, true)
        }
    }

    nonisolated static func canToggle(_ phase: RecordingSettings.Phase) -> Bool {
        switch phase {
        case .ready, .failed: true
        default: false
        }
    }

    nonisolated static func recordingNote(_ phase: RecordingSettings.Phase) -> (text: String, isError: Bool) {
        let what = "Records nonstop in short clips and deletes the oldest when the card fills. Changes the camera right away."
        switch phase {
        case .checking: return ("Checking the SD card.", false)
        case .needsWebPassword: return ("Enter the camera password above to control recording.", false)
        case .wrongPassword: return ("The camera didn't accept its password. Enter it again above.", true)
        case .noCard: return ("Put a microSD card in the camera to record.", false)
        case .cardTooSmall(let usable, let card):
            let usableText = usable.formatted(.byteCount(style: .file))
            if ThinginoClient.isPartlySetUp(usable: usable, card: card) {
                // A big card with a small partition, as firmware flashing leaves it.
                return ("Only \(usableText) of this \(card.formatted(.byteCount(style: .file))) card is set up. Format it to record to the whole card.", true)
            }
            return ("This card holds \(usableText), too little to record. Use a card of 4 GB or more.", true)
        case .unformatted(let card):
            let size = card.formatted(.byteCount(style: .file))
            if card < ThinginoClient.smallestCardBytes {
                return ("The camera can't read this \(size) card, and it's too small to record. Use a card of 4 GB or more.", true)
            }
            return ("The camera can't read this \(size) card. Format it to record.", true)
        case .ready(true, true): return ("Recording now. " + what, false)
        case .ready(true, false): return ("Set to record, but the camera isn't recording right now. Turn the switch off and on to try again.", true)
        case .ready(false, _): return (what, false)
        case .failed(let message): return (message, true)
        }
    }

    /// "People and Vehicles", from the AI triggers the camera has.
    nonisolated static func modeName(_ mode: ReolinkClient.RecordMode, ai: [String]) -> String {
        switch mode {
        case .nonstop: return "All the Time"
        case .motion: return "Any Motion"
        case .smart: return smartThings(ai, capitalized: true)
        }
    }

    nonisolated static func smartThings(_ ai: [String], capitalized: Bool) -> String {
        let names = ai.compactMap { ["AI_PEOPLE": "People", "AI_VEHICLE": "Vehicles", "AI_DOG_CAT": "Animals"][$0] }
            .map { capitalized ? $0 : $0.lowercased() }
        guard let last = names.last else { return capitalized ? "People" : "people" }
        return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// "32 GB", the way the card is labeled, rather than "32.01 GB".
    nonisolated static func cardSize(_ bytes: Int64) -> String {
        let gb = Double(bytes) / 1_000_000_000
        return gb >= 1 ? "\(Int(gb.rounded())) GB" : bytes.formatted(.byteCount(style: .file))
    }

    nonisolated static func reolinkNote(_ phase: RecordingSettings.Phase, mode: ReolinkClient.RecordMode?, hasModes: Bool,
                                        card: Int64?, ai: [String]) -> (text: String, isError: Bool) {
        guard case .ready(let on, _) = phase else { return recordingNote(phase) }
        let cardText = card.map { "the \(cardSize($0)) card" } ?? "the card"
        guard on else { return ("Turn on to save clips to \(cardText). Changes the camera right away.", false) }
        let full = " Replaces the oldest clips when the card fills."
        guard hasModes else { return ("Records to \(cardText) when something moves." + full, false) }
        switch mode {
        case .nonstop: return ("Records to \(cardText) all the time." + full, false)
        case .motion: return ("Records to \(cardText) when anything moves." + full, false)
        case .smart: return ("Records to \(cardText) when the camera sees \(smartThings(ai, capitalized: false)), so rain and shadows don't fill it." + full, false)
        case nil: return ("Records to \(cardText) on the schedule set in Reolink's app." + full, false)
        }
    }

    private var typeName: String {
        switch camera.kind {
        case .thingino: "Thingino"
        case .onvif: "ONVIF"
        case .rtsp: "RTSP"
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        if !webPassword.isEmpty {
            let refused = "That password didn't work."
            guard webPassword != refusedPassword else {
                webError = refused
                return
            }
            webError = nil
            do {
                camera = try await model.signIn(camera, webPassword: webPassword)
            } catch ThinginoClient.Failure.wrongPassword {
                refusedPassword = webPassword
                webError = refused
                return
            } catch {
                webError = "Couldn't reach the camera's web page."
                return
            }
        }
        if !password.isEmpty {
            CameraSecrets(id: camera.id).password = password
            PlaybackModel.forgetRefusal(camera.id)
        }
        model.store.update(camera)
        model.resetStream(camera)
        if !webPassword.isEmpty { Task { await model.shareCameraPassword() } }
        dismiss()
    }
}
