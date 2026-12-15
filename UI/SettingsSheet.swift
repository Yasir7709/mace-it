import SwiftUI
import os

/// Settings: Simple (quality, image, general) or Advanced (accordion cards).
/// Every setting has a small ⓘ that opens a popover with a plain explanation.
struct SettingsSheet: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false
    @ObservedObject private var pc: PCLink = PCLink.shared

    /// The one selected model and its engine ("Qwen Image 2.1 Turbo · Cloud GPU").
    private var engineModelName: String {
        if pc.isActive { return (pc.effectiveModel.map { PCLink.displayName($0) } ?? "No model") + " · " + pc.serverName }
        return models.activeModelName + " · iPhone"
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsHeaderView(modelName: engineModelName) { dismiss() }
            SettingsModeSwitcher(simple: simpleBinding)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsStyle.cardSpacing) {
                    if settingsStore.settings.simpleMode {
                        SimpleSettings()
                    } else {
                        AdvancedSettings()
                    }
                    SettingsResetButton { confirmReset = true }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(SettingsBackground().ignoresSafeArea())
        .themedConfirm(isPresented: $confirmReset, title: "Reset all settings?",
                       message: "All settings go back to their defaults. Your models, LoRAs and images are not affected.",
                       confirmTitle: "Reset") {
            resetAll()
        }
        .onAppear { settingsStore.ensureSamplerSupported(by: models.activeEngine) }
    }

    private var simpleBinding: Binding<Bool> {
        Binding(get: { settingsStore.settings.simpleMode },
                set: { (v: Bool) in settingsStore.settings.simpleMode = v })
    }

    private func resetAll() {
        settingsStore.resetToDefaults()
        settingsStore.ensureSamplerSupported(by: models.activeEngine)
        if let level = settingsStore.settings.qualityLevel {
            settingsStore.applyQuality(level, model: models.selectedModel)
        }
    }
}

/// "Settings" with the current model name underneath, and a close button.
struct SettingsHeaderView: View {
    let modelName: String
    let onClose: () -> Void

