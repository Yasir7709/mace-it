import SwiftUI
import os

/// Compact Settings: Simple (quality + two toggles) or Advanced (collapsible sections).
/// Every setting has a small ⓘ that opens a popover with a plain explanation.
struct SettingsSheet: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Settings") { dismiss() }
            modeSwitcher
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 10) {
                    if settingsStore.settings.simpleMode {
                        SimpleSettings()
                    } else {
                        AdvancedSettings()
                    }
                    Button {
                        confirmReset = true
                    } label: {
                        Text("Reset to defaults")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.danger.opacity(0.85))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset settings", role: .destructive) {
                settingsStore.resetToDefaults()
                settingsStore.ensureSamplerSupported(by: models.activeEngine)
                if let level = settingsStore.settings.qualityLevel {
                    settingsStore.applyQuality(level, model: models.selectedModel)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your models, LoRAs and images are not affected.")
        }
        .onAppear { settingsStore.ensureSamplerSupported(by: models.activeEngine) }
    }

    private var modeSwitcher: some View {
        HStack(spacing: 4) {
            ForEach([true, false], id: \.self) { simple in
                let selected = settingsStore.settings.simpleMode == simple
                Button {
                    Haptics.light()
                    withAnimation(appSpring) { settingsStore.settings.simpleMode = simple }
                } label: {
                    Text(simple ? "Simple" : "Advanced")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(selected ? Color.white : Theme.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background {
                            if selected { Capsule().fill(Theme.accentGradient).opacity(0.85) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(Theme.fill))
    }
}

// MARK: - Compact building blocks

/// Small ⓘ that shows its explanation in a popover.
struct InfoPopoverButton: View {
    let topic: SettingTopic
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 13, weight: .light))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 26, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About \(topic.title)")
        .popover(isPresented: $showing, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(topic.title).font(.system(size: 15, weight: .semibold))
                Text(topic.text).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 290, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// One compact row: label + ⓘ on the left, value / control on the right.
struct CompactRow<Trailing: View>: View {
    let title: String
    let topic: SettingTopic?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 0) {
            Text(title).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1)
            if let topic = topic { InfoPopoverButton(topic: topic) }
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: 38)
    }
}

/// Slider on the same row as its label and value.
struct CompactSlider: View {
    let title: String
    let topic: SettingTopic
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueText: String

    var body: some View {
        HStack(spacing: 0) {
            Text(title).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1).fixedSize()
            InfoPopoverButton(topic: topic)
            Slider(value: $value, in: range, step: step)
                .tint(Theme.accent)
                .padding(.horizontal, 6)
            Text(valueText)
                .font(.system(size: 14, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .frame(minWidth: 40, alignment: .trailing)
        }
        .frame(minHeight: 38)
    }
}

/// Small menu value: current value + up/down chevron.
struct MenuValueLabel: View {
    let text: String
    var shape: (Int, Int)? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let s = shape {
                AspectShapeIcon(width: CGFloat(s.0), height: CGFloat(s.1), maxSide: 12)
            }
            Text(text).font(.system(size: 14, weight: .medium)).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).opacity(0.6)
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Capsule().fill(Theme.fillStrong))
    }
}

/// Rounded group of rows with thin separators.
struct CompactGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            content()
        }
        .padding(.horizontal, Theme.padding)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.fill))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }
}

/// Section that opens and closes; remembers its state while the sheet is open.
struct CollapsibleSection<Content: View>: View {
    let title: String
    let systemImage: String
    @Binding var open: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 6) {
            Button {
                Haptics.light()
                withAnimation(appSpring) { open.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 22)
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, Theme.padding)
                .frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.fill))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                CompactGroup { content() }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

// MARK: - Simple

