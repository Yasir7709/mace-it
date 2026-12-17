import SwiftUI
import AVKit
import AVFoundation
import Photos

// MARK: - Players

/// Muted autoplay loop (chat bubble, Gallery strip).
struct LoopingVideoView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> LoopingPlayerUIView { LoopingPlayerUIView(url: url) }

    func updateUIView(_ view: LoopingPlayerUIView, context: Context) { view.load(url) }
}

final class LoopingPlayerUIView: UIView {
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var current: URL?

    override class var layerClass: AnyClass { AVPlayerLayer.self }

    init(url: URL) {
        super.init(frame: .zero)
        let layer = self.layer as? AVPlayerLayer
        layer?.player = player
        layer?.videoGravity = .resizeAspectFill
        player.isMuted = true
        load(url)
    }

    required init?(coder: NSCoder) { nil }

    func load(_ url: URL) {
        guard url != current else { return }
        current = url
        player.removeAllItems()
        let item = AVPlayerItem(url: url)
        looper = AVPlayerLooper(player: player, templateItem: item)
        player.play()
    }
}

/// Full screen with sound (tap on a bubble).
struct FullScreenVideoView: View {
    let url: URL
    let onClose: () -> Void
    @State private var player: AVPlayer = AVPlayer()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: player)
                .ignoresSafeArea()
            ThemedCloseButton(action: onClose)
                .padding(16)
        }
        .onAppear {
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            player.isMuted = false
            player.play()
        }
        .onDisappear { player.pause() }
    }
}

// MARK: - Actions

enum VideoActions {
    /// Saves a video to Photos (add-only permission).
    static func saveToPhotos(_ url: URL, done: @escaping (String) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { (status: PHAuthorizationStatus) in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { done("Allow Mace it AI to add photos in Settings › Privacy › Photos.") }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }, completionHandler: { (ok: Bool, _: Error?) in
                DispatchQueue.main.async { done(ok ? "Saved to Photos" : "Couldn't save the video") }
            })
        }
    }

    /// "Make another": new seed, same prompt, same picture.
    @MainActor
    static func makeAnother(_ v: VideoItem, entryID: UUID?) {
        guard let src = v.sourceImageID else {
            PopupCenter.shared.notice("Can't make another", message: "The picture this video was made from isn't in the Gallery any more.")
            return
        }
        let url = AppPaths.generatedFolder.appendingPathComponent(src)
        var s = v.settings
        s.randomSeed = true
        let job = VideoJob(kind: .animate, sourceImage: url, sourceImageID: src, prompt: v.parts.first?.prompt ?? "",
                           settings: s, character: nil, conversationID: v.conversationID, entryID: entryID)
        VideoController.shared.enqueue(job)
    }
}

// MARK: - Chat bubble

/// The video under a chat message: progress while it's made (stage, bar, elapsed time,
/// place in the queue), then the muted loop. Tap = full screen with sound; long-press =
/// Save to Photos, Share, Make another, Extend, Undo extend, Info, Delete.
struct ChatVideoBubble: View {
    let entry: ChatEntry
    @ObservedObject private var videos: VideoController = VideoController.shared
    @ObservedObject private var store: VideoStore = VideoStore.shared
    @EnvironmentObject private var app: AppState
    @State private var fullScreen = false
    @State private var showInfo = false

    private var item: VideoItem? { store.item(entry.videoID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let job = videos.job(entry: entry.id) {
                // The same card as in the feed and the Gallery.
                VideoJobCard(job: job)
                    .frame(width: 260)
            } else if entry.videoPending == true && entry.videoID == nil && entry.videoNote == nil {
                VideoProgressCard(entryID: entry.id)
            } else if let v = item {
                VideoTile(item: v, width: 230)
                    .onTapGesture { app.viewerVideo = v }
                    .contextMenu { VideoMenu(item: v, entryID: entry.id, onInfo: { showInfo = true }) }
                    .tint(Color.primary)
            } else if let note = entry.videoNote {
                ChatImageNote(icon: "video.slash", text: note, retry: nil)
                    .frame(width: 230, height: 90)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.surface))
            }
        }
        .fullScreenCover(isPresented: $fullScreen) {
            if let v = item { FullScreenVideoView(url: v.url, onClose: { fullScreen = false }) }
        }
        .sheet(isPresented: $showInfo) {
            if let v = item {
                VideoInfoSheet(item: v, onClose: { showInfo = false })
                    .themedSheetStyle(detents: [.medium, .large])
            }
        }
    }
}

/// The looping video with its length (and parts) in a corner.
struct VideoTile: View {
    let item: VideoItem
    let width: CGFloat

    private var ratio: CGFloat { CGFloat(max(1, item.width)) / CGFloat(max(1, item.height)) }

