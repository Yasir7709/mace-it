import SwiftUI

// MARK: - "Chat picture settings" (Edit character, and per chat)

/// SDXL and Qwen groups. Every value is editable; nothing is forced by a preset or a speed
/// LoRA. Each field shows its recommended value; each group has "Reset to recommended".
struct ChatPictureSettingsSection: View {
    @Binding var config: ChatPictureConfig
    /// The character's server model (its recommended values; nil = the chat SDXL model).
    var model: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SDXLPictureSettingsGroup(c: $config.sdxl, model: model ?? PCLink.shared.chatSDXLModel)
            QwenPictureSettingsGroup(c: $config.qwen)
        }
    }
}

/// A group title with "Reset to recommended".
struct PictureGroupHeader: View {
    let title: String
    let changed: Bool
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 6)
            if changed {
                Button(action: { Haptics.light(); onReset() }) {
                    Text("Reset to recommended")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
            } else {
                Text("Recommended values")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.vertical, 8)
    }
}

/// "Steps   rec. 28   [– 28 +]"
struct PictureIntRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let recommended: Int

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: title, recommended: "\(recommended)")
            Spacer(minLength: 6)
            ThemedStepper(value: value, range: range) { (n: Int) in value = n }
        }
        .frame(minHeight: 44)
    }
}

/// "CFG   rec. 5.5   [slider] 5.5"
struct PictureDoubleRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let recommended: Double

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: title, recommended: String(format: "%g", recommended))
            Slider(value: $value, in: range, step: step).tint(Theme.accent)
            Text(String(format: step < 0.1 ? "%.2f" : "%.1f", value))
                .font(.system(size: 14, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 40, alignment: .trailing)
        }
        .frame(minHeight: 44)
    }
}

/// Title with the recommended value under it.
struct PictureRowTitle: View {
    let title: String
    let recommended: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1)
            Text("rec. " + recommended).font(.system(size: 11)).foregroundStyle(Theme.textTertiary).lineLimit(1)
        }
        .frame(minWidth: 92, alignment: .leading)
    }
}

/// A name from a list (sampler, scheduler…) in a themed menu.
struct PictureNameRow: View {
    let title: String
    @Binding var value: String
    let options: [String]
    let recommended: String

    private var items: [ThemedMenuItem] {
        options.map { (o: String) -> ThemedMenuItem in
            ThemedMenuItem(title: o, subtitle: o == recommended ? "Recommended" : nil, selected: o == value,
                           action: { value = o })
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: title, recommended: recommended)
            Spacer(minLength: 6)
            ThemedMenu(items: items, title: title, width: 260) {
                ThemedMenuLabel(text: value)
            }
        }
        .frame(minHeight: 44)
    }
}

/// On / off with the recommended state.
struct PictureToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    let recommended: Bool

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: title, recommended: recommended ? "on" : "off")
            Spacer(minLength: 6)
            Toggle("", isOn: $isOn).labelsHidden().tint(Theme.accent)
        }
        .frame(minHeight: 44)
    }
}

/// Small orange-free warnings (the values are still used).
struct PictureWarnings: View {
    let warnings: [String]

    var body: some View {
        if !warnings.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(warnings, id: \.self) { (w: String) in
                    Label(w, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 6)
        }
    }
}

// MARK: SDXL

struct SDXLPictureSettingsGroup: View {
    @Binding var c: SDXLPictureConfig
    let model: String?
    /// Recommended for this model (the one source: family values + verified best settings).
    private var rec: SDXLPictureConfig { SDXLPictureConfig.recommended(for: model) }

