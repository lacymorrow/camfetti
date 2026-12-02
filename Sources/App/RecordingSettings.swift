import Foundation
import Observation

/// The "Record to SD Card" switch for a Thingino or Reolink camera. It changes the camera right away.
/// Thingino: on means record nonstop now and after every reboot, deleting the oldest clips when the card fills.
/// Reolink: on means the camera's own schedule records, replacing the oldest clips when the card fills, and
/// newer firmware also picks what to record (`modes`).
@MainActor @Observable
final class RecordingSettings {
    enum Phase: Equatable {
        case checking
        /// The app has no key for the camera's web page yet.
        case needsWebPassword
        /// A Reolink refused the saved password. Never retried, because cameras lock out.
        case wrongPassword
        case noCard
        /// `usable` is the partition the camera records to; `card` is the whole card.
        case cardTooSmall(usable: Int64, card: Int64)
        /// The camera sees a card it can't use: no partition, or a filesystem it can't read.
        case unformatted(card: Int64)
        /// `on` is the saved setting; `recordingNow` is what the camera is doing this minute.
        case ready(on: Bool, recordingNow: Bool)
        case failed(String)
    }

    /// Formatting a Thingino camera's card. One request per confirmed tap, never retried on its own.
    enum FormatStep: Equatable {
        case idle
        case formatting
        /// `usable` is the space the card now has for recordings.
        case done(usable: Int64)
        case failed(String)
    }

    private(set) var format: FormatStep = .idle

    private(set) var phase: Phase = .checking {
        didSet { if case .ready(let on, _) = phase { lastOn = on } }
    }
    /// What the camera was last seen doing, so a refused change doesn't flip the switch.
    private var lastOn = false
    private(set) var busy = false
    /// The card the camera records to, for the note.
    private(set) var cardBytes: Int64?
    /// What the camera can be set to record. Empty when it only turns on and off.
    private(set) var modes: [ReolinkClient.RecordMode] = []
    /// Nil when the camera keeps its own schedule that isn't one of `modes`.
    private(set) var mode: ReolinkClient.RecordMode?
    /// The AI triggers a Reolink has, for naming the smart mode.
    private(set) var aiTriggers: [String] = []
    private let client: ThinginoClient?
    /// Home first, then away. Empty for a Thingino camera.
    private let reolinks: [ReolinkClient]
    private let cameraID: UUID?

    init(client: ThinginoClient?) {
        self.client = client
        reolinks = []
        cameraID = nil
    }

    init(reolink clients: [ReolinkClient], cameraID: UUID) {
        client = nil
        reolinks = clients
        self.cameraID = cameraID
    }

    var isReolink: Bool { !reolinks.isEmpty }

    var isOn: Bool {
        if case .ready(let on, _) = phase { return on }
        return lastOn
    }

    func load() async {
        if isReolink { await reolink { client, token in try await self.read(client, token) }; return }
        guard let client, client.apiKey != nil else { phase = .needsWebPassword; return }
        phase = .checking
        // A camera on weak Wi-Fi can drop one request. Reads are safe to send again; a wrong
        // password is not a dropped request and is never re-sent.
        for attempt in 0..<2 {
            do {
                try await read(client)
                return
            } catch is URLError where attempt == 0 {
                try? await Task.sleep(for: .seconds(1))
            } catch {
                phase = Self.describe(error)
                return
            }
        }
    }

    private func read(_ client: ThinginoClient) async throws {
        do {
            let card = try await client.card()
            guard card.present else { phase = .noCard; return }
            if card.isUnformatted { phase = .unformatted(card: card.sizeBytes); return }
            var settings = try await client.recorderSettings()
            let usable = ThinginoClient.recordingMount(settings).map(card.usableBytes) ?? card.sizeBytes
            guard usable >= ThinginoClient.smallestCardBytes else {
                phase = .cardTooSmall(usable: usable, card: card.sizeBytes)
                return
            }
            let recording = try await client.isRecording()
            if ThinginoClient.lostSettings(settings, recording: recording),
               let restored = try await client.restoreRecorder(settings, card: card) {
                settings = restored
            }
            cardBytes = usable
            phase = .ready(on: settings.autostart, recordingNow: recording)
        }
    }

