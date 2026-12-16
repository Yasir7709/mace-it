import SwiftUI

// MARK: - Progress cards (right after "Make video")

/// Videos being made / waiting, as placeholder cards (the first frame blurred, the stage,
/// a bar, elapsed time, Cancel). `chatToo` = also the ones started from chat (Gallery).
struct VideoJobsSection: View {
    var chatToo: Bool = false
    @ObservedObject private var videos: VideoController = VideoController.shared

    private var jobs: [VideoJob] {
        let all: [VideoJob] = (videos.active.map { [$0] } ?? []) + videos.queue
        return chatToo ? all : all.filter { $0.entryID == nil }
    }

    var body: some View {
        if !jobs.isEmpty {
            VStack(spacing: 8) {
                ForEach(jobs) { (job: VideoJob) in
                    VideoJobCard(job: job)
                }
            }
        }
    }
}

struct VideoJobCard: View {
    let job: VideoJob
    @ObservedObject private var videos: VideoController = VideoController.shared
    @State private var frame: UIImage?

    private var isActive: Bool { videos.active?.id == job.id }
    private var position: Int { (videos.queue.firstIndex { $0.id == job.id } ?? 0) + 1 }

    /// "Wan 2.2 · 10 s"
    private var modelLine: String {
        let engine: VideoEngine = job.settings.engine
        return engine.shortName + " · \(job.settings.duration) s" + (engine == .ltx && job.settings.sound ? " · sound" : "")
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { (context: TimelineViewDefaultContext) in
            // The text sets the card's size; the blurred first frame sits behind it (clipped),
            // so the step, bar, time and Cancel are always visible.
            VideoJobCardContent(title: isActive ? (videos.stage.isEmpty ? "Getting ready…" : videos.stage)
                                    : "Waiting in queue (\(position) ahead)",
                                progress: isActive ? videos.progress : 0,
                                elapsed: elapsed(context.date), modelLine: modelLine,
                                prompt: job.prompt.isEmpty ? "Prompt: automatic" : job.prompt,
                                onCancel: { videos.cancel(job: job.id) })
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { VideoJobBackground(image: frame) }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.border, lineWidth: 1))
        }
        .task(id: job.id) { frame = await VideoJobCard.firstFrame(job) }
    }

    private func elapsed(_ now: Date) -> String {
        guard isActive, let s = videos.startedAt else { return "0:00" }
        let t = max(0, Int(now.timeIntervalSince(s)))
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    static func firstFrame(_ job: VideoJob) async -> UIImage? {
        if let url = job.sourceImage { return await ThumbnailCache.shared.thumbnail(for: url, maxPixel: 400) }
        if case .extend(let id) = job.kind, let v = await MainActor.run(body: { VideoStore.shared.item(id) }) {
            return await VideoFrames.poster(v.url)
        }
        return nil
    }
}

/// Step, elapsed time, Cancel, the bar, model · length, prompt.
struct VideoJobCardContent: View {
    let title: String
    let progress: Double
    let elapsed: String
    let modelLine: String
    let prompt: String
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "video.fill").foregroundStyle(Theme.accentGradient)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(elapsed).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(Color.white.opacity(0.85))
                VideoCancelButton(action: onCancel)
            }
            ProgressView(value: min(1, max(0, progress))).tint(Theme.accent)
            Text(modelLine).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.white.opacity(0.85))
            Text(prompt)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.75))
                .lineLimit(2)
        }
        .padding(14)
        .frame(minHeight: 130, alignment: .top)
    }
}

struct VideoJobBackground: View {
    let image: UIImage?

    var body: some View {
        // The picture fills the card's size (overlay + clipped) and never makes it bigger.
        Rectangle()
            .fill(Theme.surface)
            .overlay {
                if let i = image {
                    Image(uiImage: i).resizable().scaledToFill().blur(radius: 18).opacity(0.7)
                }
            }
            .overlay(LinearGradient(colors: [Color.black.opacity(0.15), Color.black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            .clipped()
    }
}

struct VideoCancelButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.black.opacity(0.5)))
                .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cancel video")
    }
}

// MARK: - Feed card

/// A finished video in the Imagine feed: muted loop, play icon and length.
struct FeedVideoCard: View {
    let item: VideoItem

    var body: some View {
        let ratio = CGFloat(max(1, item.width)) / CGFloat(max(1, item.height))
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay(LoopingVideoView(url: item.url))
            .overlay(alignment: .topTrailing) {
                Image(systemName: "play.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.black.opacity(0.5)))
                    .padding(8)
            }
            .overlay(alignment: .bottomLeading) { VideoLengthBadge(item: item) }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

// MARK: - "Video ready"

/// Haptic + "Video ready · View" when a video finishes (opens it in the viewer).
struct VideoReadyBanner: ViewModifier {
    @ObservedObject private var videos: VideoController = VideoController.shared
    @EnvironmentObject private var app: AppState

    func body(content: Content) -> some View {
        content
            .onChange(of: videos.justFinished?.id) { (_: String?, id: String?) in
                guard id != nil, let v = videos.justFinished else { return }
                Haptics.light()
                app.showToast("Video ready", actionTitle: "View") {
                    app.viewerVideo = v
                }
            }
    }
}