    var body: some View {
        CompactGroup {
            PictureGroupHeader(title: "SDXL", changed: c != rec) { c = rec }
            SDXLPresetRow(c: $c, model: model)
            PictureIntRow(title: "Steps", value: $c.steps, range: 1...80, recommended: rec.steps)
            PictureDoubleRow(title: "CFG", value: $c.cfg, range: 1...15, step: 0.5, recommended: rec.cfg)
            PictureNameRow(title: "Sampler", value: $c.sampler, options: ComfyNames.samplers, recommended: rec.sampler)
            PictureNameRow(title: "Scheduler", value: $c.scheduler, options: ComfyNames.schedulers, recommended: rec.scheduler)
            SDXLSizeRow(c: $c)
            SettingsHairline()
            SDXLSpeedLoRARow(c: $c)
            PictureDoubleRow(title: "Edit denoise", value: $c.editDenoise, range: 0.3...0.6, step: 0.05, recommended: rec.editDenoise)
            PictureDoubleRow(title: "Remix denoise", value: $c.remixDenoise, range: 0.5...0.9, step: 0.05, recommended: rec.remixDenoise)
            SDXLEditFromRow(c: $c)
            SettingsHairline()
            SDXLHiresRows(c: $c, rec: rec)
            SettingsHairline()
            PictureIntRow(title: "CLIP skip", value: $c.clipSkip, range: 1...12, recommended: rec.clipSkip)
            PictureToggleRow(title: "Face reference", isOn: $c.faceRef, recommended: rec.faceRef)
            if c.faceRef {
                PictureDoubleRow(title: "Face weight", value: $c.faceWeight, range: 0...1.5, step: 0.05, recommended: rec.faceWeight)
                FaceRefExtraRows(c: $c)
            }
            ThemedTextField(placeholder: "Extra negative prompt (optional)", text: $c.negative)
                .padding(.vertical, 6)
            PictureWarnings(warnings: c.warnings)
            SettingsNote(text: "Every value is sent exactly as set (Info shows it). Face reference = IP-Adapter Face from the avatar's face crop, when the server has it.")
        }
    }
}

/// Size: SDXL base presets and Fast sizes, plus custom width / height.
struct SDXLSizeRow: View {
    @Binding var c: SDXLPictureConfig

    private var items: [ThemedMenuItem] {
        let presets: [ServerSizeChoice] = ServerSizes.sdxlFull + ServerSizes.sdxlFast
        return presets.map { (p: ServerSizeChoice) -> ThemedMenuItem in
            ThemedMenuItem(title: p.label + (p.hires ? "" : " Fast") + " · \(p.width)×\(p.height)",
                           subtitle: p.width == 832 && p.height == 1216 ? "Recommended" : nil,
                           selected: c.width == p.width && c.height == p.height,
                           action: { c.width = p.width; c.height = p.height })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                PictureRowTitle(title: "Size", recommended: "832×1216")
                Spacer(minLength: 6)
                ThemedMenu(items: items, title: "Base size", width: 260) {
                    ThemedMenuLabel(text: "\(c.width)×\(c.height)")
                }
            }
            .frame(minHeight: 44)
            HStack(spacing: 8) {
                Text("Custom").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                ThemedStepper(value: c.width / 64, range: 4...32) { (n: Int) in c.width = n * 64 }
                Text("×").foregroundStyle(Theme.textSecondary)
                ThemedStepper(value: c.height / 64, range: 4...32) { (n: Int) in c.height = n * 64 }
            }
            Text("Final: " + c.sizeText + " (steps of 64 px)")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
        }
    }
}

struct SDXLSpeedLoRARow: View {
    @Binding var c: SDXLPictureConfig

    /// Only speed LoRAs whose file is on the server (DMD2 and Hyper-SD were removed from it).
    private var available: [ChatSpeedLoRA] {
        let loras: [String] = PCLink.shared.lists.loras
        return ChatSpeedLoRA.allCases.filter { (k: ChatSpeedLoRA) -> Bool in
            if k == .none { return true }
            let want: SpeedLoRAKind = k == .dmd2 ? .dmd2 : .hyper
            return loras.contains { (f: String) -> Bool in SpeedLoRAInfo.detect((f as NSString).lastPathComponent)?.kind == want }
        }
    }

    private var items: [ThemedMenuItem] {
        var list: [ThemedMenuItem] = available.map { (k: ChatSpeedLoRA) -> ThemedMenuItem in
            ThemedMenuItem(title: k.title, subtitle: k == .none ? "Recommended" : k.usual, selected: c.speedLoRA == k,
                           action: { c.speedLoRA = k })
        }
        if available.count == 1 {
            list.append(ThemedMenuItem(title: "No speed LoRA is on the server (DMD2 and Hyper-SD were removed).", isNote: true))
        }
        return list
    }

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Speed LoRA", recommended: "None")
            Spacer(minLength: 6)
            ThemedMenu(items: items, title: "Speed LoRA", width: 280) {
                ThemedMenuLabel(text: available.contains(c.speedLoRA) ? c.speedLoRA.title : "None")
            }
        }
        .frame(minHeight: 44)
        if c.speedLoRA != .none && available.contains(c.speedLoRA) {
            PictureDoubleRow(title: "LoRA strength", value: $c.speedLoRAStrength, range: 0...2, step: 0.05, recommended: 1.0)
        }
    }
}

