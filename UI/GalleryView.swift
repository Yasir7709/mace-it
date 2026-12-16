import SwiftUI

/// Gallery tab: every saved image, newest first. "Select" lets you pick several
/// images to save, share or delete at once.
struct GalleryView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var gallery: GalleryStore
    @EnvironmentObject private var generator: GenerationController
    @ObservedObject private var videoStore: VideoStore = VideoStore.shared

    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var confirmDelete = false
    @State private var saving = false

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    private var selectedItems: [GalleryItem] {
        gallery.items.filter { selected.contains($0.id) }
    }

    /// Videos are selected as "v:<id>".
    private var selectedVideos: [VideoItem] {
        videoStore.items.filter { selected.contains("v:" + $0.id) }
    }

    private var allIDs: [String] { gallery.items.map { $0.id } + videoStore.items.map { "v:" + $0.id } }

    private func deleteVideo(_ v: VideoItem) {
        if let e = VideoExtend.entry(for: v) {
            CharacterStore.shared.update(e) { (x: inout ChatEntry) in x.videoID = nil }
        }
        VideoStore.shared.delete(v)
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            if gallery.items.isEmpty && !hasUpscaleCells && VideoStore.shared.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.5))
                    Text("Nothing here yet")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Images you create are saved here (and in the Files app under Mace it AI › Generated).")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 40)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VideoJobsSection(chatToo: true)
                        .padding(.horizontal, 3)
                    GalleryVideosStrip(selecting: selecting, selected: $selected)
                    LazyVGrid(columns: columns, spacing: 3) {
                        upscaleCells
                        ForEach(gallery.items) { item in
                            cell(item)
                        }
                    }
                    .padding(.horizontal, 3)
                    .padding(.bottom, selecting ? 110 : 40)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if selecting {
                actionBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(appSpring, value: selecting)
        .themedConfirm(isPresented: $confirmDelete,
                       title: "Delete \(selected.count) item\(selected.count == 1 ? "" : "s")?",
                       message: "They are removed from the app. Copies already saved to Photos stay there.",
                       confirmTitle: "Delete \(selected.count)") {
            for item in selectedItems { gallery.delete(item) }
            for v in selectedVideos { deleteVideo(v) }
            selected.removeAll()
            selecting = false
        }
    }

    // MARK: Pieces

    private var hasUpscaleCells: Bool {
        generator.upscaleStatus != nil || !generator.pendingUpscales.isEmpty
    }

    /// The NEW image being upscaled (and waiting ones), first in the grid.
    @ViewBuilder
    private var upscaleCells: some View {
        if let status = generator.upscaleStatus {
            UpscaleGalleryCell(status: status) { generator.stopUpscale() }
        }
        ForEach(Array(generator.pendingUpscales.enumerated()), id: \.element.id) { (index: Int, request: UpscaleRequest) in
            QueuedUpscaleCard(request: request, position: index + 2, paused: generator.queuePaused, compact: true)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if selecting {
                Text(selected.isEmpty ? "Select images" : "\(selected.count) selected")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
            } else {
                Text("Gallery")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                Text("\(gallery.items.count + videoStore.items.count)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if selecting {
                Button(selected.count == allIDs.count ? "Deselect All" : "Select All") {
                    if selected.count == allIDs.count {
                        selected.removeAll()
                    } else {
                        selected = Set(allIDs)
                    }
                }
                .font(.subheadline.weight(.medium))
            }
            if !gallery.items.isEmpty || !videoStore.items.isEmpty {
                Button(selecting ? "Done" : "Select") {
                    selecting.toggle()
                    if !selecting { selected.removeAll() }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Capsule().fill(Color.white.opacity(selecting ? 1 : 0.12)))
                .foregroundStyle(selecting ? Color.black : Color.white)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private func cell(_ item: GalleryItem) -> some View {
        let isSelected = selected.contains(item.id)
        return Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay(ThumbnailView(url: item.imageURL, maxPixel: 800))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                if selecting {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.black.opacity(isSelected ? 0.25 : 0))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.white, lineWidth: isSelected ? 3 : 0)
                        )
                }
            }
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.8))
                        .shadow(color: .black.opacity(0.5), radius: 3)
                        .padding(6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if selecting {
                    if isSelected { selected.remove(item.id) } else { selected.insert(item.id) }
                } else {
                    app.viewerItem = item
                }
            }
            .imageContextMenu(item, enabled: !selecting)
    }

    private var actionBar: some View {
        HStack(spacing: 0) {
            barButton("Save", systemImage: saving ? "hourglass" : "square.and.arrow.down") {
                saveSelected()
            }
            .disabled(selected.isEmpty || saving)

            ShareLink(items: selectedItems.map { $0.imageURL } + selectedVideos.map { $0.url }) {
                barLabel("Share", systemImage: "square.and.arrow.up")
            }
            .disabled(selected.isEmpty)

            barButton("Delete", systemImage: "trash") {
                confirmDelete = true
            }
            .disabled(selected.isEmpty)
        }
        .opacity(selected.isEmpty ? 0.5 : 1)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Color.white.opacity(0.1), lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private func barButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(title, systemImage: systemImage) }
            .buttonStyle(PressableStyle())
    }

    private func barLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: systemImage).font(.system(size: 19, weight: .light))
            Text(title).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle())
    }

    /// Saves the selected images to Photos one after another (add-only permission).
    private func saveSelected() {
        let urls = selectedItems.map { $0.imageURL }
        // Videos go to Photos as videos.
        for v in selectedVideos { VideoActions.saveToPhotos(v.url) { (_: String) in } }
        guard !urls.isEmpty else {
            if !selectedVideos.isEmpty { app.showToast("Saved \(selectedVideos.count) video\(selectedVideos.count == 1 ? "" : "s") to Photos") }
            return
        }
        saving = true
        var remaining = urls
        var savedCount = 0
        var lastError: String?
        func next() {
            guard let url = remaining.first else {
                saving = false
                app.showToast(lastError ?? "Saved \(savedCount) image\(savedCount == 1 ? "" : "s") to Photos")
                return
            }
            remaining.removeFirst()
            PhotoSaver.save(fileURL: url) { ok, message in
                if ok { savedCount += 1 } else { lastError = message }
                next()
            }
        }
        next()
    }
}
