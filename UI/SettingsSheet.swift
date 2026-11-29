import SwiftUI
import os

/// Settings in the app's dark style: Simple (one quality choice) or Advanced (everything).
/// Every setting has an ⓘ button with a plain-language explanation.
struct SettingsSheet: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController
    @Environment(\.dismiss) private var dismiss

    @State private var infoTopic: SettingTopic?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    modeSwitcher
                    if settingsStore.settings.simpleMode {
                        SimpleQualityCard(info: show)
                        RecommendedCard(info: show)
                        Button {
                            withAnimation(appSpring) { settingsStore.settings.simpleMode = false }
                        } label: {
                            Label("Advanced: all settings", systemImage: "slider.horizontal.3")
                                .font(.system(size: 15, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.08)))
                        }
                        .buttonStyle(PressableStyle())
                    } else {
                        GenerationCard(info: show)
                        PromptCard(info: show)
                        QualityCard(info: show)
                        PerformanceCard(info: show)
                        StorageCard()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") {
                        settingsStore.resetToDefaults()
                        settingsStore.ensureSamplerSupported(by: models.activeEngine)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .alert(infoTopic?.title ?? "", isPresented: Binding(
                get: { infoTopic != nil },
                set: { if !$0 { infoTopic = nil } }
            )) {
                Button("OK") { infoTopic = nil }
            } message: {
                Text(infoTopic?.text ?? "")
            }
        }
        .onAppear {
            settingsStore.ensureSamplerSupported(by: models.activeEngine)
        }
    }

    private func show(_ topic: SettingTopic) {
        infoTopic = topic
    }

    private var modeSwitcher: some View {
        HStack(spacing: 4) {
            ForEach([true, false], id: \.self) { simple in
                let selected = settingsStore.settings.simpleMode == simple
                Button {
                    withAnimation(appSpring) { settingsStore.settings.simpleMode = simple }
                } label: {
                    Text(simple ? "Simple" : "Advanced")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Color.white.opacity(0.8))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(Capsule().fill(selected ? Color.white : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .padding(.top, 4)
    }
}

// MARK: - Building blocks

/// Rounded card with a short header.
struct SettingsCard<Content: View>: View {
    let title: String
    var footer: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.5))
                .padding(.leading, 6)
            VStack(alignment: .leading, spacing: 14) {
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white.opacity(0.06), lineWidth: 1))
            if let footer = footer {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .padding(.horizontal, 6)
            }
        }
    }
}

/// Small ⓘ button.
struct InfoButton: View {
    let topic: SettingTopic
    let info: (SettingTopic) -> Void

    var body: some View {
        Button {
            info(topic)
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 15, weight: .light))
                .foregroundStyle(Color.white.opacity(0.55))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About \(topic.title)")
    }
}

/// Label + ⓘ on the left, any control on the right.
struct SettingRow<Trailing: View>: View {
    let title: String
    let topic: SettingTopic
    let info: (SettingTopic) -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 2) {
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(.white)
            InfoButton(topic: topic, info: info)
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// Labelled slider with its value on the right and an optional note under it.
struct SliderSetting: View {
    let title: String
    let topic: SettingTopic
    let info: (SettingTopic) -> Void
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueText: String
    var note: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingRow(title: title, topic: topic, info: info) {
                Text(valueText)
                    .font(.system(size: 15, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.75))
            }
            Slider(value: $value, in: range, step: step)
                .tint(.white)
            if let note = note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.5))
            }
        }
    }
}

/// Compact menu-style picker button (shows the current value and a chevron).
struct MenuValueLabel: View {
    let text: String
    var systemImage: String? = nil
    var shape: (Int, Int)? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let s = shape {
                AspectShapeIcon(width: CGFloat(s.0), height: CGFloat(s.1), maxSide: 13)
            } else if let icon = systemImage {
                Image(systemName: icon).font(.system(size: 13, weight: .light))
            }
            Text(text)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 11, weight: .regular))
                .opacity(0.6)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Capsule().fill(Color.white.opacity(0.1)))
    }
}

// MARK: - Simple mode

struct SimpleQualityCard: View {
    let info: (SettingTopic) -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var timings = TimingStore.shared

