import SwiftUI
import os

/// Bottom sheet with Basic | Advanced tabs (Machine settings are at the end of Advanced).
struct SettingsSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case basic = "Basic"
        case advanced = "Advanced"
        var id: String { rawValue }
    }

    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController
    @Environment(\.dismiss) private var dismiss

    @State private var tab: Tab = .basic

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $tab) {
                    ForEach(Tab.allCases) { t in
                        Text(t.rawValue).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

                Form {
                    if tab == .basic {
                        BasicSettingsSection()
                    } else {
                        AdvancedSettingsSection()
                        MachineSettingsSection()
                    }
                }
                .scrollContentBackground(.hidden)
            }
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
        }
        .onAppear {
            settingsStore.ensureSamplerSupported(by: models.activeEngine)
        }
    }
}

// MARK: - Basic

struct BasicSettingsSection: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    private var stepsBinding: Binding<Double> {
        Binding(get: { Double(settingsStore.settings.steps) },
                set: { settingsStore.settings.steps = Int($0.rounded()) })
    }

    var body: some View {
        Section {
            SliderRow(title: "Steps", value: stepsBinding, range: 1...50, step: 1,
                      valueText: "\(settingsStore.settings.steps)")
            SliderRow(title: "CFG scale", value: $settingsStore.settings.cfgScale, range: 1...20, step: 0.5,
                      valueText: GenerationController.format(settingsStore.settings.cfgScale))
            if app.mode == .edit {
                SliderRow(title: "Strength", value: $settingsStore.settings.strength, range: 0...1, step: 0.01,
                          valueText: "\(Int((settingsStore.settings.strength * 100).rounded()))%",
                          footnote: "Will run \(GenerationSettings.stepsRun(steps: settingsStore.settings.steps, strength: settingsStore.settings.strength)) of \(settingsStore.settings.steps) steps · 100% ignores the photo.\nDescribe the whole result you want, not the change.")
            }
        } header: {
            Text("Generation")
        }

        Section {
            SizePicker()
        } header: {
            Text("Size")
        }

        Section {
            Picker("Sampler", selection: $settingsStore.settings.sampler) {
                ForEach(models.activeEngine.supportedSamplers) { sampler in
                    Text(sampler.displayName).tag(sampler)
                }
            }
            Picker("Batch size", selection: $settingsStore.settings.batchSize) {
                Text("1").tag(1)
                Text("2").tag(2)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Sampler & batch")
        } footer: {
            Text("Showing samplers for \(models.activeEngine.displayName). Batch 2 makes two images one after another.")
        }
    }
}

