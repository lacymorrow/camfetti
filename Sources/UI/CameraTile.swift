import SwiftUI

/// One camera in the grid. Streams only while visible.
struct CameraTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let camera: Camera
    /// Too small for a name bar: the picture alone, with the name kept for VoiceOver.
    var compact = false
    @State private var stream: LiveStream?
    @State private var stuck = false

    var body: some View {
        // The shape comes from the empty rectangle, so a 4:3 picture can't stretch the tile.
        Rectangle().fill(Theme.tileBackground)
            .aspectRatio(Theme.tileAspect, contentMode: .fit)
            .overlay {
                if let data = stream?.thumbnail, let image = Image(imageData: data) {
                    image.resizable().scaledToFill()
                        .opacity(isLive ? 1 : Theme.placeholderOpacityTile)
                }
            }
            .overlay {
                if let stream {
                    VideoSurface(stream: stream)
                        .opacity(isLive ? 1 : 0)
                }
            }
            .overlay { overlay }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
        .tileButton { model.focused = camera }
        .contextMenu {
            Button("Details", systemImage: "info.circle") { model.editing = camera }
            Button("Move Earlier", systemImage: "arrow.backward") { model.store.move(camera, by: -1) }
            Button("Move Later", systemImage: "arrow.forward") { model.store.move(camera, by: 1) }
            Button("Remove", systemImage: "trash", role: .destructive) { model.remove(camera) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(camera.name)
        .accessibilityValue(statusWords)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("tile-\(camera.name)")
        .onAppear(perform: begin)
        .onDisappear { model.stopGridStream(camera) }
        .onChange(of: model.focused) { _, focused in
            if focused == nil { begin() } else { model.stopGridStream(camera) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, model.focused == nil { begin() }
        }
        .onChange(of: camera) { _, _ in
            model.resetStream(camera)
            stream = nil
            begin()
        }
        .task(id: stream?.phase) {
            // A camera that stays silent for a while gets a plain message instead of a spinner.
            stuck = false
            guard stream?.phase == .connecting || stream?.phase == .reconnecting else { return }
            try? await Task.sleep(for: .seconds(Theme.Timing.cameraSilent))
            if !Task.isCancelled { stuck = true }
        }
    }

    private func begin() {
        let s = model.gridStream(for: camera)
        stream = s
        s.start()
    }

    private var status: CameraStatus {
        #if DEBUG
        if let pinned = CameraStatus.debugOverride(for: camera.name) { return pinned }
        #endif
        return CameraStatus.of(stream?.phase, stuck: stuck, hasAwayHost: camera.awayHost != nil)
    }

    private var statusWords: String {
        if stream?.phase == .live { return "live" }
        if status == .connecting { return "connecting" }
        return status.words?.lowercased() ?? "paused"
    }

    /// The status sits in the picture above the name bar, so the two can never overlap.
    private var overlay: some View {
        VStack(spacing: 0) {
            // A clear box holds the space even when there's no status: a frame on an empty view
            // collapses, which floated the name bar up into the middle of a live picture.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    CameraStatusView(status: status, size: compact ? .compact : .tile) { action in
                        switch action {
                        case .retry: stream?.retry()
                        case .signIn: model.editing = camera
                        }
                    }
                }
            if !compact {
                Text(camera.name)
                    .font(Theme.tileLabelFont)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(Theme.onVideo)
                    .padding(.horizontal, Theme.Space.snug)
                    .padding(.vertical, Theme.Space.xs)
                    .background(hasProblem ? AnyShapeStyle(Color.clear) : AnyShapeStyle(Theme.scrim))
            }
        }
        .background(hasProblem ? Theme.statusDim : Color.clear)
    }

    /// A problem dims the whole picture, so the message and the name both read on any image.
    private var hasProblem: Bool { status.symbol != nil }

    private var isLive: Bool { stream?.phase == .live && status == .none }
}
