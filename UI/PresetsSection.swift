import SwiftUI

/// Saved settings presets: save the current settings, then apply, rename, update,
/// duplicate, link to models or delete them.
struct PresetsSection: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var store = PresetStore.shared

    @State private var naming = false
    @State private var nameText = ""
    @State private var renameID: UUID?
    @State private var deleteID: UUID?
    @State private var linkPreset: SettingsPreset?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
        CompactRow(title: "Auto-apply linked presets", topic: .presets) {
            Toggle("Auto-apply linked presets", isOn: $settingsStore.settings.autoApplyLinkedPresets).labelsHidden()
        }
        Button {
            nameText = settingsStore.settings.presetName ?? ""
            renameID = nil
            naming = true
        } label: {
            Label("Save current settings", systemImage: "square.and.arrow.down.on.square")
                .font(Theme.bodyMedium)
                .foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Capsule().fill(Theme.fillStrong))
        }
        .buttonStyle(PressableStyle())
        .padding(.vertical, 4)

        if store.presets.isEmpty {
            Text("No presets yet. Set things up the way you like, then save them here.")
                .font(Theme.caption).foregroundStyle(Theme.textTertiary)
                .padding(.bottom, 4)
        }
        ForEach(store.presets) { preset in
            row(preset)
        }
        }
            .alert(renameID == nil ? "Save preset" : "Rename preset", isPresented: $naming) {
                TextField("Name, e.g. Anime portrait", text: $nameText)
                Button("Save") {
                    if let id = renameID {
                        store.rename(id, to: nameText)
                    } else {
                        let p = store.add(name: nameText, settings: settingsStore.settings, loras: models.loras)
                        settingsStore.silently { $0.presetName = p.name; $0.qualityLevel = nil }
                        app.showToast("Saved preset “\(p.name)”")
                    }
                    Haptics.success()
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this preset?", isPresented: Binding(
                get: { deleteID != nil }, set: { if !$0 { deleteID = nil } }
            ), titleVisibility: .visible) {
                Button("Delete preset", role: .destructive) {
                    if let id = deleteID { store.delete(id) }
                    deleteID = nil
                }
                Button("Cancel", role: .cancel) { deleteID = nil }
            }
            .sheet(item: $linkPreset) { preset in
                PresetLinkSheet(preset: preset)
                    .environmentObject(models)
                    .appSheetStyle(detents: [.medium, .large])
            }
    }

    private func row(_ preset: SettingsPreset) -> some View {
        let active = settingsStore.settings.presetName == preset.name
        let linked = preset.linkedModelIDs.compactMap { id in models.models.first { $0.id == id }?.displayName }
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(preset.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if active {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accentGradient)
                    }
                }
                Text(summary(preset, linked: linked))
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer()
            AppTextButton(title: "Apply") {
                settingsStore.applyPreset(preset, models: models)
                Haptics.light()
                app.showToast("Applied preset: \(preset.name)")
            }
            Menu {
                Button { nameText = preset.name; renameID = preset.id; naming = true } label: { Label("Rename", systemImage: "pencil") }
                Button {
                    store.update(preset.id, settings: settingsStore.settings, loras: models.loras)
                    app.showToast("Updated “\(preset.name)”")
                } label: { Label("Update with current settings", systemImage: "arrow.triangle.2.circlepath") }
                Button { store.duplicate(preset.id) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                Button { linkPreset = preset } label: { Label("Link to models…", systemImage: "link") }
                if !preset.linkedModelIDs.isEmpty {
                    Button { store.setLinks(preset.id, models: []) } label: { Label("Unlink all models", systemImage: "link.badge.plus") }
                }
                Divider()
                Button(role: .destructive) { deleteID = preset.id } label: { Label("Delete", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Theme.fillStrong))
            }
        }
        .padding(.vertical, 6)
    }

    private func summary(_ p: SettingsPreset, linked: [String]) -> String {
        var parts = ["\(p.settings.steps) steps", p.settings.sampler.displayName, "\(p.settings.width)×\(p.settings.height)"]
        if !p.loras.isEmpty { parts.append("\(p.loras.count) LoRA" + (p.loras.count == 1 ? "" : "s")) }
        if !linked.isEmpty { parts.append("linked: " + linked.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

/// Pick the models a preset is applied to automatically.
struct PresetLinkSheet: View {
    let preset: SettingsPreset
    @EnvironmentObject private var models: ModelStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Link “\(preset.name)”") { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("When you switch to a linked model, this preset is applied (if “Auto-apply linked presets” is on). A model can be linked to one preset.")
                        .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    CompactGroup {
                        if models.models.isEmpty {
                            Text("No models imported yet.").font(Theme.caption).foregroundStyle(Theme.textTertiary)
                        }
                        ForEach(models.models) { model in
                            Button {
                                if selected.contains(model.id) { selected.remove(model.id) } else { selected.insert(model.id) }
                            } label: {
                                HStack {
                                    Text(model.displayName).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1)
                                    Spacer()
                                    Image(systemName: selected.contains(model.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(model.id) ? Theme.accent : Theme.textTertiary)
                                }
                                .frame(minHeight: 40)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Button {
                        PresetStore.shared.setLinks(preset.id, models: Array(selected))
                        Haptics.success()
                        dismiss()
                    } label: {
                        Text("Save links")
                            .font(Theme.bodyMedium)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Capsule().fill(Theme.accentGradient).opacity(0.9))
                    }
                    .buttonStyle(PressableStyle())
                }
                .padding(16)
            }
        }
        .onAppear { selected = Set(preset.linkedModelIDs) }
    }
}
