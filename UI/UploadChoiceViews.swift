import SwiftUI
import UIKit

/// After picking a picture from Photos, Files or the camera: Edit, Extend or Animate
/// (shown at the top of the composer until one is tapped).
struct UploadChoiceRow: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What do you want to do with this picture?")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 8) {
                ThemedPillButton(title: "Edit", systemImage: "wand.and.rays", style: .glass, height: 38, action: edit)
                ThemedPillButton(title: "Extend", systemImage: "arrow.up.left.and.arrow.down.right", style: .glass,
                                 height: 38, action: extend)
                ThemedPillButton(title: "Animate", systemImage: "video", style: .gradient, height: 38, action: animate)
            }
        }
        .padding(.horizontal, 4)
    }

    private func edit() {
        Haptics.light()
        withAnimation(appSpring) { app.uploadChoicePending = false }
        app.focusRequest += 1
    }

    private func extend() {
        Haptics.light()
        withAnimation(appSpring) { app.uploadChoicePending = false }
        app.showExtendEditor = true
    }

    private func animate() {
        Haptics.light()
        withAnimation(appSpring) { app.uploadChoicePending = false }
        guard let image = app.extendOriginal ?? app.attachedImage else { return }
        VideoController.shared.animate(image: image)
    }
}

/// Animate for pictures that aren't in the Gallery (uploaded from Photos / Files, no app info).
extension VideoController {
    /// The picture is saved as a PNG first (the first frame); the size comes from the picture.
    func animate(image: UIImage) {
        guard available else {
            PopupCenter.shared.notice("Needs Cloud GPU", message: "Videos are made on the Cloud GPU. Pick it in Settings › Servers.")
            return
        }
        guard let url = AnimateUploads.save(image) else {
            PopupCenter.shared.notice("Animate", message: "The picture couldn't be prepared. Try picking it again.")
            return
        }
        // No imageID: an outside picture starts with an empty motion prompt.
        animateRequest = AnimateRequest(imageURL: url, imageID: nil)
    }
}

/// Uploaded pictures used for Animate (kept in Caches; never sent anywhere but the Cloud GPU job).
enum AnimateUploads {
    static var folder: URL {
        let base: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("AnimateUploads", isDirectory: true)
    }

    static func save(_ image: UIImage) -> URL? {
        let dir: URL = folder
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = image.pngData() else { return nil }
        let url: URL = dir.appendingPathComponent(UUID().uuidString + ".png")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}

/// "Animate" next to Paint area / Extend while a picture is attached (always available).
struct AttachmentAnimatePill: View {
    let image: UIImage

    var body: some View {
        Button {
            Haptics.light()
            VideoController.shared.animate(image: image)
        } label: {
            Label("Animate", systemImage: "video")
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(Capsule().fill(Color.white.opacity(0.14)))
                .foregroundStyle(Color.white)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Animate this picture")
    }
}