    var body: some View {
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(width: width)
            .overlay(LoopingVideoView(url: item.url))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .overlay(alignment: .bottomLeading) { VideoLengthBadge(item: item) }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct VideoLengthBadge: View {
    let item: VideoItem

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: item.sound ? "speaker.wave.2.fill" : "speaker.slash.fill").font(.system(size: 9))
            Text(item.lengthText + (item.parts.count > 1 ? " · \(item.parts.count) parts" : ""))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .padding(8)
    }
}

/// "Stage 1 · 5/8 · 0:23" with a bar, or "Waiting · 2nd in line".
struct VideoProgressCard: View {
    let entryID: UUID
    @ObservedObject private var videos: VideoController = VideoController.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { (context: TimelineViewDefaultContext) in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "video").foregroundStyle(Theme.accentGradient)
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Spacer(minLength: 4)
                    Text(elapsed(context.date)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                    Button { VideoController.shared.cancel(entry: entryID) } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop video")
                }
                ProgressView(value: active ? videos.progress : 0).tint(Theme.accent)
                Text(active ? videos.stage : "Waiting for the video before it")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(width: 230)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.border, lineWidth: 1))
        }
    }

    private var active: Bool { videos.isActive(entry: entryID) }

    private var title: String {
        if active { return "Recording video…" }
        if let p = videos.queuePosition(entry: entryID) { return "Video waiting · \(p) in line" }
        return "Video"
    }

    private func elapsed(_ now: Date) -> String {
        guard active, let s = videos.startedAt else { return "" }
        let t = Int(now.timeIntervalSince(s))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Long-press menu on a video (plain buttons, monochrome).
struct VideoMenu: View {
    let item: VideoItem
    let entryID: UUID?
    let onInfo: () -> Void
    @EnvironmentObject private var app: AppState

    var body: some View {
        Button {
            VideoActions.saveToPhotos(item.url) { (m: String) in app.showToast(m) }
        } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
        ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") }
        Button { VideoActions.makeAnother(item, entryID: entryID) } label: { Label("Make another", systemImage: "arrow.clockwise") }
        Button { VideoController.shared.extendRequest = item } label: { Label("Extend", systemImage: "forward.end") }
        if item.previousFileName != nil {
            Button { VideoStore.shared.undoExtend(item) } label: { Label("Undo extend", systemImage: "arrow.uturn.backward") }
        }
        Button(action: onInfo) { Label("Info", systemImage: "info.circle") }
        Button(role: .destructive) {
            VideoStore.shared.delete(item)
            if let e = entryID {
                CharacterStore.shared.update(e) { (x: inout ChatEntry) in x.videoID = nil; x.videoNote = nil }
            }
        } label: { Label("Delete", systemImage: "trash") }
    }
}

struct VideoInfoSheet: View {
    let item: VideoItem
    let onClose: () -> Void

    var body: some View {
        ThemedSheet(title: "Video info", onClose: onClose) {
            ScrollView {
                EditResendEntry(picture: nil, video: item)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                Text(item.info + "\nDeleted from server: " + (ServerCleanup.shared.status("v:" + item.id) ?? "not supported"))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
    }
}

/// Small "Animate" pill on pictures (greyed "Needs Cloud GPU" without one).
struct AnimateButton: View {
    let action: () -> Void
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "video").font(.system(size: 10, weight: .semibold))
                Text(pc.isCloud ? "Animate" : "Needs Cloud GPU").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.white.opacity(pc.isCloud ? 1 : 0.55))
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(8)
        .accessibilityLabel(pc.isCloud ? "Animate" : "Animate needs the Cloud GPU")
    }
}

/// The Animate and Extend sheets, opened from anywhere (chat, Gallery, viewer).
struct VideoSheetsHost: ViewModifier {
    @ObservedObject private var videos: VideoController = VideoController.shared
    @EnvironmentObject private var app: AppState

    private var extendBinding: Binding<VideoItem?> {
        Binding(get: { videos.extendRequest }, set: { (v: VideoItem?) in videos.extendRequest = v })
    }

    private var animateBinding: Binding<AnimateRequest?> {
        Binding(get: { videos.animateRequest }, set: { (v: AnimateRequest?) in videos.animateRequest = v })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: animateBinding) { (r: AnimateRequest) in
                AnimateSheet(request: r, onClose: { videos.animateRequest = nil })
                    .environmentObject(app)
                    .themedSheetStyle(detents: [.large])
            }
            .sheet(item: extendBinding) { (v: VideoItem) in
                ExtendVideoSheet(item: v, onClose: { videos.extendRequest = nil })
                    .environmentObject(app)
                    .themedSheetStyle(detents: [.medium, .large])
            }
    }
}
