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
    @ObservedObject private var downloader: UpscalerDownloader = UpscalerDownloader.shared
    @State private var renaming: ImportedUpscaler?
    @State private var renameText: String = ""

    /// Built-in upscalers that aren't in the app yet (shown with a Download button).
    private var notInstalled: [BuiltInUpscaler] {
        BuiltInUpscaler.all.filter { (b: BuiltInUpscaler) -> Bool in !models.isInstalled(b) }
    }

    var body: some View {
        Section {
            ForEach(models.upscalers) { (up: ImportedUpscaler) in
                row(up)
            }
            ForEach(notInstalled) { (b: BuiltInUpscaler) in
                BuiltInUpscalerCard(item: b, state: downloader.states[b.id],
                                    onDownload: { downloader.start(b, models: models) },
                                    onCancel: { downloader.cancel(b) },
                                    onDismiss: { downloader.dismissError(b) })
                    .modifier(CardListRow())
            }
        } header: {
            Text("Upscalers")
        } footer: {
            Text("ESRGAN / Real-ESRGAN models. Download once, then they work offline. Or use Import File for your own .pth / .safetensors. Long-press an image and choose Upscale.")
        }
        .alert("Rename upscaler", isPresented: renameBinding) {
            TextField("Name", text: $renameText)
            Button("Save") {
                if let u = renaming { models.renameUpscaler(u.id, to: renameText) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private var renameBinding: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { (on: Bool) in if !on { renaming = nil } })
    }

    private func row(_ up: ImportedUpscaler) -> some View {
        UpscalerCard(upscaler: up, selected: models.activeUpscaler?.id == up.id)
            .modifier(CardListRow())
            .onTapGesture {
                withAnimation(appSpring) { models.selectUpscaler(up) }
            }
            .contextMenu {
                Button {
                    renameText = up.displayName
                    renaming = up
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    withAnimation { models.deleteUpscaler(up) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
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
        guard let upscaler = models.activeUpscaler else {
            app.showToast(noUpscalerNote)
            return
        }
        Haptics.light()
        generator.upscale(item, factor: factor, upscaler: upscaler, gallery: gallery)
    }
}

/// "Upscale ›  2x / 4x" submenu for long-press menus.
struct UpscaleMenu: View {
    let item: GalleryItem
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController
    @EnvironmentObject private var gallery: GalleryStore

    var body: some View {
        if models.activeUpscaler == nil {
            Button {
                app.showToast(UpscaleActions.noUpscalerNote)
            } label: {
                Label("Upscale", systemImage: "arrow.up.left.and.arrow.down.right.magnifyingglass")
            }
        } else {
            Menu {
                Button("2x") { run(2) }
                Button("4x") { run(4) }
            } label: {
                Label("Upscale", systemImage: "arrow.up.left.and.arrow.down.right.magnifyingglass")
            }
        }
    }

    private func run(_ factor: Int) {
        UpscaleActions.start(item, factor: factor, models: models, generator: generator, gallery: gallery, app: app)
    }
}

// MARK: - Progress

/// Floating pill while an upscale runs: "Upscaling 4x · tile 3 of 12" + Stop.
struct UpscaleStatusPill: View {
    @EnvironmentObject private var generator: GenerationController

    var body: some View {
        if let status = generator.upscaleStatus {
            UpscaleStatusContent(status: status) { generator.stopUpscale() }
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

struct UpscaleStatusContent: View {
    let status: UpscaleStatus
    let onStop: () -> Void

    private var detail: String {
        if status.total == 0 { return "Preparing…" }
        return "tile \(min(status.done + 1, status.total)) of \(status.total)"
    }

    private var fraction: Double {
        status.total > 0 ? Double(status.done) / Double(status.total) : 0
    }

    var body: some View {
        HStack(spacing: 10) {
            ProgressView(value: fraction)
                .progressViewStyle(.circular)
                .tint(UpscalerCard.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Upscaling \(status.factor)x · \(detail)")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(status.modelName)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.black)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop upscaling")
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: 360)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
        .padding(.horizontal, 16)
    }
}

// MARK: - Built-in downloads

/// A built-in upscaler that isn't installed yet: Download button, progress bar,
/// or the error with Retry (Import File stays available as a backup).
struct BuiltInUpscalerCard: View {
    let item: BuiltInUpscaler
    let state: UpscalerDownloader.State?
    let onDownload: () -> Void
    let onCancel: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                Spacer(minLength: 6)
                trailingButton
            }
            ModelBadgeRow(badges: BuiltInUpscalerCard.badges(for: item))
            BuiltInUpscalerStatus(state: state, onDismiss: onDismiss)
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

    @ViewBuilder
    private var trailingButton: some View {
        switch state {
        case .downloading?:
            SmallPillButton(title: "Cancel", systemImage: "xmark", filled: false, action: onCancel)
        case .preparing?:
            ProgressView().tint(UpscalerCard.tint)
        case .failed?:
            SmallPillButton(title: "Retry", systemImage: "arrow.clockwise", filled: true, action: onDownload)
        case nil:
            SmallPillButton(title: "Download", systemImage: "arrow.down.circle", filled: true, action: onDownload)
        }
    }
}

/// Progress bar / "Preparing…" / error line under a built-in upscaler.
struct BuiltInUpscalerStatus: View {
    let state: UpscalerDownloader.State?
    let onDismiss: () -> Void

    var body: some View {
        switch state {
        case .downloading(let fraction)?:
            HStack(spacing: 8) {
                ProgressView(value: fraction)
                    .tint(UpscalerCard.tint)
                Text(fraction > 0 ? "\(Int((fraction * 100).rounded()))%" : "Starting…")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
        case .preparing?:
            Text("Preparing the upscaler (one time)…")
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
        case .failed(let message)?:
            VStack(alignment: .leading, spacing: 3) {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Backup: download the .pth in Safari, then use Import File.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Dismiss", action: onDismiss)
                    .font(.system(size: 11, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textSecondary)
            }
        case nil:
            Text("Not installed · downloads from the official Real-ESRGAN GitHub page")
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .lineLimit(2)
        }
    }
}

/// Compact pill button used on cards (Download / Cancel / Retry).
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