    var body: some View {
        ZStack {
            VStack(spacing: 2) {
                Text("Settings")
                    .font(Theme.title)
                    .foregroundStyle(Theme.textPrimary)
                Text(modelName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .padding(.horizontal, 60)
            }
            HStack {
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                        .overlay(Circle().stroke(SettingsStyle.border, lineWidth: 1))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }
}

/// Slim Simple | Advanced switch (gradient on the selected side).
struct SettingsModeSwitcher: View {
    @Binding var simple: Bool

    var body: some View {
        HStack(spacing: 3) {
            SettingsModeButton(title: "Simple", selected: simple) { pick(true) }
            SettingsModeButton(title: "Advanced", selected: !simple) { pick(false) }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().stroke(SettingsStyle.border, lineWidth: 1))
    }

    private func pick(_ value: Bool) {
        guard value != simple else { return }
        Haptics.light()
        withAnimation(appSpring) { simple = value }
    }
}

struct SettingsModeButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Color.white : Theme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background {
                    if selected { Capsule().fill(Theme.accentGradient).opacity(0.85) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Simple

struct SimpleSettings: View {
    var body: some View {
        SettingsSectionTitle(text: "Quality")
        QualityCard()
        SettingsSectionTitle(text: "Image")
        ImageSettingsCard()
        SettingsSectionTitle(text: "General")
        GeneralSettingsCard(showHiresFix: true)
        SettingsSectionTitle(text: "Engine")
        EngineSettingsCard()
        SettingsSectionTitle(text: "Servers")
        ServersCard()
        SettingsSectionTitle(text: "Hires fix (Cloud GPU / My PC)")
        ServerHiresCard()
        SettingsSectionTitle(text: "Video (Cloud GPU)")
        GlobalVideoSettingsCard()
    }
}

/// Quality: a horizontal row of small selectable cards + one summary line.
struct QualityCard: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var timings = TimingStore.shared
    @ObservedObject private var pc: PCLink = PCLink.shared
    @ObservedObject private var serverTiming: ServerTiming = ServerTiming.shared

    private var isCustom: Bool { settingsStore.settings.qualityLevel == nil }
    /// A server (Cloud GPU / My PC) makes the pictures: its own presets and timings.
    private var onServer: Bool { pc.isActive && !pc.usesNonSDXLModel }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            QualityOptionsStrip(options: options, selectedID: selectedID) { (option: QualityOption) in
                select(option)
            }
            if pc.isActive, let t = pc.turboModel {
                TurboModelNote(model: t)
            } else if onServer {
                ServerQualityNote()
            } else if speed != nil {
                Text("A speed LoRA is on, so every level uses its steps. Turn it off for the normal levels.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(summary)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
            if !onServer { QualityFastNote() }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, SettingsStyle.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SettingsCardChrome())
    }

    private var selectedID: String {
        if let level = settingsStore.settings.qualityLevel { return level.rawValue }
        return "custom"
    }

    /// The speed LoRA that overrides steps (MLX only), if one is on.
    private var speed: SpeedLoRAInfo? {
        models.activeEngine == .mlx ? models.activeSpeedLoRA?.speed : nil
    }

    /// Each card: the real steps / sampler / size it will use and an estimate from those
    /// (measured speed of this model when known).
    private var options: [QualityOption] {
        if onServer { return serverOptions }
        let s = settingsStore.settings
        let model = models.selectedModel
        var list: [QualityOption] = []
        if isCustom {
            list.append(QualityOption(id: "custom", title: s.presetName ?? "Custom", icon: "slider.horizontal.3",
                                      time: QualityTime.text(estimate(s)), detail: QualityOption.detail(s),
                                      speedTag: false, level: nil))
        }
        for level in QualityLevel.levels(for: model) {
            let applied = level.apply(to: s, model: model, speed: speed)
            list.append(QualityOption(id: level.rawValue, title: level.shortName, icon: QualityOption.icon(for: level),
                                      time: QualityTime.text(estimate(applied)), detail: QualityOption.detail(applied),
                                      speedTag: speed != nil, level: level))
        }
        return list
    }

    private func estimate(_ s: GenerationSettings) -> Double {
        let key = models.selectedModel?.id.uuidString ?? "preview"
        if let measured = timings.estimate(modelKey: key, settings: s) { return measured }
        return QualityTime.rough(settings: s, engine: models.activeEngine, sdxl: models.selectedModel?.isSDXL == true)
    }

    /// e.g. "30 steps · Euler A · from model's recommended"
    private var summary: String {
        let s = settingsStore.settings
        var text = "\(s.steps) steps · \(s.sampler.displayName)"
        if s.hiresFix && models.activeEngine == .mlx { text += " · hi-res" }
        if models.selectedModel?.recommended != nil { text += " · from model's recommended" }
        return text
    }

    /// Server presets with times measured on that server ("—" until a job ran there).
    private var serverOptions: [QualityOption] {
        let model: String = pc.effectiveModel ?? ""
        _ = serverTiming.version
        return ServerQuality.levels.map { (level: QualityLevel) -> QualityOption in
            let p = ServerQuality.preset(level, model: model, loras: pc.lists.loras)
            let t: Double? = serverTiming.estimate(key: pc.activeKey, steps: p.steps, hires: p.hires)
            return QualityOption(id: level.rawValue, title: level.shortName, icon: QualityOption.icon(for: level),
                                 time: t.map { QualityTime.text($0) } ?? "—", detail: p.detail,
                                 speedTag: p.speedLoRA != nil, level: level)
        }
    }

    private func select(_ option: QualityOption) {
        guard let level = option.level else { return }
        Haptics.light()
        if onServer {
            // The server's preset (never the iPhone's LoRA switches).
            let p = ServerQuality.preset(level, model: pc.effectiveModel ?? "", loras: pc.lists.loras)
            withAnimation(appSpring) {
                settingsStore.silently { (s: inout GenerationSettings) in
                    s.qualityLevel = level
                    s.steps = p.steps
                    s.cfgScale = p.cfg
                    s.hiresFix = false
                    s.presetName = nil
                }
            }
            return
        }
        if level == .fast {
            // Use an imported speed LoRA (turn it on if needed).
            if models.activeSpeedLoRA == nil, let l = models.availableSpeedLoRAs.first {
                models.setLoRAEnabled(l.id, true)
                models.setLoRAWeight(l.id, l.speed?.weight ?? 1.0)
            }
        }
        settingsStore.currentSpeed = speed
        withAnimation(appSpring) { settingsStore.applyQuality(level, model: models.selectedModel) }
    }
}

/// One choice in the quality strip.
struct QualityOption: Identifiable, Equatable {
    let id: String
    let title: String
    let icon: String
    let time: String
    /// e.g. "25 steps · DPM++ 2M Karras · 832×1216"
    let detail: String
    /// A speed LoRA sets the steps for every level.
    let speedTag: Bool
    let level: QualityLevel?

    static func detail(_ s: GenerationSettings) -> String {
        "\(s.steps) steps · \(s.sampler.displayName)" + (s.hiresFix ? " · hi-res" : "")
    }

    static func icon(for level: QualityLevel) -> String {
        switch level {
        case .fast: return "bolt.fill"
        case .veryLow: return "scribble"
        case .low: return "pencil"
        case .medium: return "circle.lefthalf.filled"
        case .high: return "star.leadinghalf.filled"
        case .ultra: return "sparkles"
        }
    }
}

/// Time per image for the quality cards: measured on this phone when known,
/// otherwise a rough guess (shown with "~").
enum QualityTime {
    static func rough(settings s: GenerationSettings, engine: EngineKind, sdxl: Bool) -> Double {
        let scale = Double(s.width * s.height) / Double(512 * 512)
        let perStep: Double
        switch engine {
        case .mlx: perStep = sdxl ? 1.0 : 0.45
        case .coreML: perStep = 0.3
        case .preview: perStep = 0.02
        }
        var seconds = Double(s.steps) * perStep * scale + (engine == .preview ? 0.5 : 4)
        if s.hiresFix && engine == .mlx && !sdxl { seconds *= 2.2 }
        return seconds
    }

    static func text(_ seconds: Double) -> String {
        if seconds < 60 { return "~\(max(1, Int(seconds.rounded()))) s" }
        let minutes = seconds / 60
        if minutes < 10 { return String(format: "~%.0f min", minutes.rounded()) }
        return "~\(Int(minutes)) min"
    }
}

struct QualityOptionsStrip: View {
    let options: [QualityOption]
    let selectedID: String
    let onSelect: (QualityOption) -> Void

    var body: some View {
        PeekingCardRow(items: options, selectedID: selectedID, visibleCount: 3.35) { (option: QualityOption, width: CGFloat) in
            QualityOptionCard(option: option, selected: option.id == selectedID, width: width) {
                onSelect(option)
            }
        }
    }
}

/// Small card: icon, name, time, steps · sampler. The selected one has a gradient border
/// and a glow that follows the rounded corners.
struct QualityOptionCard: View {
    let option: QualityOption
    let selected: Bool
    let width: CGFloat
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Image(systemName: option.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : Theme.textSecondary)
                        .frame(height: 18)
                    Spacer(minLength: 2)
                    if option.speedTag {
                        QualitySpeedTag()
                    }
                }
                Text(option.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Text(option.time)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Text(option.detail)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .topLeading)
            }
            .padding(10)
            .frame(width: width, alignment: .leading)
            .background {
                ZStack {
                    if selected {
                        shape.fill(Theme.violet.opacity(0.35)).blur(radius: 9)
                    }
                    shape.fill(Color(white: selected ? 0.16 : 0.10))
                }
            }
            .overlay(shape.stroke(selected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(SettingsStyle.border),
                                  lineWidth: selected ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(PressableStyle())
        .disabled(option.level == nil)
        .accessibilityLabel("\(option.title), \(option.time), \(option.detail)\(selected ? ", selected" : "")")
    }
}

/// Tiny "Speed LoRA" tag on the quality cards.
struct QualitySpeedTag: View {
    var body: some View {
        Text("Speed LoRA")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 4)
            .frame(height: 13)
            .background(Capsule().fill(Theme.accentGradient))
            .lineLimit(1)
            .fixedSize()
    }
}

/// The note under Quality when Fast is chosen.
struct QualityFastNote: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        if settingsStore.settings.qualityLevel == .fast {
            if let l = models.activeSpeedLoRA, let sp = l.speed {
                Text("Using the speed LoRA “\(l.displayName)” (\(sp.kind.label)).")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
            } else {
                Text("Fast works best with a speed LoRA (e.g. SDXL-Lightning, Hyper-SDXL or DMD2). Import one in Models; until then Fast uses a quick size and 8 steps.")
                    .font(Theme.caption).foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Image card

/// Aspect-ratio chips with the resulting size, and the number of images.
struct ImageSettingsCard: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            shapeRow
            SettingsHairline()
            CompactRow(title: "Images", topic: .imageCount) {
                ImageCountStepper(value: settingsStore.settings.batchSize, maximum: maxImages) { (n: Int) in
                    settingsStore.settings.batchSize = n
                }
            }
        }
        .padding(.horizontal, SettingsStyle.cardPadding)
        .padding(.vertical, 6)
        .modifier(SettingsCardChrome())
    }

    private var maxImages: Int {
        let s = settingsStore.settings
        guard s.parallelBatch else { return 4 }
        return max(1, min(4, GenerationController.maxParallel(kind: models.activeEngine, width: s.width, height: s.height)))
    }

    private var photoSize: (Int, Int)? {
        guard app.mode == .edit, let photo = app.attachedImage else { return nil }
        let px = CGSize(width: photo.size.width * photo.scale, height: photo.size.height * photo.scale)
        return EditSizing.size(forPhoto: px, model: models.selectedModel, lowMemory: EditSizing.lowMemory)
    }

    @ViewBuilder
    private var shapeRow: some View {
        if let p = photoSize {
            CompactRow(title: "Shape", topic: .size) {
                LockedSizeLabel(text: "Photo · \(p.0)×\(p.1)")
            }
        } else if let locked = models.activeLockedSize {
            CompactRow(title: "Shape", topic: .size) {
                LockedSizeLabel(text: "\(locked.width)×\(locked.height)")
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                CompactRow(title: "Shape", topic: .size) {
                    Text("\(settingsStore.settings.width)×\(settingsStore.settings.height)")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                }
                AspectChipsRow(sdxl: models.selectedModel?.isSDXL == true,
                               width: settingsStore.settings.width, height: settingsStore.settings.height) { (w: Int, h: Int) in
                    var updated = settingsStore.settings
                    updated.width = w
                    updated.height = h
                    settingsStore.settings = updated
                }
                .padding(.bottom, 10)
            }
        }
    }
}

struct LockedSizeLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock").font(.system(size: 11))
            Text(text).font(.system(size: 13, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(Theme.textSecondary)
    }
}

/// 1:1 · 2:3 · 3:2 · 9:16 · 16:9 with the size each one makes.
struct AspectChipsRow: View {
    let sdxl: Bool
    let width: Int
    let height: Int
    let onPick: (Int, Int) -> Void