    var body: some View {
        SettingsCard(title: "Quality",
                     footer: footerText) {
            HStack {
                Text("For \(models.activeModelName)")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .lineLimit(1)
                InfoButton(topic: .quality, info: info)
                Spacer()
                if settingsStore.settings.qualityLevel == nil {
                    Text("Custom")
                        .font(.system(size: 12, weight: .bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.15)))
                }
            }
            ForEach(QualityLevel.allCases) { level in
                levelRow(level)
            }
        }
    }

    private var footerText: String {
        let key = models.selectedModel?.id.uuidString ?? "preview"
        return timings.timings[key] == nil
            ? "Times appear after your first image with this model (“~?” until measured)."
            : "Estimated time per image on this phone, at the current size."
    }

    private func levelRow(_ level: QualityLevel) -> some View {
        let model = models.selectedModel
        let preview = level.apply(to: settingsStore.settings, model: model)
        let key = model?.id.uuidString ?? "preview"
        let estimate = TimingStore.format(timings.estimate(modelKey: key, settings: preview))
        let selected = settingsStore.settings.qualityLevel == level
        var details = "\(preview.steps) steps · \(preview.sampler.displayName)"
        if preview.hiresFix { details += " · hi-res" }
        return Button {
            withAnimation(appSpring) { settingsStore.applyQuality(level, model: model) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.4))
                VStack(alignment: .leading, spacing: 2) {
                    Text(level.displayName)
                        .font(.system(size: 16, weight: .semibold))
                    Text("\(level.blurb) · \(details)")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .lineLimit(2)
                }
                Spacer()
                Text(estimate)
                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.8))
            }
            .foregroundStyle(.white)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The model author's recommended values, saved per model.
struct RecommendedCard: View {
    let info: (SettingTopic) -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    @State private var steps: Double = 25
    @State private var cfg: Double = 7
    @State private var sampler: Sampler = .dpmpp2mKarras
    @State private var clipSkip: Int = 1
    @State private var loadedFor: UUID?

    var body: some View {
        if let model = models.selectedModel {
            SettingsCard(title: "Recommended for this model",
                         footer: model.recommended == nil
                            ? "Copy the values from the model's page (e.g. Civitai), then Save."
                            : "Saved. Quality levels start from these values.") {
                HStack {
                    Text(model.displayName).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.6)).lineLimit(1)
                    InfoButton(topic: .recommended, info: info)
                    Spacer()
                }
                SliderSetting(title: "Steps", topic: .steps, info: info, value: $steps, range: 8...50, step: 1,
                              valueText: "\(Int(steps))")
                SliderSetting(title: "CFG scale", topic: .cfg, info: info, value: $cfg, range: 1...15, step: 0.5,
                              valueText: GenerationController.format(cfg))
                SettingRow(title: "Sampler", topic: .sampler, info: info) {
                    Menu {
                        ForEach(model.engine.supportedSamplers) { s in
                            Button(s.displayName) { sampler = s }
                        }
                    } label: {
                        MenuValueLabel(text: sampler.displayName)
                    }
                }
                if model.engine == .mlx {
                    SettingRow(title: "CLIP skip", topic: .clipSkip, info: info) {
                        Picker("CLIP skip", selection: $clipSkip) {
                            Text("1").tag(1)
                            Text("2").tag(2)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 110)
                    }
                }
                HStack {
                    Button("Save") {
                        let rec = RecommendedSettings(steps: Int(steps), cfg: cfg, sampler: sampler,
                                                      clipSkip: model.engine == .mlx ? clipSkip : nil)
                        models.setRecommended(model.id, rec)
                        var updated = model
                        updated.recommended = rec
                        settingsStore.applyQuality(settingsStore.settings.qualityLevel ?? .medium, model: updated)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                    if model.recommended != nil {
                        Button("Clear") {
                            models.setRecommended(model.id, nil)
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    }
                    Spacer()
                }
            }
            .onAppear { load(model) }
            .onChange(of: models.selectedModelID) { _, _ in
                if let m = models.selectedModel { load(m) }
            }
        }
    }