struct SDXLEditFromRow: View {
    @Binding var c: SDXLPictureConfig

    private var items: [ThemedMenuItem] {
        ChatEditSource.allCases.map { (s: ChatEditSource) -> ThemedMenuItem in
            ThemedMenuItem(title: s.title, subtitle: s == .previous ? "Recommended" : nil, selected: c.editFrom == s,
                           action: { c.editFrom = s })
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Edit from", recommended: "previous")
            Spacer(minLength: 6)
            ThemedMenu(items: items, title: "Edit from", width: 280) {
                ThemedMenuLabel(text: c.editFrom == .previous ? "Previous" : "Last \"new\"")
            }
        }
        .frame(minHeight: 44)
    }
}

struct SDXLHiresRows: View {
    @Binding var c: SDXLPictureConfig
    let rec: SDXLPictureConfig

    var body: some View {
        PictureToggleRow(title: "Hires fix", isOn: $c.hires, recommended: rec.hires)
        PictureToggleRow(title: "SDXL fp16-fix VAE", isOn: $c.useFixVAE, recommended: true)
        if c.hires {
            HiresMethodRow(method: $c.hiresMethodValue)
            PictureDoubleRow(title: "Hires scale", value: $c.hiresScale, range: 1...2, step: 0.05, recommended: rec.hiresScale)
            PictureIntRow(title: "Hires steps", value: $c.hiresSteps, range: 1...60, recommended: rec.hiresSteps)
            PictureDoubleRow(title: "Hires denoise", value: $c.hiresDenoise, range: 0.05...1, step: 0.05, recommended: rec.hiresDenoise)
        }
    }
}

// MARK: Qwen

struct QwenPictureSettingsGroup: View {
    @Binding var c: QwenPictureConfig
    private let rec: QwenPictureConfig = QwenPictureConfig.recommended

    var body: some View {
        CompactGroup {
            PictureGroupHeader(title: "Qwen 2.1 edits", changed: c != rec) { c = rec }
            QwenSpeedNote()
            QwenSigmasRow(c: $c)
            PictureIntRow(title: "Steps", value: $c.steps, range: 1...50, recommended: rec.steps)
            PictureDoubleRow(title: "CFG", value: $c.cfg, range: 1...10, step: 0.5, recommended: rec.cfg)
            PictureNameRow(title: "Sampler", value: $c.sampler, options: ComfyNames.samplers, recommended: rec.sampler)
            if !c.manualSigmas {
                PictureNameRow(title: "Scheduler", value: $c.scheduler, options: ComfyNames.schedulers, recommended: rec.scheduler)
            }
            QwenResolutionRow(c: $c)
            QwenSeedRow(c: $c)
            PictureWarnings(warnings: c.warnings)
            SettingsNote(text: "Used for small edits when the chat's \"Pictures in chat\" is SDXL + Qwen edits.")
        }
    }
}

struct QwenSigmasRow: View {
    @Binding var c: QwenPictureConfig

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Sigmas", recommended: "manual turbo")
            Spacer(minLength: 6)
            ThemedMenu(items: [
                ThemedMenuItem(title: "Manual 8-step turbo sigmas", subtitle: "Recommended", selected: c.manualSigmas,
                               action: { c.manualSigmas = true }),
                ThemedMenuItem(title: "Use scheduler", subtitle: "Steps and scheduler below", selected: !c.manualSigmas,
                               action: { c.manualSigmas = false })
            ], title: "Sigmas", width: 280) {
                ThemedMenuLabel(text: c.manualSigmas ? "Manual turbo" : "Scheduler")
            }
        }
        .frame(minHeight: 44)
    }
}