    private static let order: [AspectRatio] = [.square, .portrait2x3, .landscape3x2, .tall9x16, .wide16x9]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(AspectChipsRow.order) { (ratio: AspectRatio) in
                let size = sizeFor(ratio)
                AspectChip(title: ratio.rawValue, size: size, selected: isSelected(ratio)) {
                    Haptics.light()
                    onPick(size.0, size.1)
                }
            }
        }
    }

    private func sizeFor(_ ratio: AspectRatio) -> (Int, Int) {
        let base = ratio.size
        if sdxl { return SizePresets.adapt(width: base.width, height: base.height, sdxl: true) }
        return (base.width, base.height)
    }

    private func isSelected(_ ratio: AspectRatio) -> Bool {
        let a = Double(ratio.size.width) / Double(ratio.size.height)
        let b = Double(max(1, width)) / Double(max(1, height))
        return abs(a - b) / a < 0.04
    }
}

struct AspectChip: View {
    let title: String
    let size: (Int, Int)
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            VStack(spacing: 4) {
                AspectShapeIcon(width: CGFloat(size.0), height: CGFloat(size.1), maxSide: 14)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("\(size.0)×\(size.1)")
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(selected ? Color.white : Theme.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(shape.fill(Color.white.opacity(selected ? 0.10 : 0.04)))
            .overlay(shape.stroke(selected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(SettingsStyle.border),
                                  lineWidth: selected ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(PressableStyle())
    }
}

/// Compact − N + stepper (1…maximum).
struct ImageCountStepper: View {
    let value: Int
    let maximum: Int
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            StepperHalf(systemImage: "minus", enabled: value > 1) { onChange(value - 1) }
            Text("\(value)")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 30)
            StepperHalf(systemImage: "plus", enabled: value < maximum) { onChange(value + 1) }
        }
        .frame(height: 32)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .overlay(Capsule().stroke(SettingsStyle.border, lineWidth: 1))
    }
}

struct StepperHalf: View {
    let systemImage: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(enabled ? Theme.textPrimary : Theme.textTertiary.opacity(0.5))
                .frame(width: 36, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

// MARK: - General card

/// Safe mode (and, in Simple, Hi-res fix for SD 1.5 MLX models).
struct GeneralSettingsCard: View {
    let showHiresFix: Bool
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    private var hiresAvailable: Bool {
        showHiresFix && models.activeEngine == .mlx && models.selectedModel?.isSDXL != true
    }

    var body: some View {
        CompactGroup {
            CompactRow(title: "Safe mode", topic: .safeMode) {
                Toggle("Safe mode", isOn: $settingsStore.settings.safeMode).labelsHidden()
            }
            if hiresAvailable {
                SettingsHairline()
                CompactRow(title: "Hi-res fix", topic: .hiresFix) {
                    Toggle("Hi-res fix", isOn: $settingsStore.settings.hiresFix).labelsHidden()
                }
            }
        }
    }
}