struct SizePicker: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        if let locked = models.activeLockedSize {
            HStack(spacing: 10) {
                Image(systemName: "lock")
                Text("\(locked.width)×\(locked.height)")
                    .font(.body.monospacedDigit())
            }
            Text("This model only supports \(locked.width)×\(locked.height). Core ML models are built for one size.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            presetGrid
        }
    }

    @ViewBuilder
    private var presetGrid: some View {
        let columns = [GridItem(.adaptive(minimum: 92), spacing: 8)]
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(SizePreset.all) { preset in
                let selected = settingsStore.settings.width == preset.width &&
                    settingsStore.settings.height == preset.height
                Button {
                    withAnimation(appSpring) {
                        settingsStore.settings.width = preset.width
                        settingsStore.settings.height = preset.height
                    }
                } label: {
                    Text(preset.label)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(selected ? Color.black : Color.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)

        let isPreset = SizePreset.all.contains { $0.width == settingsStore.settings.width && $0.height == settingsStore.settings.height }
        if !isPreset {
            Text("Current: \(settingsStore.settings.width)×\(settingsStore.settings.height) (from the aspect ratio chip)")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Advanced

struct AdvancedSettingsSection: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @State private var seedText: String = ""

    var body: some View {
        Section {
            TextField("Things to avoid (e.g. blurry, low quality)",
                      text: $settingsStore.settings.negativePrompt, axis: .vertical)
                .lineLimit(2...5)
        } header: {
            Text("Negative prompt")
        }

        Section {
            HStack(spacing: 10) {
                TextField("-1 = random", text: $seedText)
                    .keyboardType(.numbersAndPunctuation)
                    .font(.body.monospacedDigit())
                    .onSubmit { commitSeed() }
                    .onChange(of: seedText) { _, _ in commitSeed() }
                Button {
                    let value = Int(UInt32.random(in: 0...UInt32.max))
                    settingsStore.settings.seed = value
                    seedText = String(value)
                } label: {
                    Image(systemName: "dice")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Pick a random seed")
                Button("Random") {
                    settingsStore.settings.seed = -1
                    seedText = "-1"
                }
                .buttonStyle(.bordered)
            }
        } header: {
            Text("Seed")
        } footer: {
            Text(settingsStore.settings.seed < 0 ? "A new random seed is used for every image." :
                    "The same seed + prompt + settings gives the same image.")
        }
        .onAppear { seedText = String(settingsStore.settings.seed) }

        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("CLIP skip")
                    Spacer()
                    Picker("CLIP skip", selection: $settingsStore.settings.clipSkip) {
                        Text("1").tag(1)
                        Text("2").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 120)
                    .labelsHidden()
                }
                Text("2 ignores the text encoder's last layer; many anime and stylised models look better with 2.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(models.activeEngine == .coreML)
            Toggle("Tiled VAE decoding", isOn: $settingsStore.settings.tiledVAE)
            Toggle("Hi-res fix", isOn: $settingsStore.settings.hiresFix)
                .disabled(models.activeEngine != .mlx)
            if settingsStore.settings.hiresFix && models.activeEngine == .mlx {
                SliderRow(title: "Hi-res steps", value: hiresStepsBinding, range: 5...40, step: 1,
                          valueText: "\(settingsStore.settings.hiresSteps)")
                SliderRow(title: "Hi-res strength", value: $settingsStore.settings.hiresStrength, range: 0.2...0.8, step: 0.05,
                          valueText: "\(Int((settingsStore.settings.hiresStrength * 100).rounded()))%",
                          footnote: "Runs \(GenerationSettings.stepsRun(steps: settingsStore.settings.hiresSteps, strength: settingsStore.settings.hiresStrength)) extra steps at 1.5× size (\(hiresSizeText)).")
            }
        } header: {
            Text("Quality")
        } footer: {
            Text("CLIP skip, hi-res fix and painted-area edits work with MLX models only. Tiled VAE decodes big images in pieces to save memory (hi-res fix always uses it). Hi-res fix is skipped for painted-area edits.")
        }
    }

    private var hiresStepsBinding: Binding<Double> {
        Binding(get: { Double(settingsStore.settings.hiresSteps) },
                set: { settingsStore.settings.hiresSteps = Int($0.rounded()) })
    }

    private var hiresSizeText: String {
        let s = settingsStore.settings
        let w = max(64, Int((Double(s.width) * 1.5 / 64).rounded()) * 64)
        let h = max(64, Int((Double(s.height) * 1.5 / 64).rounded()) * 64)
        return "\(w)×\(h)"
    }

    private func commitSeed() {
        let trimmed = seedText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return }
        if let value = Int(trimmed) {
            let clamped = max(-1, min(Int(UInt32.max), value))
            if settingsStore.settings.seed != clamped {
                settingsStore.settings.seed = clamped
            }
        }
    }
}

// MARK: - Machine

struct MachineSettingsSection: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController

    @State private var storageText: String = "Calculating…"
    @State private var confirmClear = false
    @State private var clearing = false
    @State private var checkingCompute = false
    @State private var computeReport: String?

    var body: some View {
        Section {
            Toggle("Keep model in memory", isOn: $settingsStore.settings.keepModelInMemory)
                .onChange(of: settingsStore.settings.keepModelInMemory) { _, keep in
                    if !keep { generator.unloadModel() }
                }
            Picker("Live preview", selection: $settingsStore.settings.previewEvery) {
                ForEach(PreviewFrequency.choices, id: \.self) { every in
                    Text(PreviewFrequency.label(every)).tag(every)
                }
            }
            Picker("Core ML runs on", selection: $settingsStore.settings.coreMLCompute) {
                ForEach(CoreMLCompute.allCases) { choice in
                    Text(choice.displayName).tag(choice)
                }
            }
            if let model = models.selectedModel, model.engine == .coreML {
                Button {
                    checkCompute(model)
                } label: {
                    if checkingCompute {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Checking… (can take a minute)")
                        }
                    } else {
                        Text("Check where the model runs")
                    }
                }
                .disabled(checkingCompute || generator.isGenerating)
                if let report = computeReport {
                    Text(report)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Toggle("Prefer Core ML when available", isOn: $settingsStore.settings.preferCoreML)
            LabeledContent("Models & LoRAs", value: storageText)
            LabeledContent("Memory available to app", value: memoryText)
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                if clearing {
                    ProgressView()
                } else {
                    Text("Clear cache")
                }
            }
        } header: {
            Text("Machine")
        } footer: {
            Text("Keep model in memory: loads the model once and reuses it (much faster; uses about 1.5–3 GB). Off: loads each part only while needed, which saves memory but reloads every time.\n\nLive previews are made directly from the sampling data, not by the image decoder, so they barely affect speed. Use CPU + Neural Engine for split_einsum models.\n\nClear cache removes temporary files only. Your models and images stay.")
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

    private var memoryText: String {
        // os_proc_available_memory() is iOS 13+. Higher with the increased-memory entitlement.
        let bytes = Int64(os_proc_available_memory())
        return bytes > 0 ? AppPaths.formatBytes(bytes) : "Unknown"
    }

    private func refreshStorage() async {
        let bytes = await models.storageUsed()
        storageText = AppPaths.formatBytes(bytes)
    }
}

// MARK: - Shared row

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let valueText: String
    var footnote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
                .tint(.white)
            if let footnote = footnote {
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
