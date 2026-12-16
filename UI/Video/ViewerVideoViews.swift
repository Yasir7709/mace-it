import SwiftUI
import AVFoundation

/// A video page in the picture viewer: plays with sound, play/pause, scrubber, sound
/// on/off. Tap = hide / show the bars; swipe down = close.
struct ViewerVideoPage: View {
    let item: VideoItem
    let active: Bool
    let chromeVisible: Bool
    let onSingleTap: () -> Void
    let onClose: () -> Void
    @StateObject private var model: ViewerPlayerModel = ViewerPlayerModel()
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private var zoomed: Bool { scale > 1.01 }

    /// Pinch to zoom (up to 4×), playing or paused.
    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { (v: MagnifyGesture.Value) in scale = min(4, max(1, lastScale * v.magnification)) }
            .onEnded { (_: MagnifyGesture.Value) in
                lastScale = scale
                if scale <= 1.01 { resetZoom() }
            }
    }

    /// Drag while zoomed (swiping to the next item only when not zoomed).
    private var pan: some Gesture {
        DragGesture()
            .onChanged { (v: DragGesture.Value) in
                offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height)
            }
            .onEnded { (_: DragGesture.Value) in lastOffset = offset }
    }

    private func resetZoom() {
        withAnimation(appSpring) {
            scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ViewerPlayerLayer(player: model.player)
                .scaleEffect(scale)
                .offset(offset)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    // Double tap: 2× / back.
                    if zoomed { resetZoom() } else { withAnimation(appSpring) { scale = 2; lastScale = 2 } }
                }
                .onTapGesture(perform: onSingleTap)
                .simultaneousGesture(pinch)
                .highPriorityGesture(pan, including: zoomed ? .all : .none)
                .gesture(DragGesture(minimumDistance: 30).onEnded { (v: DragGesture.Value) in
                    if !zoomed && v.translation.height > 120 && abs(v.translation.width) < 90 { onClose() }
                }, including: zoomed ? .none : .all)
            if chromeVisible {
                VideoControlsBar(model: model)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 150)
                    .transition(.opacity)
            }
        }
        .onAppear { model.load(item.url, play: active) }
        .onChange(of: active) { (_: Bool, now: Bool) in
            if now { model.play() } else { model.pause(); resetZoom() }
        }
        .onChange(of: item.fileName) { (_: String, _: String) in model.load(item.url, play: active) }
        .onDisappear { model.pause() }
    }
}

/// The AVPlayer, its time and state for the controls.
@MainActor
final class ViewerPlayerModel: ObservableObject {
    let player = AVPlayer()
    @Published var playing = false
    @Published var muted = false
    @Published var time: Double = 0
    @Published var duration: Double = 1
    private var observer: Any?
    private var loaded: URL?
    private var endObserver: NSObjectProtocol?

    func load(_ url: URL, play: Bool) {
        guard loaded != url else { if play { self.play() }; return }
        loaded = url
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.isMuted = muted
        if observer == nil {
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] (t: CMTime) in
                Task { @MainActor in
                    guard let self = self else { return }
                    self.time = t.seconds.isFinite ? t.seconds : 0
                    if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
                }
            }
        }
        if let e = endObserver { NotificationCenter.default.removeObserver(e) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem,
                                                             queue: .main) { [weak self] (_: Notification) in
            Task { @MainActor in
                // Loop.
                self?.player.seek(to: .zero)
                if self?.playing == true { self?.player.play() }
            }
        }
        if play { self.play() }
    }

    func play() { player.play(); playing = true }
    func pause() { player.pause(); playing = false }
    func toggle() { playing ? pause() : play() }

    func toggleSound() {
        muted.toggle()
        player.isMuted = muted
    }

    func seek(_ seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

struct ViewerPlayerLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        let v = PlayerLayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {}
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Play / pause, scrubber with times, sound on / off.
struct VideoControlsBar: View {
    @ObservedObject var model: ViewerPlayerModel

    private var timeBinding: Binding<Double> {
        Binding(get: { model.time }, set: { (v: Double) in model.time = v; model.seek(v) })
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: model.toggle) {
                Image(systemName: model.playing ? "pause.fill" : "play.fill").font(.system(size: 16)).foregroundStyle(Color.white)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.playing ? "Pause" : "Play")
            Text(VideoControlsBar.clock(model.time)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.textSecondary)
            Slider(value: timeBinding, in: 0...max(0.1, model.duration)).tint(Theme.accent)
            Text(VideoControlsBar.clock(model.duration)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.textSecondary)
            Button(action: model.toggleSound) {
                Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 15))
                    .foregroundStyle(Color.white).frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.muted ? "Sound on" : "Sound off")
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
    }

    static func clock(_ s: Double) -> String {
        let t = Int(s.isFinite ? s : 0)
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// The viewer's bottom bar for a video: Info, Share, Save, Delete, Extend, Make another,
/// Animate again.
struct ViewerVideoBar: View {
    let item: VideoItem
    let onInfo: () -> Void
    let onDelete: () -> Void
    let onClose: () -> Void
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var gallery: GalleryStore

    private var source: GalleryItem? { item.sourceImageID.flatMap { id in gallery.items.first { $0.id == id } } }

    var body: some View {
        VStack(spacing: 10) {
            Text(item.lastPrompt.isEmpty ? "Video · \(item.lengthText)" : item.lastPrompt)
                .font(.system(size: 14))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            HStack(spacing: 0) {
                ViewerVideoBarButton(title: "Info", icon: "info.circle", action: onInfo)
                ShareLink(item: item.url) { ViewerVideoBarLabel(title: "Share", icon: "square.and.arrow.up") }
                    .buttonStyle(BarButtonStyle())
                ViewerVideoBarButton(title: "Save", icon: "square.and.arrow.down") {
                    VideoActions.saveToPhotos(item.url) { (m: String) in app.showToast(m) }
                }
                ViewerVideoBarButton(title: "Extend", icon: "forward.end") {
                    onClose()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { VideoController.shared.extendRequest = item }
                }
                ViewerVideoBarButton(title: "Another", icon: "arrow.clockwise") {
                    VideoActions.makeAnother(item, entryID: VideoExtend.entry(for: item))
                    app.showToast("Making another video…")
                }
                if let src = source {
                    ViewerVideoBarButton(title: "Animate", icon: "video") {
                        onClose()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { VideoController.shared.animate(src) }
                    }
                }
                ViewerVideoBarButton(title: "Delete", icon: "trash", action: onDelete)
            }
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }
}

struct ViewerVideoBarButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            ViewerVideoBarLabel(title: title, icon: icon)
        }
        .buttonStyle(BarButtonStyle())
    }
}

struct ViewerVideoBarLabel: View {
    let title: String
    let icon: String

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 18, weight: .regular)).frame(height: 22)
            Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(title == "Delete" ? Theme.danger : Theme.textPrimary)
        .frame(maxWidth: .infinity, minHeight: 50)
        .contentShape(Rectangle())
    }
}
