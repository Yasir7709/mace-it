import SwiftUI

// MARK: - Models screen

/// One upscaler: name + selection radio, then pills ("Upscaler", "4x", variant, size).
struct UpscalerCard: View {
    let upscaler: ImportedUpscaler
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ModelCardTitleRow(title: upscaler.displayName, selected: selected)
            ModelBadgeRow(badges: UpscalerCard.badges(for: upscaler))
        }
        .modifier(CardChrome(selected: selected))
    }

    static let tint: Color = Color(red: 0.35, green: 0.85, blue: 0.75)

    static func badges(for upscaler: ImportedUpscaler) -> [BadgeItem] {
        var items: [BadgeItem] = []
        items.append(BadgeItem(text: "Upscaler", color: UpscalerCard.tint))
        items.append(BadgeItem(text: "\(upscaler.info.scale)x", color: nil))
        items.append(BadgeItem(text: upscaler.info.variantLabel, color: nil))
        items.append(BadgeItem(text: AppPaths.formatBytes(upscaler.sizeBytes), color: nil))
        return items
    }
}

/// The UPSCALERS section of the Models list.
struct UpscalersSection: View {
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var downloads: DownloadManager = DownloadManager.shared
    private var downloader: UpscalerDownloader { UpscalerDownloader.shared }

    /// Built-in upscalers that aren't in the app yet (shown with a Download button).
    private var notInstalled: [BuiltInUpscaler] {
        BuiltInUpscaler.all.filter { (b: BuiltInUpscaler) -> Bool in !models.isInstalled(b) }
    }

    /// Rows only (inside a Models group).
    var asRows: Bool = false

