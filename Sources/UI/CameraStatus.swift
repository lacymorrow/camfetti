import SwiftUI

/// The one thing a camera view says about its video when it isn't simply playing.
/// One state at a time: a camera that is still retrying on its own never also claims to be down.
enum CameraStatus: Equatable {
    /// Live, or paused: nothing to say.
    case none
    /// First connect. A quiet spinner.
    case connecting
    /// Dropped and retrying by itself. No action needed.
    case reconnecting
    /// Silent for too long. `away` is true when the camera also has an away address, so both were tried.
    case unreachable(away: Bool)
    case wrongPassword
    case noVideo

    enum Action: Equatable {
        case retry
        /// Open Details, where the password lives.
        case signIn
    }

    static func of(_ phase: LiveStream.Phase?, stuck: Bool, hasAwayHost: Bool) -> CameraStatus {
        switch phase {
        case .connecting, .reconnecting:
            if stuck { return .unreachable(away: hasAwayHost) }
            return phase == .connecting ? .connecting : .reconnecting
        case .failed(.wrongPassword): return .wrongPassword
        case .failed: return .noVideo
        default: return .none
        }
    }

    /// One short line, short enough for a half-width tile.
    var words: String? {
        switch self {
        case .none, .connecting: nil
        case .reconnecting: "Reconnecting"
        case .unreachable(let away): away ? "Camera is offline" : "Can't reach camera"
        case .wrongPassword: "Wrong password"
        case .noVideo: "No video"
        }
    }

    /// Nil while the camera is working on it: those states show a spinner instead.
    var symbol: String? {
        switch self {
        case .none, .connecting, .reconnecting: nil
        case .unreachable: "wifi.slash"
        case .wrongPassword: "lock.fill"
        case .noVideo: "video.slash"
        }
    }

    var action: Action? {
        switch self {
        case .unreachable, .noVideo: .retry
        case .wrongPassword: .signIn
        case .none, .connecting, .reconnecting: nil
        }
    }

    var actionTitle: String? {
        switch action {
        case .retry: "Try Again"
        case .signIn: "Sign In"
        case nil: nil
        }
    }

    #if DEBUG
    /// `-cameraStatus "Front Porch=unreachable,Garage=wrongPassword"` pins a camera to a state, for screenshots
    /// of states a simulator can't reach on demand. Kinds: reconnecting, unreachable, offline, wrongPassword, noVideo.
    static func debugOverride(for name: String) -> CameraStatus? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-cameraStatus"), i + 1 < args.count else { return nil }
        for pair in args[i + 1].split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0] == name else { continue }
            switch parts[1] {
            case "connecting": return .connecting
            case "reconnecting": return .reconnecting
            case "unreachable": return .unreachable(away: false)
            case "offline": return .unreachable(away: true)
            case "wrongPassword": return .wrongPassword
            case "noVideo": return .noVideo
            default: return nil
            }
        }
        return nil
    }
    #endif
}

/// Draws a `CameraStatus` at the size of the view it sits in.
struct CameraStatusView: View {
    enum Size {
        /// A thumbnail too small for words: the symbol alone. Tapping opens the camera, which explains.
        case compact
        /// A grid tile: symbol and one line, then the action if there's room.
        case tile
        /// Full screen.
        case full
    }

    let status: CameraStatus
    let size: Size
    let perform: (CameraStatus.Action) -> Void

    var body: some View {
        switch status {
        case .none:
            EmptyView()
        case .connecting:
            ProgressView().tint(Theme.onVideo).controlSize(size == .full ? .large : size == .tile ? .regular : .small)
        case .reconnecting:
            reconnecting
        default:
            problem
        }
    }

    @ViewBuilder private var reconnecting: some View {
        switch size {
        case .compact:
            ProgressView().tint(Theme.onVideo).controlSize(.small)
        case .tile:
            HStack(spacing: Theme.Space.xs) {
                ProgressView().tint(Theme.onVideo).controlSize(.small)
                Text("Reconnecting").font(Theme.tileMessageFont).lineLimit(1)
            }
            .foregroundStyle(Theme.onVideo)
        case .full:
            HStack(spacing: Theme.Space.sm) {
                ProgressView().controlSize(.small)
                Text("Reconnecting").font(Theme.pillFont)
            }
            .padding(.horizontal, Theme.Space.cozy).padding(.vertical, Theme.Space.sm)
            .background(Theme.pillMaterial, in: Capsule())
        }
    }

    @ViewBuilder private var problem: some View {
        switch size {
        case .compact:
            glyph.font(Theme.tileLabelFont).foregroundStyle(Theme.onVideo)
        case .tile:
            // Drops the button, then the words, before anything is squeezed or wrapped.
            ViewThatFits(in: .vertical) {
                VStack(spacing: Theme.Space.xs) { line; button.controlSize(.small) }
                line
                glyph.font(Theme.tileLabelFont).foregroundStyle(Theme.onVideo)
            }
            .padding(.horizontal, Theme.Space.sm)
        case .full:
            VStack(spacing: Theme.Space.md) {
                glyph.font(.title).foregroundStyle(Theme.onVideo)
                Text(status.words ?? "").font(Theme.headlineFont).foregroundStyle(Theme.onVideo)
                button.buttonStyle(.borderedProminent)
            }
            .padding(Theme.Space.lg)
        }
    }

    private var glyph: some View {
        Image(systemName: status.symbol ?? "exclamationmark.circle").accessibilityHidden(true)
    }

    private var line: some View {
        HStack(spacing: Theme.Space.xs) {
            glyph
            Text(status.words ?? "").lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(Theme.tileMessageFont)
        .foregroundStyle(Theme.onVideo)
    }

    @ViewBuilder private var button: some View {
        if let action = status.action, let title = status.actionTitle {
            if size == .full {
                Button(title) { perform(action) }
            } else {
                Button(title) { perform(action) }
                    .font(Theme.tileLabelFont)
                    .buttonStyle(.bordered)
                    .tint(Theme.onVideo)
            }
        }
    }
}
