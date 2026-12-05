import SwiftUI

/// The EDITING section of the Models list (above UPSCALERS): Inpaint Pro, a patch added on
/// top of the selected SDXL model for Repaint and Extend. Experimental.
struct EditingSection: View {
    @ObservedObject private var editing: EditingModels = EditingModels.shared
    @ObservedObject private var downloads: DownloadManager = DownloadManager.shared

    var body: some View {
        Section {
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
        } header: {
            Text("Editing")
        } footer: {
            Text("Inpaint Pro (Fooocus) is added on top of your selected SDXL model for Repaint (Paint area) and Extend, so results keep that model's style. Experimental: Info shows how it went.")
        }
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
        [BadgeItem(text: "Repaint & Extend", color: InpaintProCard.tint),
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

    var body: some View {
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