    var body: some View {
        if asRows {
            rows
        } else {
            Section { rows } header: { Text("Upscalers") } footer: {
                Text("ESRGAN / Real-ESRGAN models. Download once, then they work offline. Or use Import File for your own .pth / .safetensors. Long-press an image and choose Upscale.")
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        ForEach(models.upscalers) { (up: ImportedUpscaler) in
            row(up)
        }
        ForEach(notInstalled) { (b: BuiltInUpscaler) in
            BuiltInUpscalerCard(item: b, progress: downloads.progress[UpscalerDownloader.jobID(b)],
                                onDownload: { downloader.start(b, models: models) },
                                onPause: { downloader.pause(b) },
                                onResume: { downloader.resume(b) },
                                onCancel: { downloader.cancel(b) })
                .modifier(CardListRow())
        }
    }

    private func row(_ up: ImportedUpscaler) -> some View {
        UpscalerCard(upscaler: up, selected: models.activeUpscaler?.id == up.id)
            .modifier(CardListRow())
            .onTapGesture {
                withAnimation(appSpring) { models.selectUpscaler(up) }
            }
            .contextMenu {
                Button {
                    PopupCenter.shared.prompt("Rename upscaler", text: up.displayName) { (name: String) in
                        models.renameUpscaler(up.id, to: name)
                    }
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    withAnimation { models.deleteUpscaler(up) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
            .tint(Color.primary)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                    withAnimation { models.deleteUpscaler(up) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
    }
}

// MARK: - Upscale actions

@MainActor
enum UpscaleActions {
    static let noUpscalerNote: String = "Import an upscaler model (e.g. RealESRGAN_x4plus) from the Models screen, or tap Download there."

    static func start(_ item: GalleryItem, factor: Int, models: ModelStore, generator: GenerationController,
                      gallery: GalleryStore, app: AppState) {
        // The server (Cloud GPU / My PC) is the engine: its upscale model. The iPhone's
        // upscaler only when the phone is the engine or the server can't be reached.
        let pc = PCLink.shared
        if pc.canUpscale {
            Haptics.light()
            Task { @MainActor in
                if await pc.checkReachable() {
                    generator.upscaleOnPC(item, factor: factor, gallery: gallery)
                } else if let upscaler = models.activeUpscaler {
                    app.showToast("\(pc.serverName) isn't reachable, so this was upscaled on the iPhone.")
                    generator.upscale(item, factor: factor, upscaler: upscaler, gallery: gallery)
                } else {
                    app.showToast("\(pc.serverName) isn't reachable. " + noUpscalerNote)
                }
            }
            return
        }
        guard let upscaler = models.activeUpscaler else {
            app.showToast(pc.isActive ? "\(pc.serverName) has no upscale models. " + noUpscalerNote : noUpscalerNote)
            return
        }
        Haptics.light()
        if pc.isActive { app.showToast("\(pc.serverName) has no upscale models, so this is upscaled on the iPhone.") }
        generator.upscale(item, factor: factor, upscaler: upscaler, gallery: gallery)
    }
}

/// "Upscale ›  2x / 4x" submenu for long-press menus.
/// Long-press menu items: "Upscale 2x" / "Upscale 4x" (plain buttons; no system submenu).
struct UpscaleContextButtons: View {
    let item: GalleryItem
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController
    @EnvironmentObject private var gallery: GalleryStore

    var body: some View {
        if models.activeUpscaler == nil && !PCLink.shared.canUpscale {
            Button {
                app.showToast(UpscaleActions.noUpscalerNote)
            } label: {
                Label("Upscale", systemImage: "arrow.up.left.and.arrow.down.right")
            }
        } else {
            Button { run(2) } label: { Label("Upscale 2x", systemImage: "arrow.up.left.and.arrow.down.right") }
            Button { run(4) } label: { Label("Upscale 4x", systemImage: "arrow.up.left.and.arrow.down.right") }
        }
    }

    private func run(_ factor: Int) {
        UpscaleActions.start(item, factor: factor, models: models, generator: generator, gallery: gallery, app: app)
    }
}

// MARK: - Built-in downloads

/// A built-in upscaler that isn't installed yet: Download, then progress with
/// Pause / Resume / Cancel (Import File stays available as a backup).
struct BuiltInUpscalerCard: View {
    let item: BuiltInUpscaler
    let progress: DownloadProgress?
    let onDownload: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                Spacer(minLength: 6)
                DownloadButtons(progress: progress, onDownload: onDownload, onPause: onPause,
                                onResume: onResume, onCancel: onCancel)
            }
            ModelBadgeRow(badges: BuiltInUpscalerCard.badges(for: item))
            if let p = progress {
                DownloadProgressLine(progress: p)
                if p.error != nil {
                    Text("Backup: download the .pth in Safari, then use Import File.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                }
            } else {
                Text("Not installed · downloads from the official Real-ESRGAN GitHub page")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(2)
            }
        }
        .modifier(CardChrome(selected: false))
    }

    static func badges(for item: BuiltInUpscaler) -> [BadgeItem] {
        return [
            BadgeItem(text: "Upscaler", color: UpscalerCard.tint),
            BadgeItem(text: "4x", color: nil),
            BadgeItem(text: item.kind.capitalized, color: nil),
            BadgeItem(text: item.sizeText, color: nil)
        ]
    }
}

/// Download / Pause / Resume (+ Cancel) for any built-in download.
struct DownloadButtons: View {
    let progress: DownloadProgress?
    let onDownload: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let p = progress {
                if p.finishing {
                    ProgressView().tint(Theme.accent)
                } else if p.paused {
                    SmallPillButton(title: "Resume", systemImage: "play.fill", filled: true, action: onResume)
                    DownloadIconButton(systemImage: "xmark", label: "Cancel download", action: onCancel)
                } else {
                    SmallPillButton(title: "Pause", systemImage: "pause.fill", filled: false, action: onPause)
                    DownloadIconButton(systemImage: "xmark", label: "Cancel download", action: onCancel)
                }
            } else {
                SmallPillButton(title: "Download", systemImage: "arrow.down.circle", filled: true, action: onDownload)
            }
        }
    }
}

struct DownloadIconButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.fillStrong))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Bar + "1.8 / 4.3 GB · 12.4 MB/s · 3 min left" (or the error).
struct DownloadProgressLine: View {
    let progress: DownloadProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: progress.fraction)
                .tint(Theme.accent)
            Text(progress.text)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let e = progress.error {
                Text(e)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Compact pill button used on cards (Download / Pause / Resume / Retry).
struct SmallPillButton: View {
    let title: String
    let systemImage: String
    let filled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(filled ? Color.white : Theme.fillStrong))
            .foregroundStyle(filled ? Color.black : Theme.textPrimary)
        }
        .buttonStyle(.plain)
    }
}