/// 0 = same as the input picture, or a custom resolution (steps of 64).
struct QwenResolutionRow: View {
    @Binding var c: QwenPictureConfig

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Resolution", recommended: "0 (same as input)")
            Spacer(minLength: 6)
            Text(c.resolution == 0 ? "Same" : "\(c.resolution)")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
            ThemedStepper(value: c.resolution / 64, range: 0...32) { (n: Int) in c.resolution = n * 64 }
        }
        .frame(minHeight: 44)
    }
}

struct QwenSeedRow: View {
    @Binding var c: QwenPictureConfig

    private var seedText: Binding<String> {
        Binding(get: { String(c.fixedSeed) },
                set: { (v: String) in if let n = Int(v.filter { $0.isNumber }) { c.fixedSeed = min(n, Int(UInt32.max)) } })
    }

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Seed", recommended: "new each time")
            Spacer(minLength: 6)
            ThemedMenu(items: QwenPictureConfig.SeedMode.allCases.map { (m: QwenPictureConfig.SeedMode) -> ThemedMenuItem in
                ThemedMenuItem(title: m.title, selected: c.seedMode == m, action: { c.seedMode = m })
            }, title: "Seed", width: 260) {
                ThemedMenuLabel(text: c.seedMode.title)
            }
        }
        .frame(minHeight: 44)
        if c.seedMode == .fixed {
            ThemedTextField(placeholder: "Seed", text: seedText)
                .keyboardType(.numberPad)
                .padding(.bottom, 6)
        }
    }
}

// MARK: Per chat

/// Chat menu › "Chat picture settings": this chat's own values (override the character's).
struct ChatPictureSettingsSheet: View {
    let conversationID: UUID
    let character: ChatCharacter?
    let onClose: () -> Void
    @State private var config: ChatPictureConfig = ChatPictureConfig()
    @State private var own: Bool = false

    var body: some View {
        ThemedSheet(title: "Chat picture settings", onClose: { save(); onClose() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ChatPictureModeRows(conversationID: conversationID)
                    ThemedToggleRow(title: "This chat's own settings",
                                    subtitle: own ? "Used instead of \(character?.name ?? "the character")'s settings"
                                                  : "Off: \(character?.name ?? "the character")'s settings (Edit character) are used",
                                    isOn: $own)
                    if own {
                        ChatPictureSettingsSection(config: $config, model: PCLink.shared.characterModel(character))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
        }
        .onAppear(perform: load)
        .onDisappear(perform: save)
    }

    private func load() {
        let store = ChatPictureSettings.shared
        own = store.config(conversationID) != nil
        config = store.effectiveConfig(conversationID, character: character)
    }

    private func save() {
        ChatPictureSettings.shared.setConfig(own ? config : nil, conversationID,
                                             baseline: ChatPictureSettings.characterLevel(character).config)
    }
}

/// "Upscale model (best)" / "Latent (fast)".
struct HiresMethodRow: View {
    @Binding var method: HiresMethod

    var body: some View {
        HStack(spacing: 8) {
            PictureRowTitle(title: "Hires method", recommended: "upscale model")
            Spacer(minLength: 6)
            ThemedMenu(items: HiresMethod.allCases.map { (m: HiresMethod) -> ThemedMenuItem in
                ThemedMenuItem(title: m.title, subtitle: m == .pixel ? "4x-UltraSharp, else RealESRGAN_x4plus" : nil,
                               selected: method == m, action: { method = m })
            }, title: "Hires method", width: 280) {
                ThemedMenuLabel(text: method == .pixel ? "Upscale model" : "Latent")
            }
        }
        .frame(minHeight: 44)
    }
}

/// Imagine settings › Hires fix (Cloud GPU / My PC SDXL models): on/off, method, scale,
/// steps, denoise, VAE and the default negative for realistic models. Nothing locked.
struct ServerHiresCard: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var server: ServerImageSettings = ServerImageSettings.current

    private var hiresOn: Binding<Bool> {
        Binding(get: { settingsStore.settings.hiresFix }, set: { (v: Bool) in settingsStore.settings.hiresFix = v })
    }
    private var steps: Binding<Int> {
        Binding(get: { settingsStore.settings.hiresSteps }, set: { (v: Int) in settingsStore.settings.hiresSteps = v })
    }
    private var denoise: Binding<Double> {
        Binding(get: { settingsStore.settings.hiresStrength }, set: { (v: Double) in settingsStore.settings.hiresStrength = v })
    }

    var body: some View {
        CompactGroup {
            PictureToggleRow(title: "Hires fix", isOn: hiresOn, recommended: true)
            if settingsStore.settings.hiresFix {
                HiresMethodRow(method: $server.hiresMethod)
                PictureDoubleRow(title: "Scale", value: $server.hiresScale, range: 1...2, step: 0.05, recommended: 1.5)
                PictureIntRow(title: "Steps", value: steps, range: 1...60, recommended: 12)
                PictureDoubleRow(title: "Denoise", value: denoise, range: 0.05...1, step: 0.05, recommended: 0.35)
            }
            PictureToggleRow(title: "SDXL fp16-fix VAE", isOn: $server.vaeFix, recommended: true)
            VideoTextRow(title: "Negative for realistic models (when yours is empty)", text: $server.realisticNegative)
            SettingsNote(text: "Used for pictures made on the Cloud GPU / My PC. Characters can have their own values (Edit character › Chat picture settings), which come first.")
        }
        .onChange(of: server) { (_: ServerImageSettings, new: ServerImageSettings) in ServerImageSettings.current = new }
    }
}

/// Face reference end (share of the steps) and weight type, from the model's family
/// (Illustrious: end 60 %, "ease in-out"). Shown and editable.
struct FaceRefExtraRows: View {
    @Binding var c: SDXLPictureConfig

