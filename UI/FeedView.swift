import SwiftUI
import UIKit

/// Imagine tab: prompt bubble + live placeholder cards, then a 2-column feed.
struct FeedView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var generator: GenerationController

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if generator.isGenerating {
                    GeneratingSection()
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if gallery.items.isEmpty && !generator.isGenerating {
                    EmptyFeedView()
                        .padding(.top, 60)
                } else {
                    MasonryGrid(items: gallery.items) { item in
                        app.viewerItem = item
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 260) // room for the floating composer
            .animation(appSpring, value: generator.isGenerating)
            .animation(appSpring, value: gallery.items.count)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

/// Two columns, each item placed in the currently shorter column.
struct MasonryGrid: View {
    let items: [GalleryItem]
    let onTap: (GalleryItem) -> Void

    private var columns: ([GalleryItem], [GalleryItem]) {
        var left: [GalleryItem] = []
        var right: [GalleryItem] = []
        var leftHeight: Double = 0
        var rightHeight: Double = 0
        for item in items {
            let ratio = Double(max(1, item.metadata.height)) / Double(max(1, item.metadata.width))
            if leftHeight <= rightHeight {
                left.append(item)
                leftHeight += ratio
            } else {
                right.append(item)
                rightHeight += ratio
            }
        }
        return (left, right)
    }

    var body: some View {
        let cols = columns
        HStack(alignment: .top, spacing: 8) {
            // Two equal columns, even when one is empty.
            LazyVStack(spacing: 8) {
                ForEach(cols.0) { item in
                    FeedCard(item: item)
                        .onTapGesture { onTap(item) }
                        .contextMenu { ImageContextMenuItems(item: item) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
            LazyVStack(spacing: 8) {
                ForEach(cols.1) { item in
                    FeedCard(item: item)
                        .onTapGesture { onTap(item) }
                        .contextMenu { ImageContextMenuItems(item: item) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }
}

struct FeedCard: View {
    let item: GalleryItem

    var body: some View {
        let ratio = CGFloat(max(1, item.metadata.width)) / CGFloat(max(1, item.metadata.height))
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay(ThumbnailView(url: item.imageURL, maxPixel: 600))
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
