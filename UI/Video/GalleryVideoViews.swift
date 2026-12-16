import SwiftUI

/// Gallery: the videos in a row at the top (play icon + length). Tap = full screen with
/// sound; long-press = Save to Photos, Share, Make another, Extend, Info, Delete.
struct GalleryVideosStrip: View {
    var selecting: Bool = false
    @Binding var selected: Set<String>
    @ObservedObject private var store: VideoStore = VideoStore.shared

    var body: some View {
        if !store.items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("VIDEOS · \(store.items.count)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 6)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.items) { (v: VideoItem) in
                            GalleryVideoTile(item: v, selecting: selecting, selected: $selected)
                        }
                    }
                    .padding(.horizontal, 3)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

struct GalleryVideoTile: View {
    let item: VideoItem
    var selecting: Bool = false
    @Binding var selected: Set<String>
    @State private var poster: UIImage?
    @State private var showInfo = false
    @EnvironmentObject private var app: AppState

    var body: some View {
        ZStack {
            if let p = poster {
                Image(uiImage: p).resizable().scaledToFill()
            } else {
                Rectangle().fill(Theme.surface)
            }
            Image(systemName: "play.fill")
                .font(.system(size: 22))
                .foregroundStyle(Color.white)
                .shadow(color: .black.opacity(0.5), radius: 4)
        }
        .frame(width: 110, height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottomLeading) { VideoLengthBadge(item: item).scaleEffect(0.9, anchor: .bottomLeading) }
        .contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
            if selecting {
                Image(systemName: selected.contains("v:" + item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.white)
                    .shadow(color: .black.opacity(0.5), radius: 3)
                    .padding(6)
            }
        }
        .onTapGesture {
            if selecting {
                let k = "v:" + item.id
                if selected.contains(k) { selected.remove(k) } else { selected.insert(k) }
            } else {
                app.viewerVideo = item
            }
        }
        .contextMenu { VideoMenu(item: item, entryID: VideoExtend.entry(for: item), onInfo: { showInfo = true }) }
        .tint(Color.primary)
        .task(id: item.fileName) { poster = await VideoFrames.poster(item.url) }
        .sheet(isPresented: $showInfo) {
            VideoInfoSheet(item: item, onClose: { showInfo = false })
                .themedSheetStyle(detents: [.medium, .large])
        }
    }
}
