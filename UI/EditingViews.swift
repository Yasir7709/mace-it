import SwiftUI

/// The EDITING section of the Models list (above UPSCALERS): Inpaint Pro, a patch added on
/// top of the selected SDXL model for Repaint and Extend. Experimental.
struct EditingSection: View {
    @ObservedObject private var editing: EditingModels = EditingModels.shared
    @ObservedObject private var downloads: DownloadManager = DownloadManager.shared
    /// Rows only (inside a Models group).
    var asRows: Bool = false

    var body: some View {
        if asRows {
            rows
        } else {
            Section { rows } header: { Text("Editing") } footer: {
                Text("Inpaint Pro (Fooocus) is added on top of your selected SDXL model for Repaint (Paint area) and Extend on this iPhone, so results keep that model's style. Experimental: Info shows how it went.")
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        InpaintProCard(installed: editing.installed, progress: downloads.progress[EditingModels.jobID],
                       onDownload: { editing.download() }, onPause: { editing.pause() },
                       onResume: { editing.resume() }, onCancel: { editing.cancel() })
            .modifier(CardListRow())
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if editing.installed {
                    Button(role: .destructive) {
                        withAnimation { editing.delete() }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        if editing.installed {
            InpaintPrepRow()
                .modifier(CardListRow())
        }
        ServerEditingRows()
    }
}

struct InpaintProCard: View {
    let installed: Bool
    let progress: DownloadProgress?
    let onDownload: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onCancel: () -> Void

    static let tint: Color = Color(red: 0.95, green: 0.6, blue: 0.85)

    private var badges: [BadgeItem] {
        [BadgeItem(text: "iPhone", color: nil),
         BadgeItem(text: "Repaint & Extend", color: InpaintProCard.tint),
         BadgeItem(text: "Experimental", color: nil),
         BadgeItem(text: "SDXL", color: nil),
         BadgeItem(text: EditingModels.sizeText, color: nil)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                Text(EditingModels.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                Spacer(minLength: 6)
                if installed {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.accentGradient)
                        .accessibilityLabel("Installed")
                } else {
                    DownloadButtons(progress: progress, onDownload: onDownload, onPause: onPause,
                                    onResume: onResume, onCancel: onCancel)
                }
            }
            ModelBadgeRow(badges: badges)
            if let p = progress, !installed {
                DownloadProgressLine(progress: p)
            } else {
                Text(installed ? "Installed · used automatically for Repaint and Extend (swipe to delete)"
                               : "Not installed · from Hugging Face lllyasviel/fooocus_inpaint")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(2)
            }
        }
        .modifier(CardChrome(selected: installed))
    }
}

/// "Inpaint Pro | Standard" engine chip for Repaint / Extend. Not installed: the chip shows
/// Inpaint Pro with a download icon; tapping it downloads right there (progress on the chip)
/// and selects it when done.
struct EditEngineChip: View {
    @ObservedObject private var editing: EditingModels = EditingModels.shared
    @ObservedObject private var downloads: DownloadManager = DownloadManager.shared

    private var progress: DownloadProgress? { downloads.progress[EditingModels.jobID] }

    private var items: [ThemedMenuItem] {
        var pro = ThemedMenuItem(title: "Inpaint Pro", subtitle: proSubtitle, systemImage: editing.installed ? "wand.and.stars" : "arrow.down.circle",
                                 selected: editing.effective == .inpaintPro, action: { pickPro() })
        pro.disabled = progress != nil && !editing.installed && progress?.error == nil && progress?.paused == false
        return [pro,
                ThemedMenuItem(title: "Standard", subtitle: "Soft-mask blending with the selected model", systemImage: "paintbrush",
                               selected: editing.effective == .standard, action: { editing.select(.standard) })]
    }

    private var proSubtitle: String {
        if editing.installed { return "Fooocus patch on your SDXL model · experimental" }
        if let p = progress { return p.paused ? "Paused · tap to resume" : "Downloading \(Int(p.fraction * 100))%" }
        return "Download \(EditingModels.sizeText), then it's used automatically"
    }

    private var label: String {
        if !editing.installed, let p = progress, p.error == nil {
            return "Inpaint Pro \(Int(p.fraction * 100))%"
        }
        return editing.effective.title
    }

    /// Hidden until Inpaint Pro is installed (Standard is used; it can be downloaded in
    /// Models › Editing).
    var body: some View {
        if editing.installed {
            chip
        }
    }

    private var chip: some View {
        ThemedMenu(items: items, title: "Repaint & Extend engine", width: 290) {
            HStack(spacing: 5) {
                Image(systemName: editing.effective == .inpaintPro ? "wand.and.stars" : "paintbrush")
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                if !editing.installed && progress == nil {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accentGradient)
                }
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(Capsule().stroke(editing.effective == .inpaintPro ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.stroke),
                                      lineWidth: 1))
            .fixedSize()
        }
        .accessibilityLabel("Edit engine: \(label)")
    }

    private func pickPro() {
        if editing.installed {
            editing.select(.inpaintPro)
        } else if let p = progress, p.paused || p.error != nil {
            editing.resume()
        } else if progress == nil {
            Haptics.light()
            editing.download(selectAfter: true)
        }
    }
}

/// Inpaint Pro for the selected SDXL model: "Prepare" (one time, ~2 min), the progress
/// with Cancel while it builds, or "Prepared · 2.6 GB" when it's ready.
struct InpaintPrepRow: View {
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController
    @State private var refresh = 0

    private var model: ImportedModel? {
        guard let m = models.selectedModel, m.isSDXL, m.engine == .mlx else { return nil }
        return m
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let m = model {
                if let p = generator.inpaintPrep {
                    InpaintPrepProgress(name: generator.inpaintPrepModel ?? m.displayName, fraction: p,
                                        onCancel: { generator.stop() })
                } else if InpaintProBuilder.isPrepared(m.url) {
                    InpaintPrepReady(name: m.displayName, size: InpaintProBuilder.preparedSize(m.url)) {
                        InpaintProBuilder.deletePrepared(m.url)
                        refresh += 1
                    }
                } else {
                    InpaintPrepButton(name: m.displayName) {
                        Haptics.light()
                        generator.prepareInpaintPro(m) { refresh += 1 }
                    }
                }
            } else {
                Text("Select an SDXL MLX model in Imagine to prepare Inpaint Pro for it.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .id(refresh)
        .modifier(CardChrome(selected: false))
    }
}

struct InpaintPrepButton: View {
    let name: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Not prepared for \(name) yet")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("One time, ~2 min: a patched copy of the model is saved, then Repaint / Extend load it instead of the normal model.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ThemedPillButton(title: "Prepare", systemImage: "hammer", style: .gradient, height: 36, action: action)
        }
    }
}

struct InpaintPrepProgress: View {
    let name: String
    let fraction: Double
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Preparing Inpaint Pro for \(name)… \(Int(fraction * 100))%")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 6)
                Button("Cancel", action: onCancel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .buttonStyle(.plain)
            }
            ProgressView(value: fraction).tint(Theme.accent)
            Text("Cancel pauses it; the next Prepare continues where it stopped.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
        }
    }
}

struct InpaintPrepReady: View {
    let name: String
    let size: Int64
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accentGradient)
            VStack(alignment: .leading, spacing: 2) {
                Text("Prepared for \(name)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(AppPaths.formatBytes(size))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 6)
            Button(action: onDelete) {
                Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete the prepared copy")
        }
    }
}

/// Models › Editing: what the active picture server has ("Inpaint patch: installed on
/// Cloud GPU", "Qwen 2.1 edit: installed on Cloud GPU").
struct ServerEditingRows: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        if pc.isActive {
            ServerEditingRow(icon: pc.icon, title: "Inpaint",
                             text: "standard ComfyUI inpaint on \(pc.serverName)")
                .modifier(CardListRow())
            ServerEditingRow(icon: pc.icon, title: "Qwen 2.1 edit",
                             text: pc.lists.qwenReady ? "installed on \(pc.serverName)" : "not installed on \(pc.serverName)")
                .modifier(CardListRow())
        }
    }
}

struct ServerEditingRow: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 6)
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
        }
        .modifier(CardChrome(selected: false))
    }
}