    private func load(_ model: ImportedModel) {
        guard loadedFor != model.id else { return }
        loadedFor = model.id
        let rec = model.recommended
        steps = Double(rec?.steps ?? 25)
        cfg = rec?.cfg ?? 7
        let supported = model.engine.supportedSamplers
        sampler = rec?.sampler ?? (supported.contains(.dpmpp2mKarras) ? .dpmpp2mKarras : (supported.first ?? .dpmpp2m))
        clipSkip = rec?.clipSkip ?? 1
    }
}

// MARK: - Advanced cards

struct GenerationCard: View {
    let info: (SettingTopic) -> Void
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    private var stepsBinding: Binding<Double> {
        Binding(get: { Double(settingsStore.settings.steps) },
                set: { settingsStore.settings.steps = Int($0.rounded()) })
    }

    var body: some View {
        let s = settingsStore.settings
        SettingsCard(title: "Generation") {
            SliderSetting(title: "Steps", topic: .steps, info: info, value: stepsBinding, range: 1...50, step: 1,
                          valueText: "\(s.steps)")
            SliderSetting(title: "CFG scale", topic: .cfg, info: info, value: $settingsStore.settings.cfgScale,
                          range: 1...20, step: 0.5, valueText: GenerationController.format(s.cfgScale))
            SettingRow(title: "Sampler", topic: .sampler, info: info) {
                Menu {
                    ForEach(models.activeEngine.supportedSamplers) { sampler in
                        Button {
                            settingsStore.settings.sampler = sampler
                        } label: {
                            if sampler == s.sampler { Label(sampler.displayName, systemImage: "checkmark") }
                            else { Text(sampler.displayName) }
                        }
                    }
                } label: {
                    MenuValueLabel(text: s.sampler.displayName)
                }
            }
            SettingRow(title: "Size", topic: .size, info: info) {
                sizePicker
            }
            SettingRow(title: "Images", topic: .imageCount, info: info) {
                // Chosen with the "Images" chip above the text box.
                Text("\(s.batchSize) · set with the Images chip")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
            SliderSetting(title: app.maskImage == nil ? "Strength (Edit Picture)" : "Strength (painted area)",
                          topic: app.maskImage == nil ? .strength : .inpaintStrength, info: info,
                          value: $settingsStore.settings.strength, range: 0...1, step: 0.01,
                          valueText: "\(Int((s.strength * 100).rounded()))%",
                          note: "Will run \(GenerationSettings.stepsRun(steps: s.steps, strength: s.strength)) of \(s.steps) steps when editing. Describe the whole result you want, not the change.")
        }
    }

    @ViewBuilder
    private var sizePicker: some View {
        let s = settingsStore.settings
        if let locked = models.activeLockedSize {
            HStack(spacing: 6) {
                Image(systemName: "lock").font(.system(size: 12))
                Text("\(locked.width)×\(locked.height)").font(.system(size: 15, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(Color.white.opacity(0.7))
        } else {
            Menu {
                Section("Sizes") {
                    ForEach(SizePreset.all) { preset in
                        sizeButton(preset.width, preset.height, label: preset.label)
                    }
                }
                Section("Aspect ratios") {
                    ForEach(AspectRatio.allCases) { ratio in
                        sizeButton(ratio.size.width, ratio.size.height,
                                   label: "\(ratio.rawValue)  ·  \(ratio.size.width)×\(ratio.size.height)")
                    }
                }
            } label: {
                MenuValueLabel(text: "\(s.width)×\(s.height)", shape: (s.width, s.height))
            }
        }
    }

    private func sizeButton(_ w: Int, _ h: Int, label: String) -> some View {
        let s = settingsStore.settings
        return Button {
            var updated = settingsStore.settings
            updated.width = w
            updated.height = h
            settingsStore.settings = updated
        } label: {
            Label(label, systemImage: (s.width == w && s.height == h) ? "checkmark"
                  : (w == h ? "square" : (w > h ? "rectangle" : "rectangle.portrait")))
        }
    }
}

struct PromptCard: View {
    let info: (SettingTopic) -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var seedText: String = ""

    var body: some View {
        SettingsCard(title: "Prompt & seed") {
            VStack(alignment: .leading, spacing: 6) {
                SettingRow(title: "Negative prompt", topic: .negativePrompt, info: info) { EmptyView() }
                TextField("Things to avoid (e.g. blurry, low quality)",
                          text: $settingsStore.settings.negativePrompt, axis: .vertical)
                    .lineLimit(2...5)
                    .font(.system(size: 15))
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
            }
            VStack(alignment: .leading, spacing: 6) {
                SettingRow(title: "Seed", topic: .seed, info: info) {
                    Text(settingsStore.settings.seed < 0 ? "Random" : "Fixed")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
                HStack(spacing: 8) {
                    TextField("-1 = random", text: $seedText)
                        .keyboardType(.numbersAndPunctuation)
                        .font(.system(size: 15).monospacedDigit())
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
                        .onSubmit { commitSeed() }
                        .onChange(of: seedText) { _, _ in commitSeed() }
                    Button {
                        let value = Int(UInt32.random(in: 0...UInt32.max))
                        settingsStore.settings.seed = value
                        seedText = String(value)
                    } label: {
                        Image(systemName: "dice")
                            .font(.system(size: 17, weight: .light))
                            .frame(width: 44, height: 40)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pick a random seed")
                    Button {
                        settingsStore.settings.seed = -1
                        seedText = "-1"
                    } label: {
                        Text("Random")
                            .font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .onAppear { seedText = String(settingsStore.settings.seed) }
    }

    private func commitSeed() {
        let trimmed = seedText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let value = Int(trimmed) else { return }
        let clamped = max(-1, min(Int(UInt32.max), value))
        if settingsStore.settings.seed != clamped { settingsStore.settings.seed = clamped }
    }
}

struct QualityCard: View {
    let info: (SettingTopic) -> Void
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    private var hiresStepsBinding: Binding<Double> {
        Binding(get: { Double(settingsStore.settings.hiresSteps) },
                set: { settingsStore.settings.hiresSteps = Int($0.rounded()) })
    }

    var body: some View {
        let s = settingsStore.settings
        let mlx = models.activeEngine == .mlx
        SettingsCard(title: "Quality", footer: mlx ? nil : "CLIP skip, hi-res fix and painted-area edits need an MLX model.") {
            SettingRow(title: "CLIP skip", topic: .clipSkip, info: info) {
                Picker("CLIP skip", selection: $settingsStore.settings.clipSkip) {
                    Text("1").tag(1)
                    Text("2").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
                .disabled(!mlx)
            }
            SettingRow(title: "Tiled VAE decoding", topic: .tiledVAE, info: info) {
                Toggle("Tiled VAE decoding", isOn: $settingsStore.settings.tiledVAE).labelsHidden()
            }
            SettingRow(title: "Hi-res fix", topic: .hiresFix, info: info) {
                Toggle("Hi-res fix", isOn: $settingsStore.settings.hiresFix).labelsHidden().disabled(!mlx)
            }
            if s.hiresFix && mlx {
                SliderSetting(title: "Hi-res steps", topic: .hiresSteps, info: info, value: hiresStepsBinding,
                              range: 5...40, step: 1, valueText: "\(s.hiresSteps)")
                SliderSetting(title: "Hi-res strength", topic: .hiresStrength, info: info,
                              value: $settingsStore.settings.hiresStrength, range: 0.2...0.8, step: 0.05,
                              valueText: "\(Int((s.hiresStrength * 100).rounded()))%",
                              note: "Adds \(GenerationSettings.stepsRun(steps: s.hiresSteps, strength: s.hiresStrength)) steps at \(hiresSize(s)). Skipped for painted-area edits.")
            }
        }
    }

    private func hiresSize(_ s: GenerationSettings) -> String {
        let w = max(64, Int((Double(s.width) * 1.5 / 64).rounded()) * 64)
        let h = max(64, Int((Double(s.height) * 1.5 / 64).rounded()) * 64)
        return "\(w)×\(h)"
    }
}

struct PerformanceCard: View {
    let info: (SettingTopic) -> Void
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController

    @State private var checkingCompute = false
    @State private var computeReport: String?

    var body: some View {
        let s = settingsStore.settings
        let together = GenerationController.maxParallel(kind: models.activeEngine, width: s.width, height: s.height)
        SettingsCard(title: "Performance") {
            SettingRow(title: "Live preview", topic: .livePreview, info: info) {
                Menu {
                    ForEach(PreviewFrequency.choices, id: \.self) { every in
                        Button(PreviewFrequency.label(every)) { settingsStore.settings.previewEvery = every }
                    }
                } label: {
                    MenuValueLabel(text: PreviewFrequency.label(s.previewEvery))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                SettingRow(title: "Generate at the same time", topic: .parallel, info: info) {
                    Toggle("Generate at the same time", isOn: $settingsStore.settings.parallelBatch).labelsHidden()
                }
                Text(s.parallelBatch
                     ? (together >= 4 ? "Up to 4 at once right now. Usually not faster on iPhone; uses much more memory."
                        : "Up to \(together) at once right now (not enough memory for \(together + 1) with this model and size). Usually not faster on iPhone; uses much more memory.")
                     : "Off: images are made one by one. Usually not faster on iPhone; uses much more memory.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.5))
            }
            SettingRow(title: "Keep model in memory", topic: .keepInMemory, info: info) {
                Toggle("Keep model in memory", isOn: $settingsStore.settings.keepModelInMemory)
                    .labelsHidden()
                    .onChange(of: settingsStore.settings.keepModelInMemory) { _, keep in
                        if !keep { generator.unloadModel() }
                    }
            }
            SettingRow(title: "Core ML runs on", topic: .computeUnits, info: info) {
                Menu {
                    ForEach(CoreMLCompute.allCases) { choice in
                        Button(choice.displayName) { settingsStore.settings.coreMLCompute = choice }
                    }
                } label: {
                    MenuValueLabel(text: s.coreMLCompute.displayName)
                }
            }
            SettingRow(title: "Prefer Core ML", topic: .preferCoreML, info: info) {
                Toggle("Prefer Core ML", isOn: $settingsStore.settings.preferCoreML).labelsHidden()
            }
            if let model = models.selectedModel, model.engine == .coreML {
                Button {
                    checkCompute(model)
                } label: {
                    HStack(spacing: 8) {
                        if checkingCompute { ProgressView().tint(.white) }
                        Text(checkingCompute ? "Checking… (can take a minute)" : "Check where the model runs")
                    }
                    .font(.system(size: 14, weight: .medium))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .disabled(checkingCompute || generator.isGenerating)
                if let report = computeReport {
                    Text(report)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .textSelection(.enabled)
                }
            }
            HStack {
                Text("LoRA weight").font(.system(size: 15))
                InfoButton(topic: .loraWeight, info: info)
                Spacer()
                Button("Open LoRAs") { app.showLoRASheet = true }
                    .font(.system(size: 14, weight: .medium))
            }
        }
    }

    private func checkCompute(_ model: ImportedModel) {
        checkingCompute = true
        computeReport = nil
        let url = model.url
        let compute = settingsStore.settings.coreMLCompute
        Task {
            let report = await ComputePlanCheck.run(modelFolder: url, compute: compute)
            computeReport = report
            checkingCompute = false
        }
    }
}

struct StorageCard: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var models: ModelStore

    @State private var storageText: String = "Calculating…"
    @State private var confirmClear = false
    @State private var clearing = false

    var body: some View {
        SettingsCard(title: "Storage", footer: "Clear cache removes temporary files only. Your models and images stay.") {
            HStack {
                Text("Models & LoRAs").font(.system(size: 15))
                Spacer()
                Text(storageText).font(.system(size: 15).monospacedDigit()).foregroundStyle(Color.white.opacity(0.7))
            }
            HStack {
                Text("Memory available to app").font(.system(size: 15))
                Spacer()
                Text(memoryText).font(.system(size: 15).monospacedDigit()).foregroundStyle(Color.white.opacity(0.7))
            }
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                HStack {
                    if clearing { ProgressView() }
                    Text("Clear cache")
                }
                .font(.system(size: 15, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.15)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.45))
        }
        .task { await refreshStorage() }
        .confirmationDialog("Clear temporary files?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear cache", role: .destructive) {
                clearing = true
                Task {
                    let freed = await models.clearCache()
                    clearing = false
                    app.showToast("Freed \(AppPaths.formatBytes(freed))")
                    await refreshStorage()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var memoryText: String {
        let bytes = Int64(os_proc_available_memory())
        return bytes > 0 ? AppPaths.formatBytes(bytes) : "Unknown"
    }

    private func refreshStorage() async {
        let bytes = await models.storageUsed()
        storageText = AppPaths.formatBytes(bytes)
    }
}
