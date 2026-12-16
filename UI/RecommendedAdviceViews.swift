import SwiftUI

// MARK: - Settings › Generation: "Recommended model settings" / "Recommended LoRA settings"

/// Two buttons below Seed. Each opens a sheet that shows the values first (Apply / Undo).
struct RecommendedAdviceButtons: View {
    @State private var showModel = false
    @State private var showLoRAs = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ThemedPillButton(title: "Find best settings", systemImage: "wand.and.stars", style: .glass, height: 40) {
                showModel = true
            }
            ThemedPillButton(title: "Find best LoRA settings", systemImage: "square.stack.3d.up", style: .glass, height: 40) {
                showLoRAs = true
            }
        }
        .padding(.vertical, 8)
        .sheet(isPresented: $showModel) {
            BestSettingsSheet(onClose: { showModel = false })
                .themedSheetStyle(detents: [.medium, .large])
        }
        .sheet(isPresented: $showLoRAs) {
            LoRAAdviceSheet(onClose: { showLoRAs = false })
                .themedSheetStyle(detents: [.medium, .large])
        }
    }
}

/// "Label   value" rows of the advice.
struct AdviceRows: View {
    let rows: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows.indices, id: \.self) { (i: Int) in
                HStack(alignment: .top, spacing: 10) {
                    Text(rows[i].0)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 92, alignment: .leading)
                    Text(rows[i].1)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}

/// Apply / Undo pills.
struct AdviceApplyRow: View {
    let canApply: Bool
    let canUndo: Bool
    let onApply: () -> Void
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ThemedPillButton(title: "Apply", systemImage: "checkmark", style: .gradient, height: 42, action: onApply)
                .disabled(!canApply)
                .opacity(canApply ? 1 : 0.45)
            ThemedPillButton(title: "Undo", systemImage: "arrow.uturn.backward", style: .glass, height: 42, action: onUndo)
                .disabled(!canUndo)
                .opacity(canUndo ? 1 : 0.45)
        }
    }
}

// MARK: Model

struct ModelAdviceSheet: View {
    let onClose: () -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var pc: PCLink = PCLink.shared
    @State private var advice: ModelAdvice?
    @State private var loading = true
    @State private var message: String?
    @State private var choices: [String] = []
    @State private var before: GenerationSettings?

    /// The selected model's name (server file or phone model).
    private var modelName: String {
        if pc.isActive { return pc.effectiveModel ?? "" }
        return models.selectedModel?.name ?? ""
    }

    private var displayName: String {
        pc.isActive ? PCLink.displayName(modelName) : (models.selectedModel?.displayName ?? "Preview")
    }

