import SwiftUI

// MARK: - Collapsible groups (Models page)

/// One group row: name, how many items, the selected one, and a chevron. Tap to open.
struct ModelsGroupHeader: View {
    let title: String
    let icon: String
    let count: Int
    let selected: String?
    let open: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: { Haptics.light(); withAnimation(appSpring) { onTap() } }) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accentGradient)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                        Text("\(count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textTertiary)
                    }
                    if let s = selected, !s.isEmpty {
                        Text(s).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 56)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.ultraThinMaterial))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

/// A compact item row: name, small tags, a checkmark, and an info button.
struct CompactItemRow: View {
    let title: String
    let tags: [String]
    let selected: Bool
    var infoIcon: String = "info.circle"
    let onInfo: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                CompactTags(tags: tags)
            }
            Spacer(minLength: 6)
            if let info = onInfo {
                Button(action: { Haptics.light(); info() }) {
                    Image(systemName: infoIcon)
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18))
                .foregroundStyle(selected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.textTertiary))
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 50)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

struct CompactTags: View {
    let tags: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tags.filter { !$0.isEmpty }, id: \.self) { (t: String) in
                Text(t)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Capsule().fill(Color.white.opacity(0.07)))
            }
        }
    }
}

enum CompactFormat {
    static func size(_ bytes: Int64) -> String {
        bytes <= 0 ? "" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Picture models and LoRAs (phone)

/// Picture model rows (tap = select, ⓘ = details and Recommended).
struct PictureModelRows: View {
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var settingsStore: SettingsStore
    let onInfo: (ImportedModel) -> Void

    var body: some View {
        CompactItemRow(title: "Preview (no model)", tags: ["Test"], selected: models.selectedModelID == nil, onInfo: nil)
            .modifier(CardListRow())
            .onTapGesture {
                withAnimation(appSpring) { models.selectPreview() }
                settingsStore.ensureSamplerSupported(by: .preview)
            }
        ForEach(models.models) { (m: ImportedModel) in
            CompactItemRow(title: m.displayName, tags: [m.engine.displayName, m.architecture, CompactFormat.size(m.sizeBytes)],
                           selected: models.selectedModelID == m.id, onInfo: { onInfo(m) })
                .modifier(CardListRow())
                .onTapGesture {
                    withAnimation(appSpring) { models.select(m) }
                    settingsStore.ensureSamplerSupported(by: m.engine)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        withAnimation { models.deleteModel(m) }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
        }
        if models.models.isEmpty {
            GroupNote(text: "No models yet. Tap + Add model to import an SD 1.5 or SDXL .safetensors or a Core ML model.")
        }
    }
}

/// LoRA rows (tap = on / off, ! = what it does, how to use it, strength).
struct LoRACompactRows: View {
    @EnvironmentObject private var models: ModelStore
    let onInfo: (ImportedLoRA) -> Void

    var body: some View {
        ForEach(models.sortedLoRAs) { (l: ImportedLoRA) in
            let usable: Bool = models.compatibility(l).isUsable
            CompactItemRow(title: l.displayName,
                           tags: [l.familyValue.displayName, usable ? (l.enabled ? "on · " + String(format: "%.2f", l.weight) : "off") : "not for this model",
                                  CompactFormat.size(l.sizeBytes)],
                           selected: l.enabled && usable, infoIcon: "exclamationmark.circle", onInfo: { onInfo(l) })
                .modifier(CardListRow())
                .opacity(usable ? 1 : 0.5)
                .onTapGesture {
                    guard usable else { return }
                    Haptics.light()
                    models.setLoRAEnabled(l.id, !l.enabled)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        withAnimation { models.deleteLoRA(l) }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
        }
        if models.loras.isEmpty {
            GroupNote(text: "No LoRAs yet. Tap + Add model to import an SD 1.5 or SDXL LoRA (.safetensors). LoRAs work with MLX models only.")
        }
    }
}

struct GroupNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .modifier(CardListRow())
    }
}

// MARK: - Info sheets

/// Details of a picture model (the full card) with its Recommended settings.
struct ModelInfoSheet: View {
    let model: ImportedModel
    let onClose: () -> Void
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var app: AppState
    @State private var showRecommended = false

    var body: some View {
        ThemedSheet(title: model.displayName, onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ModelCard(model: model, selected: models.selectedModelID == model.id,
                              onRecommended: { showRecommended = true })
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .sheet(isPresented: $showRecommended) {
            RecommendedSheet(model: model)
                .environmentObject(models)
                .environmentObject(settingsStore)
                .environmentObject(app)
                .appSheetStyle(detents: [.medium, .large])
        }
    }
}

/// "+ Add model": add from a link, or import a file.
struct AddModelSheet: View {
    let chat: Bool
    let onImportFile: () -> Void
    let onClose: () -> Void
    @ObservedObject private var downloads: DownloadManager = DownloadManager.shared

    private var ids: [String] { LinkImportStore.shared.jobIDs(in: downloads.progress) }

    var body: some View {
        ThemedSheet(title: "Add model", onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    AddFromLinkCard()
                    ForEach(ids, id: \.self) { (id: String) in LinkDownloadCard(id: id) }
                    if chat {
                        FilesImportCard()
                    } else {
                        ThemedPillButton(title: "Import a file", systemImage: "square.and.arrow.down", style: .glass, height: 44,
                                         action: onImportFile)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
    }
}

/// Small "+ Add model" pill.
struct AddModelPill: View {
    let action: () -> Void

    var body: some View {
        Button(action: { Haptics.light(); action() }) {
            Label("Add model", systemImage: "plus")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(Color.white))
        }
        .buttonStyle(PressableStyle())
    }
}
