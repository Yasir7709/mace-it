import SwiftUI

/// "Find best settings": looks the selected model up on Civitai (the creator's text and own
/// pictures, built-in values when offline), shows every value with its source, then Apply /
/// Undo / Search again. Nothing is locked.
struct BestSettingsSheet: View {
    let onClose: () -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var pc: PCLink = PCLink.shared
    @State private var result: BestSettings?
    @State private var choices: [BestChoice] = []
    @State private var familyNote: String?
    @State private var loading = true
    @State private var message: String?
    @State private var before: GenerationSettings?

    /// The selected model's file name (server file, else the phone model's name).
    private var file: String {
        if pc.isActive { return ((pc.effectiveModel ?? "") as NSString).lastPathComponent }
        guard let m = models.selectedModel else { return "" }
        return m.name.hasSuffix(".safetensors") ? m.name : m.name + ".safetensors"
    }

    var body: some View {
        ThemedSheet(title: "Find best settings", onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(file.isEmpty ? "Pick a model first." : file)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(2)
                    BestSettingsBody(loading: loading, result: result, choices: choices, message: message, familyNote: familyNote,
                                     onChoose: choose)
                    AdviceApplyRow(canApply: result != nil, canUndo: before != nil, onApply: apply, onUndo: undo)
                    if result != nil {
                        ThemedPillButton(title: "Pick a different model page", systemImage: "list.bullet", style: .glass, height: 38) {
                            Task { @MainActor in await showMatches() }
                        }
                    }
                    ThemedPillButton(title: "Search again", systemImage: "arrow.clockwise", style: .glass, height: 38) {
                        Task { @MainActor in await showMatches() }
                    }
                    BestSettingsAutoToggle()
                    Text("Values come from the creator's text first, then the creator's own sample pictures, then the model family's defaults. Cached for 7 days.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
        }
        .task { await load(force: false) }
    }

    private func load(force: Bool, version: Int? = nil) async {
        guard !file.isEmpty else { loading = false; return }
        loading = true
        message = nil
        familyNote = nil
        let outcome = await BestSettingsFinder.find(file: file, lora: false, versionID: version, force: force)
        loading = false
        switch outcome {
        case .found(let b): result = b
        case .verified(let b, let others):
            result = b
            if !others.isEmpty { choices = others }
        case .familyDefaults(let d, let others, let why):
            result = d
            choices = others
            familyNote = why
        case .choices(let c):
            choices = c.map { (x: (id: Int, name: String)) -> BestChoice in BestChoice(id: x.id, name: x.name, baseModel: "", verified: false, compatible: true) }
        case .none: message = "No best settings found for this model. Your values stay."
        }
    }

    /// Clears the chosen match and lists the matches again (up to 5) to pick another.
    private func showMatches() async {
        guard !file.isEmpty else { return }
        Haptics.light()
        loading = true
        result = nil
        message = nil
        familyNote = nil
        choices = await BestSettingsFinder.choices(file: file, verifiedID: nil)
        loading = false
        if choices.isEmpty { message = "No model pages found on Civitai for this file." }
    }

    private func choose(_ id: Int) {
        Haptics.light()
        Task { @MainActor in await load(force: true, version: id) }
    }

    private func apply() {
        guard let b = result else { return }
        Haptics.light()
        before = settingsStore.settings
        settingsStore.silently { (s: inout GenerationSettings) in b.apply(to: &s) }
    }

    private func undo() {
        guard let b = before else { return }
        Haptics.light()
        settingsStore.silently { (s: inout GenerationSettings) in s = b }
        before = nil
    }
}

/// Loading / the values with their source and ✓ Verified badge / the other results / nothing found.
struct BestSettingsBody: View {
    let loading: Bool
    let result: BestSettings?
    let choices: [BestChoice]
    let message: String?
    let familyNote: String?
    let onChoose: (Int) -> Void