    var body: some View {
        ThemedSheet(title: "Recommended model settings", onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(displayName + (pc.isActive ? " · " + pc.serverName : " · iPhone"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    ModelAdviceBody(loading: loading, advice: advice, message: message, choices: choices, onChoose: choose)
                    AdviceApplyRow(canApply: advice != nil && !(advice?.isEmpty ?? true), canUndo: before != nil,
                                   onApply: apply, onUndo: undo)
                    Text("Nothing is locked: change any value afterwards.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        let name: String = modelName
        guard !name.isEmpty else { message = "Pick a model first."; return }
        // a) The built-in table.
        if let a = ModelAdviceTable.find(name) { advice = a; return }
        // b) Civitai: phone models by their file fingerprint, server models by name (picked once).
        if !pc.isActive, let m = models.selectedModel {
            if let found = try? await Civitai.find(sha256: m.sha256, name: m.name, engine: m.engine) {
                let a = ModelAdviceTable.from(found)
                if !a.isEmpty { advice = a; return }
            }
            message = "No recommendations found for this model"
            return
        }
        let key = "advice.civitai." + name
        if let picked = UserDefaults.standard.string(forKey: key) {
            await lookUp(picked)
            return
        }
        let names: [String] = await Civitai.checkpointNames(PCLink.displayName(name))
        if names.count == 1 {
            UserDefaults.standard.set(names[0], forKey: key)
            await lookUp(names[0])
        } else if names.isEmpty {
            message = "No recommendations found for this model"
        } else {
            choices = names
        }
    }

    private func lookUp(_ civitaiName: String) async {
        if let found = try? await Civitai.find(sha256: nil, name: civitaiName, engine: .mlx) {
            let a = ModelAdviceTable.from(found)
            if !a.isEmpty { advice = a; return }
        }
        message = "No recommendations found for this model"
    }

    private func choose(_ name: String) {
        Haptics.light()
        UserDefaults.standard.set(name, forKey: "advice.civitai." + modelName)
        choices = []
        loading = true
        Task { @MainActor in
            await lookUp(name)
            loading = false
        }
    }

    private func apply() {
        guard let a = advice else { return }
        Haptics.light()
        before = settingsStore.settings
        settingsStore.silently { (s: inout GenerationSettings) in a.apply(to: &s) }
    }

    private func undo() {
        guard let b = before else { return }
        Haptics.light()
        settingsStore.silently { (s: inout GenerationSettings) in s = b }
        before = nil
    }
}

/// Loading / the values with their source / "pick the Civitai match" / nothing found.
struct ModelAdviceBody: View {
    let loading: Bool
    let advice: ModelAdvice?
    let message: String?
    let choices: [String]
    let onChoose: (String) -> Void

    var body: some View {
        if loading {
            HStack(spacing: 8) {
                ProgressView().tint(Theme.accent)
                Text("Looking up the creator's settings…").font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
        } else if let a = advice {
            Text("Source: " + a.source).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            AdviceRows(rows: a.rows)
        } else if !choices.isEmpty {
            Text("Which Civitai model is this? (remembered)").font(Theme.caption).foregroundStyle(Theme.textSecondary)
            ForEach(choices, id: \.self) { (name: String) in
                ThemedPillButton(title: name, style: .glass, height: 38) { onChoose(name) }
            }
        } else {
            Text(message ?? "No recommendations found for this model")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

// MARK: LoRAs

struct LoRAAdviceSheet: View {
    let onClose: () -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var pc: PCLink = PCLink.shared
    @State private var items: [LoRAAdvice] = []
    @State private var ticked: Set<String> = []
    @State private var loading = true
    @State private var before: GenerationSettings?
    @State private var weightsBefore: [String: Double] = [:]

    var body: some View {
        ThemedSheet(title: "Recommended LoRA settings", onClose: onClose) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if loading {
                        ProgressView().tint(Theme.accent)
                    } else if items.isEmpty {
                        Text("No LoRAs are on. Turn one on first.").font(.system(size: 14)).foregroundStyle(Theme.textSecondary)
                    } else {
                        ForEach(items) { (a: LoRAAdvice) in
                            LoRAAdviceCard(advice: a, ticked: $ticked)
                        }
                        AdviceApplyRow(canApply: true, canUndo: before != nil, onApply: apply, onUndo: undo)
                        Text("Trigger words are added only when ticked. Nothing is locked afterwards.")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        var out: [LoRAAdvice] = []
        if pc.isActive {
            for l in pc.enabledLoRAs {
                let file: String = (l.name as NSString).lastPathComponent
                let sp: SpeedLoRAInfo? = SpeedLoRAInfo.detect(file)
                var a = LoRAAdvice(id: l.name, name: PCLink.displayName(l.name), weight: sp != nil ? 1.0 : l.weight,
                                   words: [], speed: sp, source: sp != nil ? "Built-in" : "Not found")
                if sp == nil, case .found(let b) = await BestSettingsFinder.find(file: file, lora: true) {
                    a.words = b.triggerWords
                    if let w = b.loraWeight { a.weight = w }
                    a.source = (b.modelName.isEmpty ? "Civitai" : b.modelName) + " · weight: " + (b.sources["loraWeight"] ?? "yours")
                }
                out.append(a)
            }
        } else {
            for l in models.enabledLoRAs {
                let sp: SpeedLoRAInfo? = l.speed
                var a = LoRAAdvice(id: l.id.uuidString, name: l.displayName, weight: sp?.weight ?? l.weight,
                                   words: l.triggerWords ?? [], speed: sp, source: sp != nil ? "Built-in" : "Saved")
                if sp == nil, case .found(let b) = await BestSettingsFinder.find(file: l.name + ".safetensors", lora: true) {
                    if a.words.isEmpty { a.words = b.triggerWords }
                    if let w = b.loraWeight { a.weight = w }
                    a.source = (b.modelName.isEmpty ? "Civitai" : b.modelName) + " · weight: " + (b.sources["loraWeight"] ?? "yours")
                }
                out.append(a)
            }
        }
        items = out
    }

    private func apply() {
        Haptics.light()
        before = settingsStore.settings
        var old: [String: Double] = [:]
        for a in items {
            if pc.isActive {
                old[a.id] = pc.loras[a.id]
                pc.setLoRAWeight(a.id, a.weight)
            } else if let id = UUID(uuidString: a.id), let l = models.loras.first(where: { $0.id == id }) {
                old[a.id] = l.weight
                models.setLoRAWeight(id, a.weight)
            }
        }
        weightsBefore = old
        let words: [String] = items.flatMap { (a: LoRAAdvice) -> [String] in a.words.filter { ticked.contains(a.id + "|" + $0) } }
        settingsStore.silently { (s: inout GenerationSettings) in
            for a in items where a.speed != nil { a.applySpeed(to: &s) }
            for w in words where !s.positivePrompt.lowercased().contains(w.lowercased()) {
                s.positivePrompt = s.positivePrompt.isEmpty ? w : s.positivePrompt + ", " + w
            }
        }
    }

    private func undo() {
        guard let b = before else { return }
        Haptics.light()
        settingsStore.silently { (s: inout GenerationSettings) in s = b }
        for (id, w) in weightsBefore {
            if pc.isActive { pc.setLoRAWeight(id, w) } else if let u = UUID(uuidString: id) { models.setLoRAWeight(u, w) }
        }
        before = nil
    }
}

/// One LoRA: weight, speed settings, trigger words with tick boxes, source.
struct LoRAAdviceCard: View {
    let advice: LoRAAdvice
    @Binding var ticked: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(advice.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
            Text("Weight: " + String(format: "%.2f", advice.weight)).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            if let sp = advice.speedText {
                Text("Speed LoRA: " + sp).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            }
            ForEach(advice.words, id: \.self) { (w: String) in
                TriggerWordTick(word: w, on: ticked.contains(advice.id + "|" + w)) {
                    let key = advice.id + "|" + w
                    if ticked.contains(key) { ticked.remove(key) } else { ticked.insert(key) }
                }
            }
            Text("Source: " + advice.source).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}

struct TriggerWordTick: View {
    let word: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ChatSelectCheck(on: on)
                Text(word).font(.system(size: 13)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
