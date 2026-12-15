import SwiftUI
import UIKit

/// Small icon-only copy button: light tap + a brief checkmark.
struct CopyIconButton: View {
    let text: String
    var label: String = "Copy"
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            Haptics.light()
            withAnimation(appSpring) { copied = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation(appSpring) { copied = false }
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(copied ? Theme.accent : Theme.textSecondary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Theme.fillStrong))
                .contentTransition(.symbolEffect(.replace))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}

/// Actions on a saved image, shared by the viewer's "…" menu and grid long-press menus.
@MainActor
enum ImageActions {
    static func copySeed(_ item: GalleryItem, app: AppState) {
        UIPasteboard.general.string = String(item.metadata.seed)
        Haptics.light()
        app.showToast("Seed copied")
    }

    static func copyPrompt(_ item: GalleryItem, app: AppState) {
        UIPasteboard.general.string = item.metadata.prompt
        Haptics.light()
        app.showToast("Prompt copied")
    }

    static func useForEdit(_ item: GalleryItem, app: AppState) {
        guard let image = UIImage(contentsOfFile: item.imageURL.path) else { return }
        app.attach(image)
        app.attachedSourcePrompt = item.metadata.prompt
        app.prompt = ""
        app.tab = .imagine
        app.focusRequest += 1
    }

    static func extend(_ item: GalleryItem, app: AppState) {
        useForEdit(item, app: app)
        // Give a closing full-screen viewer a moment before the sheet appears.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            app.showExtendEditor = true
        }
    }

    static func showInGallery(app: AppState) {
        withAnimation(appSpring) { app.tab = .gallery }
    }
}

/// Long-press menu items for an image in the feed or gallery (standard iOS menu:
/// monochrome icons, only Delete in red).
struct ImageContextMenuItems: View {
    let item: GalleryItem
    @EnvironmentObject private var app: AppState

    var body: some View {
        Button { ImageActions.copySeed(item, app: app) } label: { Label("Copy seed", systemImage: "number") }
        Button { ImageActions.copyPrompt(item, app: app) } label: { Label("Copy prompt", systemImage: "doc.on.doc") }
        Button { ImageActions.useForEdit(item, app: app) } label: { Label("Use for Edit", systemImage: "wand.and.rays") }
        Button { ImageActions.extend(item, app: app) } label: { Label("Extend", systemImage: "arrow.up.left.and.arrow.down.right") }
        UpscaleContextButtons(item: item)
        Button { VideoController.shared.animate(item) } label: {
            Label(VideoController.shared.available ? "Animate" : "Animate (needs Cloud GPU)", systemImage: "video")
        }
        Button { ImageActions.showInGallery(app: app) } label: { Label("Show in Gallery", systemImage: "photo.on.rectangle") }
        Divider()
        Button(role: .destructive) { app.pendingDelete = item } label: { Label("Delete", systemImage: "trash") }
    }
}

/// Frosted "…" menu for the viewer (aligned rows; Delete in red, icon and text).
struct ViewerMoreMenu: View {
    let item: GalleryItem
    let onUseForEdit: () -> Void
    let onExtend: () -> Void
    let onShowInGallery: () -> Void
    let onDelete: () -> Void
    @EnvironmentObject private var app: AppState
    @State private var open = false

    var body: some View {
        Button {
            Haptics.light()
            open = true
        } label: {
            CircleIconLabel(systemName: "ellipsis")
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("More")
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                row("Copy seed", "number") { ImageActions.copySeed(item, app: app) }
                row("Use for Edit", "wand.and.rays", action: onUseForEdit)
                row("Extend", "arrow.up.left.and.arrow.down.right", action: onExtend)
                row(VideoController.shared.available ? "Animate" : "Animate (needs Cloud GPU)", "video") {
                    app.viewerItem = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { VideoController.shared.animate(item) }
                }
                row("Show in Gallery", "photo.on.rectangle", action: onShowInGallery)
                Divider().opacity(0.3).padding(.vertical, 2)
                row("Delete", "trash", destructive: true, action: onDelete)
            }
            .padding(8)
            .frame(width: 240)
            .presentationCompactAdaptation(.popover)
            .presentationBackground(.ultraThinMaterial)
        }
    }

    private func row(_ title: String, _ icon: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            open = false
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                    .frame(width: 22)
                Text(title).font(.system(size: 15, weight: .medium))
                Spacer()
            }
            .foregroundStyle(destructive ? Theme.danger : Theme.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Viewer action bar button: icon + small label, accent glow while pressed.
struct BarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Capsule()
                    .fill(Theme.accentGradient)
                    .opacity(configuration.isPressed ? 0.35 : 0)
                    .padding(.horizontal, 6)
            }
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Native long-press menu with a preview of the picture (like Photos).
struct ImageContextMenu: ViewModifier {
    let item: GalleryItem
    var enabled: Bool = true

    // Explicit @ViewBuilder: older SDKs (Xcode 16) don't add it to ViewModifier.body.
    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .contextMenu {
                    ImageContextMenuItems(item: item)
                        .tint(Color.primary)
                } preview: {
                    ImageContextPreview(item: item)
                }
                // The app's accent tint would colour the menu icons; menus stay monochrome.
                .tint(Color.primary)
        } else {
            content
        }
    }
}

struct ImageContextPreview: View {
    let item: GalleryItem

    var body: some View {
        let w = CGFloat(max(1, item.metadata.width)), h = CGFloat(max(1, item.metadata.height))
        let scale = min(340 / w, 460 / h)
        ThumbnailView(url: item.imageURL, maxPixel: 600)
            .frame(width: w * scale, height: h * scale)
            .clipped()
    }
}

extension View {
    func imageContextMenu(_ item: GalleryItem, enabled: Bool = true) -> some View {
        modifier(ImageContextMenu(item: item, enabled: enabled))
    }
}