    var body: some View {
        if loading {
            HStack(spacing: 8) {
                ProgressView().tint(Theme.accent)
                Text("Checking the exact file and reading the creator's page…").font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
        } else {
            if let note = familyNote {
                Text(note).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            }
            if let b = result {
                HStack(spacing: 8) {
                    if !b.modelName.isEmpty {
                        Text(b.modelName + (b.baseModel.isEmpty ? "" : " · " + b.baseModel))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    BestVerifiedBadge(verified: b.verified == true)
                }
                BestSettingsRows(rows: b.rows)
            } else if choices.isEmpty {
                Text(message ?? "No best settings found for this model.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
            }
            if !choices.isEmpty {
                Text("Results on Civitai").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                ForEach(choices) { (c: BestChoice) in
                    BestChoiceRow(choice: c, onChoose: onChoose)
                }
            }
        }
    }
}

/// "✓ Verified" (exact SHA256 match) or "Not verified".
struct BestVerifiedBadge: View {
    let verified: Bool

    var body: some View {
        Text(verified ? "✓ Verified" : "Not verified")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(verified ? Color.black : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Capsule().fill(verified ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.08))))
    }
}

/// One Civitai result: name, model type and badge; a different model type is disabled.
struct BestChoiceRow: View {
    let choice: BestChoice
    let onChoose: (Int) -> Void

    var body: some View {
        Button(action: { if choice.compatible { onChoose(choice.id) } }) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                    if !choice.compatible {
                        Text("Different model type" + (choice.baseModel.isEmpty ? "" : " (" + choice.baseModel + ")"))
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.danger)
                    } else if !choice.baseModel.isEmpty {
                        Text(choice.baseModel).font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                    }
                }
                Spacer(minLength: 6)
                BestVerifiedBadge(verified: choice.verified)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .opacity(choice.compatible ? 1 : 0.5)
        }
        .buttonStyle(PressableStyle())
        .disabled(!choice.compatible)
    }
}

struct BestSettingsRows: View {
    let rows: [(String, String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows.indices, id: \.self) { (i: Int) in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .top, spacing: 10) {
                        Text(rows[i].0)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 96, alignment: .leading)
                        Text(rows[i].1)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    if !rows[i].2.isEmpty {
                        Text(rows[i].2).font(.system(size: 11)).foregroundStyle(Theme.textTertiary).padding(.leading, 106)
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}

/// "Use best settings when I switch models" (default on).
struct BestSettingsAutoToggle: View {
    @State private var on: Bool = BestSettingsStore.autoApply

    var body: some View {
        ThemedToggleRow(title: "Use best settings when I switch models",
                        subtitle: "Only a ✓ Verified result (exact file hash) is applied by itself; otherwise the family defaults",
                        isOn: $on)
            .onChange(of: on) { (_: Bool, v: Bool) in BestSettingsStore.autoApply = v }
    }
}

// MARK: Settings › Servers: online lookups

/// Civitai API key (Bearer; lookups work without it), Brave Search API key and "Use web for
/// character ideas".
struct OnlineLookupKeysCard: View {
    @State private var civitai: String = Keychain.get(BestSettingsStore.civitaiKeyName) ?? ""
    @State private var brave: String = Keychain.get(WebIdeas.braveKeyName) ?? ""
    @State private var useWeb: Bool = WebIdeas.enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Online lookups").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            ThemedTextField(placeholder: "Civitai API key (optional)", text: $civitai)
                .onChange(of: civitai) { (_: String, v: String) in
                    Keychain.set(BestSettingsStore.civitaiKeyName, v.trimmingCharacters(in: .whitespaces).isEmpty ? nil : v.trimmingCharacters(in: .whitespaces))
                }
            ThemedTextField(placeholder: "Brave Search API key (optional)", text: $brave)
                .onChange(of: brave) { (_: String, v: String) in
                    Keychain.set(WebIdeas.braveKeyName, v.trimmingCharacters(in: .whitespaces).isEmpty ? nil : v.trimmingCharacters(in: .whitespaces))
                }
            ThemedToggleRow(title: "Use web for character ideas", subtitle: "With a Brave key: 1–2 searches give the character writer fresh ideas",
                            isOn: $useWeb)
                .onChange(of: useWeb) { (_: Bool, v: Bool) in WebIdeas.enabled = v }
        }
    }
}
