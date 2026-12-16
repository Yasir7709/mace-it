import SwiftUI
import UIKit

/// Imagine tab: prompt bubble + live placeholder cards, then a 2-column feed.
struct FeedView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var generator: GenerationController
    @ObservedObject private var videoStore: VideoStore = VideoStore.shared

    // Split into pieces so Xcode 16.4 type-checks it quickly.
    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                activeSections
                VideoJobsSection()
                waitingSections
                feed
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 260) // room for the floating composer
            .animation(appSpring, value: generator.isGenerating)
            .animation(appSpring, value: generator.queue.count)
            .animation(appSpring, value: generator.upscaleStatus == nil)
            .animation(appSpring, value: generator.pendingUpscales.count)
            .animation(appSpring, value: gallery.items.count)
        }
        .scrollDismissesKeyboard(.interactively)
        // Tapping outside a text field hides the keyboard.
        .simultaneousGesture(TapGesture().onEnded { KeyboardHider.hide() })
    }

    /// The image being made, or the NEW image being upscaled.
    @ViewBuilder
    private var activeSections: some View {
        // Only real generations (an upscale has no prompt or jobs: that left an
        // empty grey bubble on the right before).
        if generator.isGenerating && !generator.visibleJobs.isEmpty {
            GeneratingSection()
                .transition(.move(edge: .top).combined(with: .opacity))
        }
        if let status = generator.upscaleStatus {
            UpscaleFeedSection(status: status) { generator.stopUpscale() }
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// Waiting upscales and jobs, in order (#2, #3, …).
    @ViewBuilder
    private var waitingSections: some View {
        ForEach(Array(generator.pendingUpscales.enumerated()), id: \.element.id) { (index: Int, request: UpscaleRequest) in
            QueuedUpscaleSection(request: request, position: index + 2, paused: generator.queuePaused)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
        ForEach(Array(generator.queue.enumerated()), id: \.element.id) { (index: Int, job: QueuedGeneration) in
            QueuedJobSection(job: job, position: index + 2, paused: generator.queuePaused)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var isEmpty: Bool {
        gallery.items.isEmpty && videoStore.items.isEmpty && !generator.isGenerating && generator.queue.isEmpty
            && generator.pendingUpscales.isEmpty && !VideoController.shared.isBusy
    }

    @ViewBuilder
    private var feed: some View {
        if isEmpty {
            EmptyFeedView()
                .padding(.top, 60)
        } else {
            MasonryGrid(entries: FeedEntry.merged(gallery.items, videoStore.items),
                        onTap: { (item: GalleryItem) in app.viewerItem = item },
                        onTapVideo: { (v: VideoItem) in app.viewerVideo = v })
        }
    }
}

/// One feed item: a picture or a video (mixed in creation order, newest first).
enum FeedEntry: Identifiable {
    case image(GalleryItem)
    case video(VideoItem)

    var id: String {
        switch self {
        case .image(let i): return "i:" + i.id
        case .video(let v): return "v:" + v.id
        }
    }

    var date: Date {
        switch self {
        case .image(let i): return i.metadata.createdAt
        case .video(let v): return v.createdAt
        }
    }

    /// Height / width.
    var ratio: Double {
        switch self {
        case .image(let i): return Double(max(1, i.metadata.height)) / Double(max(1, i.metadata.width))
        case .video(let v): return Double(max(1, v.height)) / Double(max(1, v.width))
        }
    }

    static func merged(_ images: [GalleryItem], _ videos: [VideoItem]) -> [FeedEntry] {
        let all: [FeedEntry] = images.map { FeedEntry.image($0) } + videos.map { FeedEntry.video($0) }
        return all.sorted { (a: FeedEntry, b: FeedEntry) -> Bool in a.date > b.date }
    }
}

/// Two columns, each item placed in the currently shorter column.
struct MasonryGrid: View {
    let entries: [FeedEntry]
    let onTap: (GalleryItem) -> Void
    let onTapVideo: (VideoItem) -> Void

    private var columns: ([FeedEntry], [FeedEntry]) {
        var left: [FeedEntry] = []
        var right: [FeedEntry] = []
        var leftHeight: Double = 0
        var rightHeight: Double = 0
        for e in entries {
            if leftHeight <= rightHeight {
                left.append(e)
                leftHeight += e.ratio
            } else {
                right.append(e)
                rightHeight += e.ratio
            }
        }
        return (left, right)
    }

    var body: some View {
        let cols = columns
        HStack(alignment: .top, spacing: 8) {
            // Two equal columns, even when one is empty.
            MasonryColumn(entries: cols.0, onTap: onTap, onTapVideo: onTapVideo)
            MasonryColumn(entries: cols.1, onTap: onTap, onTapVideo: onTapVideo)
        }
    }
}

struct MasonryColumn: View {
    let entries: [FeedEntry]
    let onTap: (GalleryItem) -> Void
    let onTapVideo: (VideoItem) -> Void

    var body: some View {
        LazyVStack(spacing: 8) {
            ForEach(entries) { (e: FeedEntry) in
                switch e {
                case .image(let item):
                    FeedCard(item: item)
                        .onTapGesture { onTap(item) }
                        .imageContextMenu(item)
                case .video(let v):
                    FeedVideoCard(item: v)
                        .onTapGesture { onTapVideo(v) }
                        .contextMenu { VideoMenu(item: v, entryID: VideoExtend.entry(for: v), onInfo: { onTapVideo(v) }) }
                        .tint(Color.primary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

struct FeedCard: View {
    let item: GalleryItem

    var body: some View {
        let ratio = CGFloat(max(1, item.metadata.width)) / CGFloat(max(1, item.metadata.height))
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay(ThumbnailView(url: item.imageURL, maxPixel: 1100))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .transition(.scale(scale: 0.9).combined(with: .opacity))
    }
}

struct GeneratingSection: View {
    @EnvironmentObject private var generator: GenerationController

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            // The prompt, like a chat bubble.
            HStack {
                Spacer(minLength: 40)
                Text(generator.activePrompt)
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .lineLimit(4)
            }

            PCStuckCard()
            let jobs = generator.visibleJobs
            // Two columns like the feed; 3–4 images wrap onto a second row.
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8, alignment: .top),
                                GridItem(.flexible(), spacing: 8, alignment: .top)], spacing: 8) {
                ForEach(jobs) { job in
                    GeneratingCard(job: job,
                                   width: generator.activeWidth,
                                   height: generator.activeHeight,
                                   info: generator.activeInfo,
                                   status: generator.statusText)
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                }
            }
        }
    }
}

struct GeneratingCard: View {
    let job: GenerationJob
    let width: Int
    let height: Int
    let info: String
    let status: String

    @State private var pulse = false

    var body: some View {
        let ratio = CGFloat(max(1, width)) / CGFloat(max(1, height))
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay(background)
            .overlay(alignment: .bottomLeading) { caption }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
            .onAppear {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }

    @ViewBuilder
    private var background: some View {
        if let preview = job.preview {
            Image(uiImage: preview)
                .resizable()
                .interpolation(.medium)
                .scaledToFill()
        } else {
            LinearGradient(colors: [Color(white: 0.12), Color(white: pulse ? 0.2 : 0.08)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(stepText)
                .font(.system(size: 13, weight: .semibold))
            TimelineView(.periodic(from: Date(), by: 0.1)) { context in
                Text(elapsedText(now: context.date))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .opacity(0.8)
            }
            Text(info)
                .font(.system(size: 10))
                .opacity(0.7)
                .lineLimit(2)
            ProgressView(value: Double(job.step), total: Double(max(1, job.total)))
                .tint(Theme.accent)
                .padding(.top, 2)
        }
        .foregroundStyle(.white)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.75)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private var stepText: String {
        switch job.state {
        case .waiting:
            return job.index == 0 ? (status.isEmpty ? "Starting…" : status) : "Waiting…"
        case .running:
            return job.step == 0 ? (status.isEmpty ? "Starting…" : status) : "Sampling… \(job.step)/\(job.total)"
        case .done:
            return "Done"
        case .failed:
            return "Failed"
        }
    }

    private func elapsedText(now: Date) -> String {
        guard let start = job.startedAt else { return "0.0s" }
        return formatElapsed(now.timeIntervalSince(start))
    }
}

struct EmptyFeedView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.accentGradient)
            Text(AppInfo.fullName)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Theme.accentGradient)
            Text("Type to imagine")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("Everything runs on your iPhone.\nImport an SD 1.5 or SDXL model from the menu, or try the preview engine now.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(Color.white.opacity(0.55))
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A job waiting in the queue: its prompt and placeholder cards ("Queued · #2").
struct QueuedJobSection: View {
    let job: QueuedGeneration
    let position: Int
    let paused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            HStack {
                Spacer(minLength: 40)
                Text(job.prompt)
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .lineLimit(4)
            }
            let size = job.size
            let ratio = CGFloat(max(1, size.0)) / CGFloat(max(1, size.1))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8, alignment: .top),
                                GridItem(.flexible(), spacing: 8, alignment: .top)], spacing: 8) {
                ForEach(0..<max(1, job.settings.batchSize), id: \.self) { _ in
                    Color.clear
                        .aspectRatio(ratio, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .background(Color(white: 0.09))
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(paused ? "Paused - open the app to continue" : "Queued · #\(position)")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("\(job.modelName) · \(job.settings.steps) steps")
                                    .font(.system(size: 10))
                                    .opacity(0.7)
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.white)
                            .padding(10)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                }
            }
        }
    }
}