    func set(_ on: Bool) async {
        if isReolink {
            await change { config in
                if on { config.turnOn() } else { config.enabled = false }
            }
            return
        }
        guard let client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let current = try await client.recorderSettings()
            if on {
                let card = try await client.card()
                if card.isUnformatted { phase = .unformatted(card: card.sizeBytes); return }
                let usable = ThinginoClient.recordingMount(current).map(card.usableBytes) ?? card.sizeBytes
                guard usable >= ThinginoClient.smallestCardBytes else {
                    phase = card.present ? .cardTooSmall(usable: usable, card: card.sizeBytes) : .noCard
                    return
                }
                guard let next = ThinginoClient.recordingOn(current, card: card) else {
                    phase = .failed("The camera hasn't mounted its SD card. Try taking the card out and putting it back.")
                    return
                }
                try await client.saveRecorder(next)
                if try await !client.isRecording() { try await client.startRecording() }
            } else {
                if try await client.isRecording() { try await client.stopRecording() }
                var next = current
                next.autostart = false
                if next.mount.isEmpty { next.mount = next.mounts.first ?? "" }
                if !next.mount.isEmpty { try await client.saveRecorder(next) }
            }
            phase = .ready(on: on, recordingNow: try await client.isRecording())
        } catch {
            phase = Self.describe(error)
        }
    }

    /// True when formatting would make the card usable: it's partly set up, or the camera can't read it.
    nonisolated static func offersFormat(_ phase: Phase) -> Bool {
        switch phase {
        case .unformatted(let card): card >= ThinginoClient.smallestCardBytes
        case .cardTooSmall(let usable, let card): ThinginoClient.isPartlySetUp(usable: usable, card: card)
        default: false
        }
    }

    /// True once the camera has reported a card, healthy or not. Formatting is a normal thing to want
    /// for any card (a fresh start, a card from another device), not only a broken one.
    nonisolated static func canFormat(_ phase: Phase) -> Bool {
        switch phase {
        case .ready, .cardTooSmall, .unformatted: true
        default: false
        }
    }

    /// Whether the Format button shows: whenever there's a card (including right after a format), while it runs, and after it failed.
    var showsFormat: Bool {
        guard !isReolink else { return false }
        switch format {
        case .formatting, .failed: return true
        case .idle, .done: return Self.canFormat(phase)
        }
    }

    /// Erases the card, then reads it back. Call only after the person confirms.
    /// Recording is stopped first so nothing is writing to the card, and turned back on after if it was set to.
    func formatCard() async {
        guard let client, !busy, format != .formatting else { return }
        busy = true
        format = .formatting
        var refusal: String?
        var wasOn = false
        do {
            // A 401 here stops everything before the format request. The streamer is best effort:
            // a camera whose streamer is down can still format its card.
            wasOn = try await client.recorderSettings().autostart
            if (try? await client.isRecording()) == true { try? await client.stopRecording() }
            _ = try await client.formatCard()
        } catch ThinginoClient.Failure.wrongPassword {
            busy = false
            format = .idle
            phase = .needsWebPassword
            return
        } catch ThinginoClient.RecorderFailure.refused(let reason) {
            refusal = reason
        } catch {
            // The reply may have been lost after the camera finished, so look at the card before saying it failed.
            refusal = ""
        }
        // The camera mounts the new partition a moment after it answers. These reads are GETs only.
        // A clear refusal means the card wasn't touched, so one read is enough.
        let reads = refusal?.isEmpty == false ? 1 : 5
        for attempt in 0..<reads {
            if attempt > 0 { try? await Task.sleep(for: .seconds(2)) }
            await load()
            // The camera takes the card out and puts it back while formatting, so "no card" can be a moment old.
            if case .ready = phase { break }
            if case .needsWebPassword = phase { break }
        }
        busy = false
        if case .ready = phase, refusal?.isEmpty != false {
            // Recording comes back on before the row says done, so the note never flashes
            // "set to record, but not recording" while the camera restarts it.
            let usable = cardBytes ?? 0
            if wasOn { await set(true) }
            format = .done(usable: usable)
        } else if case .needsWebPassword = phase {
            format = .idle
        } else {
            format = .failed(Self.formatFailure(refusal))
        }
    }

    nonisolated static func formatFailure(_ refusal: String?) -> String {
        guard let refusal, !refusal.isEmpty else {
            return "Couldn't format the card. Check that the camera is on, then try again."
        }
        // A failing or fake card can't take writes, and formatsd answers with its whole log.
        let lowered = refusal.lowercased()
        if lowered.contains("input/output error") || lowered.contains("i/o error") || lowered.contains("fsync failed") {
            return "Couldn't format the card. The camera couldn't write to it, so the card may be worn out or fake. Try a different card."
        }
        // Anything longer than a sentence is a command log, not a reason a person can act on.
        guard refusal.count <= 120 else {
            return "Couldn't format the card. Try again, or try a different card."
        }
        return "Couldn't format the card. The camera said: \(refusal)"
    }

    /// Picks what a Reolink records. Turns recording on too, since choosing a mode means wanting it.
    func choose(_ mode: ReolinkClient.RecordMode) async {
        await change { config in
            config.apply(mode)
            config.turnOn()
        }
    }

    // MARK: Reolink

    private func change(_ edit: @escaping @MainActor (inout ReolinkClient.RecordConfig) -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        await reolink { client, token in
            var config = try await client.recordConfig(token)
            edit(&config)
            try await client.saveRecord(config, token: token)
            try await self.read(client, token)
        }
    }

    private func read(_ client: ReolinkClient, _ token: String) async throws {
        guard let card = try await client.cardBytes(token) else { phase = .noCard; return }
        let config = try await client.recordConfig(token)
        cardBytes = card
        modes = config.modes
        mode = config.mode
        aiTriggers = config.aiTriggers
        let on = config.enabled && !config.recordsNothing
        phase = .ready(on: on, recordingNow: on)
    }

    /// Signs in once per host, home first, and never retries a wrong password.
    private func reolink(_ work: @escaping @MainActor (ReolinkClient, String) async throws -> Void) async {
        guard let id = cameraID else { return }
        guard !PlaybackModel.isRefused(id) else { phase = .wrongPassword; return }
        if case .ready = phase {} else { phase = .checking }
        for client in reolinks {
            let token: String
            do {
                token = try await client.login()
            } catch ReolinkClient.Failure.wrongPassword {
                PlaybackModel.refuse(id)
                phase = .wrongPassword
                return
            } catch {
                continue
            }
            do {
                try await work(client, token)
            } catch {
                phase = Self.describe(error)
            }
            await client.logout(token)
            return
        }
        phase = .failed("Couldn't reach the camera.")
    }

    static func describe(_ error: Error) -> Phase {
        switch error {
        case ThinginoClient.Failure.wrongPassword:
            // Never retried: the sheet shows the web password field instead.
            return .needsWebPassword
        case ThinginoClient.RecorderFailure.refused(let reason), ReolinkClient.Failure.refused(let reason):
            return .failed("The camera said: \(reason)")
        case ReolinkClient.Failure.wrongPassword:
            return .wrongPassword
        case ReolinkClient.Failure.notAllowed:
            return .failed("This camera won't let CamFetti's account change recording. Change it in the Reolink app, or add the camera again with its admin account.")
        case ThinginoClient.Failure.badResponse:
            return .failed("The camera answered, but not in a way CamFetti could read. Try again in a moment.")
        default:
            return .failed("Couldn't reach the camera.")
        }
    }
}
