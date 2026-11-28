import SwiftUI

/// Gallery tab: every saved image, newest first.
struct GalleryView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var gallery: GalleryStore

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Gallery")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                Text("\(gallery.items.count)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)

            if gallery.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.5))
                    Text("Nothing here yet")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Images you create are saved here (and in the Files app under Lumina › Generated).")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 40)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(gallery.items) { item in
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay(ThumbnailView(url: item.imageURL, maxPixel: 360))
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .contentShape(Rectangle())
                                .onTapGesture { app.viewerItem = item }
                                .contextMenu {
                                    Button(role: .destructive) {
                                        withAnimation(appSpring) { gallery.delete(item) }
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 3)
                    .padding(.bottom, 40)
                }
            }
        }
    }
}
