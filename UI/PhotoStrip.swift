import SwiftUI
import UIKit
import Photos

/// Library button (dark rounded square) followed by large rounded recent photos.
/// Tapping a photo starts Edit Picture.
struct PhotoStrip: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var photos: RecentPhotosStore

    private let side: CGFloat = 84
    private let radius: CGFloat = 20

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                AttachMenu {
                    ZStack {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Color(white: 0.11))
                        Circle()
                            .fill(Color(white: 0.2))
                            .overlay(Circle().stroke(Color.white.opacity(0.1), lineWidth: 1))
                            .frame(width: 48, height: 48)
                            .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 19, weight: .light))
                            .foregroundStyle(.white)
                    }
                    .frame(width: side, height: side)
                    .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                }
                .accessibilityLabel("Choose a photo")

                switch photos.access {
                case .full:
                    ForEach(photos.photos) { photo in
                        RecentPhotoThumb(asset: photo.asset, side: side, radius: radius)
                            .onTapGesture {
                                photos.fullImage(for: photo.asset) { image in
                                    if let image = image {
                                        // Small files only: read the saved prompt (PNGs made here).
                                        photos.originalData(for: photo.asset) { data in
                                            app.attach(image, data: (data?.count ?? 0) < 40_000_000 ? data : nil)
                                        }
                                        app.showToast("Edit Picture: describe the change")
                                    }
                                }
                            }
                    }
                case .notDetermined:
                    accessHint(text: "Allow access to show recent photos") {
                        photos.requestAccess()
                    }
                case .limited, .denied:
                    accessHint(text: "Allow access") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
        }
        .frame(height: side + 4)
    }

    private func accessHint(text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 13, weight: .light))
                Text(text)
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(Color.white.opacity(0.75))
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(.ultraThinMaterial, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.leading, 4)
    }
}

/// The + / camera menu: Photos, Camera, Files.
struct AttachMenu<Label: View>: View {
    @EnvironmentObject private var app: AppState
    @ViewBuilder let label: () -> Label

    private var items: [ThemedMenuItem] {
        var list: [ThemedMenuItem] = [ThemedMenuItem(title: "Photo Library", systemImage: "photo.on.rectangle",
                                                     action: { app.showPhotoPicker = true })]
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            list.append(ThemedMenuItem(title: "Take Photo", systemImage: "camera", action: { app.showCamera = true }))
        }
        list.append(ThemedMenuItem(title: "Choose from Files", systemImage: "folder",
                                   action: { app.showImageFileImporter = true }))
        return list
    }

    var body: some View {
        ThemedMenu(items: items, title: "Attach", width: 230, arrowEdge: .bottom) {
            label()
        }
    }
}

struct RecentPhotoThumb: View {
    @EnvironmentObject private var photos: RecentPhotosStore
    let asset: PHAsset
    let side: CGFloat
    var radius: CGFloat = 20
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image = image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.white.opacity(0.06)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .onAppear {
            if image == nil {
                photos.thumbnail(for: asset, side: side) { img in
                    DispatchQueue.main.async { self.image = img }
                }
            }
        }
    }
}

/// Camera capture (UIKit's image picker, the simplest well-known API).
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onImage(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