    private var family: PictureFamily { PictureFamily.of(PCLink.shared.chatSDXLModel ?? "") }

    private var end: Binding<Double> {
        Binding(get: { c.faceEndValue(family) }, set: { (v: Double) in c.faceEnd = v })
    }

    private var type: Binding<String> {
        Binding(get: { c.faceTypeValue(family) }, set: { (v: String) in c.faceType = v })
    }

    var body: some View {
        PictureDoubleRow(title: "Face end", value: end, range: 0.2...1.0, step: 0.05, recommended: family.faceEnd)
        PictureNameRow(title: "Face weight type", value: type,
                       options: ["standard", "ease in-out", "linear", "ease in", "ease out", "weak input", "strong style transfer"],
                       recommended: family.faceWeightType)
        if family.isIllustrious {
            Text("Illustrious models: the face reference is off by default (it makes pictures look painted).")
                .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
        }
    }
}

/// Fast / Default / High (from the model's recommended values); "Custom" after a hand change.
struct SDXLPresetRow: View {
    @Binding var c: SDXLPictureConfig
    let model: String?

    private var current: SDXLPreset { SDXLPreset.detect(c, model: model) }

    private var selection: Binding<SDXLPreset> {
        Binding(get: { current }, set: { (p: SDXLPreset) in
            guard p != .custom else { return }
            Haptics.light()
            c = SDXLPreset.values(p, model: model, base: c)
        })
    }

    private var options: [(title: String, value: SDXLPreset)] {
        var list: [(title: String, value: SDXLPreset)] = [(title: "Fast", value: SDXLPreset.fast),
                                                          (title: "Default", value: SDXLPreset.standard),
                                                          (title: "High", value: SDXLPreset.high)]
        if current == .custom { list.append((title: "Custom", value: SDXLPreset.custom)) }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ThemedSegmented(options: options, selection: selection)
            Text(note)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private var note: String {
        let fam: String = model.map { PictureFamily.of($0).title } ?? "SDXL"
        switch current {
        case .fast: return "Fewer steps, lighter hires (\(fam))"
        case .standard: return "The model's recommended values (\(fam))"
        case .high: return "More steps plus hires (\(fam))"
        case .custom: return "Custom: a value was changed by hand"
        }
    }
}

/// What the server really has for fast Qwen edits; without a speed-up the full values are used.
struct QwenSpeedNote: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    private var speed: QwenSpeed { QwenSpeed.detect(pc.lists) }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: speed.fast ? "bolt.fill" : "exclamationmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(speed.fast ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.textSecondary))
            Text(speed.fast ? "Speed: " + speed.label + " · 8-step values used"
                            : "No speed LoRA found: the full values are used (about 40 steps, CFG 4)")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}