struct SimpleSettings: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var timings = TimingStore.shared

    var body: some View {
        let s = settingsStore.settings
        let model = models.selectedModel
        CompactGroup {
            HStack(spacing: 0) {
                Text("Quality").font(Theme.body)
                InfoPopoverButton(topic: .quality)
                Spacer()
                if let preset = s.presetName {
                    Text(preset)
                        .font(.system(size: 11, weight: .bold))
                        .lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.accentGradient).opacity(0.7))
                } else if s.qualityLevel == nil {
                    Text("Custom")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.fillStrong))
                }
            }
            .frame(minHeight: 36)
            HStack(spacing: 3) {
                ForEach(QualityLevel.levels(for: model)) { level in
                    let selected = s.qualityLevel == level
                    Button {
                        Haptics.light()
                        if level == .fast {
                            // Use an imported speed LoRA (turn it on if needed).
                            if models.activeSpeedLoRA == nil, let l = models.availableSpeedLoRAs.first {
                                models.setLoRAEnabled(l.id, true)
                                models.setLoRAWeight(l.id, l.speed?.weight ?? 1.0)
                            }
                            settingsStore.currentSpeed = models.activeSpeedLoRA?.speed
                        }
                        withAnimation(appSpring) { settingsStore.applyQuality(level, model: model) }
                    } label: {
                        Text(level.shortName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(selected ? Color.white : Theme.textSecondary)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accentGradient).opacity(0.85)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill))
            Text(summary(s, model: model))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .padding(.vertical, 4)
            if s.qualityLevel == .fast {
                if let l = models.activeSpeedLoRA, let sp = l.speed {
                    Text("Using the speed LoRA “\(l.displayName)” (\(sp.kind.label)).")
                        .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                } else {
                    Text("Fast works best with a speed LoRA. Download an SDXL speed LoRA such as SDXL-Lightning 4-step, Hyper-SDXL 8-step or DMD2 4-step (.safetensors, from Civitai or Hugging Face) and import it in Models. Until then Fast just uses the quick size and 12 steps.")
                        .font(Theme.caption).foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        CompactGroup {
            CompactRow(title: "Safe mode", topic: .safeMode) {
                Toggle("Safe mode", isOn: $settingsStore.settings.safeMode).labelsHidden()
            }
            if models.activeEngine == .mlx && models.selectedModel?.isSDXL != true {
                Divider().opacity(0.3)
                CompactRow(title: "Hi-res fix", topic: .hiresFix) {
                    Toggle("Hi-res fix", isOn: $settingsStore.settings.hiresFix).labelsHidden()
                }
            }
        }
    }

    /// e.g. "25 steps · DPM++ 2M Karras · ~7 s"
    private func summary(_ s: GenerationSettings, model: ImportedModel?) -> String {
        let key = model?.id.uuidString ?? "preview"
        var text = "\(s.steps) steps · \(s.sampler.displayName)"
        if s.hiresFix && models.activeEngine == .mlx { text += " · hi-res" }
        text += " · " + TimingStore.format(timings.estimate(modelKey: key, settings: s))
        if model?.recommended != nil { text += " · from model's recommended" }
        return text
    }
}

// MARK: - Advanced

struct AdvancedSettings: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController

    @State private var openGeneration = true
    @State private var openImage = false
    @State private var openQuality = false
    @State private var openPerformance = false
    @State private var openPresets = false
    @State private var openStorage = false
    @State private var openAbout = false

    @State private var seedText = ""
    @State private var storageText = "…"
    @State private var confirmClear = false
    @State private var checkingCompute = false
    @State private var computeReport: String?

    private var stepsBinding: Binding<Double> {
        Binding(get: { Double(settingsStore.settings.steps) }, set: { settingsStore.settings.steps = Int($0.rounded()) })
    }
    private var hiresStepsBinding: Binding<Double> {
        Binding(get: { Double(settingsStore.settings.hiresSteps) }, set: { settingsStore.settings.hiresSteps = Int($0.rounded()) })
    }

    // One property per section: a single huge body is too slow for older compilers.
    var body: some View {
        generationSection
        imageSection
        qualitySection
        presetsSection
        performanceSection
        storageSection
        aboutSection
    }

    @ViewBuilder
    private var generationSection: some View {
        let s = settingsStore.settings
        CollapsibleSection(title: "Generation", systemImage: "sparkles", open: $openGeneration) {
            CompactSlider(title: "Steps", topic: .steps, value: stepsBinding, range: 1...50, step: 1, valueText: "\(s.steps)")
            CompactSlider(title: "CFG", topic: .cfg, value: $settingsStore.settings.cfgScale, range: 1...20, step: 0.5,
                          valueText: GenerationController.format(s.cfgScale))
            CompactRow(title: "Sampler", topic: .sampler) {
                Menu {
                    ForEach(models.activeEngine.supportedSamplers) { sampler in
                        Button {
                            settingsStore.settings.sampler = sampler
                        } label: {
                            if sampler == s.sampler { Label(sampler.displayName, systemImage: "checkmark") } else { Text(sampler.displayName) }
                        }
                    }
                } label: { MenuValueLabel(text: s.sampler.displayName) }
            }
            CompactRow(title: "Seed", topic: .seed) {
                HStack(spacing: 6) {
                    TextField("-1", text: $seedText)
                        .keyboardType(.numbersAndPunctuation)
                        .font(.system(size: 14).monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .frame(width: 110, height: 30)
                        .padding(.horizontal, 8)
                        .background(Capsule().fill(Theme.fillStrong))
                        .onChange(of: seedText) { _, _ in commitSeed() }
                    Button {
                        let v = Int(UInt32.random(in: 0...UInt32.max))
                        settingsStore.settings.seed = v
                        seedText = String(v)
                    } label: {
                        Image(systemName: "dice").font(.system(size: 14)).frame(width: 30, height: 30)
                            .background(Circle().fill(Theme.fillStrong))
                    }
                    .buttonStyle(.plain)
                    Button {
                        settingsStore.settings.seed = -1
                        seedText = "-1"
                    } label: {
                        Image(systemName: "shuffle").font(.system(size: 13)).frame(width: 30, height: 30)
                            .background(Circle().fill(Theme.fillStrong))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Random seed")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                CompactRow(title: "Negative prompt", topic: .negativePrompt) { EmptyView() }
                TextField("e.g. blurry, low quality", text: $settingsStore.settings.negativePrompt, axis: .vertical)
                    .lineLimit(1...4)
                    .font(.system(size: 14))
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.fillStrong))
            }
            .padding(.bottom, 4)
            CompactRow(title: "Safe mode", topic: .safeMode) {
                Toggle("Safe mode", isOn: $settingsStore.settings.safeMode).labelsHidden()
            }
        }
    }

    @ViewBuilder
    private var imageSection: some View {
        let s = settingsStore.settings
        CollapsibleSection(title: "Image", systemImage: "aspectratio", open: $openImage) {
            CompactRow(title: "Size", topic: .size) { AspectChipView() }
            if models.activeEngine == .coreML {
                CompactRow(title: "Photos for Core ML", topic: .size) {
                    Picker("Photos for Core ML", selection: $settingsStore.settings.coreMLPhotoPad) {
                        Text("Fit").tag(true)
                        Text("Crop").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 120)
                }
            }
            CompactRow(title: "Images", topic: .imageCount) {
                Text("\(s.batchSize) · set with the Images chip").font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
            CompactSlider(title: app.maskImage == nil ? "Strength" : "Area strength",
                          topic: app.maskImage == nil ? .strength : .inpaintStrength,
                          value: $settingsStore.settings.strength, range: 0...1, step: 0.01,
                          valueText: "\(Int((s.strength * 100).rounded()))%")
            Text("Edit Picture runs \(GenerationSettings.stepsRun(steps: s.steps, strength: s.strength)) of \(s.steps) steps.")
                .font(Theme.caption).foregroundStyle(Theme.textTertiary)
            if models.activeEngine == .mlx {
                CompactRow(title: "Fast decode", topic: nil) {
                    Toggle("Fast decode", isOn: $settingsStore.settings.fastDecode).labelsHidden()
                }
                Text("Fast decode (slightly lower quality): the final image uses the tiny decoder, which is much quicker than the full one. Live previews always use it.")
                    .font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            CompactRow(title: "Live preview", topic: .livePreview) {
                Menu {
                    ForEach(PreviewFrequency.choices, id: \.self) { every in
                        Button(PreviewFrequency.label(every)) { settingsStore.settings.previewEvery = every }
                    }
                } label: { MenuValueLabel(text: PreviewFrequency.label(s.previewEvery)) }
            }
        }
    }

    @ViewBuilder
    private var qualitySection: some View {
        let s = settingsStore.settings
        let mlx = models.activeEngine == .mlx
        CollapsibleSection(title: "Quality extras", systemImage: "wand.and.stars", open: $openQuality) {
            CompactRow(title: "CLIP skip", topic: .clipSkip) {
                Picker("CLIP skip", selection: $settingsStore.settings.clipSkip) {
                    Text("1").tag(1)
                    Text("2").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 96)
                .disabled(!mlx)
            }
            let xlModel = models.selectedModel?.isSDXL == true
            CompactRow(title: "Hi-res fix", topic: .hiresFix) {
                Toggle("Hi-res fix", isOn: $settingsStore.settings.hiresFix).labelsHidden().disabled(!mlx || xlModel)
            }
            if xlModel {
                Text("Hi-res fix is off for SDXL: it already makes high-resolution images. SDXL always uses CLIP skip 2 (the standard for SDXL).")
                    .font(Theme.caption).foregroundStyle(Theme.textTertiary)
            }
            if s.hiresFix && mlx && !xlModel {
                CompactSlider(title: "Hi-res steps", topic: .hiresSteps, value: hiresStepsBinding, range: 5...40, step: 1,
                              valueText: "\(s.hiresSteps)")
                CompactSlider(title: "Hi-res strength", topic: .hiresStrength, value: $settingsStore.settings.hiresStrength,
                              range: 0.2...0.8, step: 0.05, valueText: "\(Int((s.hiresStrength * 100).rounded()))%")
            }
            CompactRow(title: "Tiled VAE", topic: .tiledVAE) {
                if xlModel {
                    // SDXL always decodes in tiles sized from free memory (512, 256 or 128 px).
                    Text("Auto").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.textSecondary)
                } else {
                    Toggle("Tiled VAE", isOn: $settingsStore.settings.tiledVAE).labelsHidden()
                }
            }
            if !mlx {
                Text("CLIP skip, hi-res fix, Paint area and Extend need an MLX model.")
                    .font(Theme.caption).foregroundStyle(Theme.textTertiary)
            }
        }
    }

    @ViewBuilder
    private var presetsSection: some View {
        CollapsibleSection(title: "Presets", systemImage: "bookmark", open: $openPresets) {
            PresetsSection()
        }
    }

    @ViewBuilder
    private var performanceSection: some View {
        let s = settingsStore.settings
        CollapsibleSection(title: "Performance", systemImage: "speedometer", open: $openPerformance) {
            let together = GenerationController.maxParallel(kind: models.activeEngine, width: s.width, height: s.height)
            CompactRow(title: "Same-time batches", topic: .parallel) {
                Toggle("Generate at the same time", isOn: $settingsStore.settings.parallelBatch).labelsHidden()
            }
            Text(together >= 4 ? "Up to 4 at once right now. Usually not faster; uses much more memory."
                 : "Up to \(together) at once right now with this model and size. Usually not faster; uses much more memory.")
                .font(Theme.caption).foregroundStyle(Theme.textTertiary)
            CompactRow(title: "Keep model in memory", topic: .keepInMemory) {
                Toggle("Keep model in memory", isOn: $settingsStore.settings.keepModelInMemory)
                    .labelsHidden()
                    .onChange(of: settingsStore.settings.keepModelInMemory) { _, keep in
                        if !keep { generator.unloadModel() }
                    }
            }
            CompactRow(title: "Core ML runs on", topic: .computeUnits) {
                Menu {
                    ForEach(CoreMLCompute.allCases) { choice in
                        Button(choice.displayName) { settingsStore.settings.coreMLCompute = choice }
                    }
                } label: { MenuValueLabel(text: s.coreMLCompute.displayName) }
            }
            CompactRow(title: "Prefer Core ML", topic: .preferCoreML) {
                Toggle("Prefer Core ML", isOn: $settingsStore.settings.preferCoreML).labelsHidden()
            }
            if let model = models.selectedModel, model.engine == .coreML {
                CompactRow(title: "Where it runs", topic: .computeUnits) {
                    AppTextButton(title: checkingCompute ? "Checking…" : "Check") { checkCompute(model) }
                        .disabled(checkingCompute || generator.isGenerating)
                }
                if let report = computeReport {
                    Text(report).font(Theme.caption).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                }
            }
            CompactRow(title: "LoRA weight", topic: .loraWeight) {
                AppTextButton(title: "Open LoRAs") { app.showLoRASheet = true }
            }
        }
    }

    @ViewBuilder
    private var storageSection: some View {
        CollapsibleSection(title: "Storage", systemImage: "internaldrive", open: $openStorage) {
            CompactRow(title: "Models & LoRAs", topic: nil) {
                Text(storageText).font(.system(size: 14).monospacedDigit()).foregroundStyle(Theme.textSecondary)
            }
            CompactRow(title: "Memory available to app", topic: nil) {
                Text(memoryText).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.trailing)
            }
            CompactRow(title: "Temporary files", topic: nil) {
                AppTextButton(title: "Clear cache", role: .destructive) { confirmClear = true }
            }
        }
        .task(id: openStorage) { if openStorage { await refreshStorage() } }
        .confirmationDialog("Clear temporary files?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear cache", role: .destructive) {
                Task {
                    let freed = await models.clearCache()
                    app.showToast("Freed \(AppPaths.formatBytes(freed))")
                    await refreshStorage()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your models and images stay.")
        }
    }

    @ViewBuilder
    private var aboutSection: some View {
        CollapsibleSection(title: "About", systemImage: "info.circle", open: $openAbout) {
            CompactRow(title: AppInfo.fullName, topic: nil) {
                Text(AppInfo.version).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.textSecondary)
            }
            Text("Everything runs on this iPhone. No prompts or images ever leave it.")
                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .padding(.bottom, 4)
        }
        .onAppear { seedText = String(settingsStore.settings.seed) }
    }


    @ViewBuilder
    private var sizeControl: some View {
        let s = settingsStore.settings
        if let locked = models.activeLockedSize {
            HStack(spacing: 5) {
                Image(systemName: "lock").font(.system(size: 11))
                Text("\(locked.width)×\(locked.height)").font(.system(size: 14, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(Theme.textSecondary)
        } else {
            Menu {
                Section("Sizes") {
                    ForEach(SizePreset.all) { p in sizeButton(p.width, p.height, p.label) }
                }
                Section("Aspect ratios") {
                    ForEach(AspectRatio.allCases) { r in
                        sizeButton(r.size.width, r.size.height, "\(r.rawValue)  ·  \(r.size.width)×\(r.size.height)")
                    }
                }
            } label: { MenuValueLabel(text: "\(s.width)×\(s.height)", shape: (s.width, s.height)) }
        }
    }

    private func sizeButton(_ w: Int, _ h: Int, _ label: String) -> some View {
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

    private func commitSeed() {
        let trimmed = seedText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let value = Int(trimmed) else { return }
        let clamped = max(-1, min(Int(UInt32.max), value))
        if settingsStore.settings.seed != clamped { settingsStore.settings.seed = clamped }
    }

    private func checkCompute(_ model: ImportedModel) {
        checkingCompute = true
        computeReport = nil
        let url = model.url
        let compute = settingsStore.settings.coreMLCompute
        Task {
            computeReport = await ComputePlanCheck.run(modelFolder: url, compute: compute)
            checkingCompute = false
        }
    }

    private var memoryText: String {
        MemoryInfo.summary
    }

    private func refreshStorage() async {
        storageText = AppPaths.formatBytes(await models.storageUsed())
    }
}
