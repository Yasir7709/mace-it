import SwiftUI
import UIKit

// MARK: - Advanced

/// Accordion cards (only Generation open at first), then GENERAL with Safe mode.
struct AdvancedSettings: View {
    @State private var openGeneration = true
    @State private var openImage = false
    @State private var openQuality = false
    @State private var openPresets = false
    @State private var openPerformance = false
    @State private var openStorage = false
    @State private var openAbout = false
    @State private var openChat = false
    @State private var openModels = false
    @State private var openEngine = false
    @State private var openServers = false

    var body: some View {
        CollapsibleSection(title: "Generation", systemImage: "sparkles", open: $openGeneration) {
            GenerationSettingsContent()
        }
        CollapsibleSection(title: "Image", systemImage: "aspectratio", open: $openImage) {
            ImageAdvancedContent()
        }
        CollapsibleSection(title: "Quality extras", systemImage: "wand.and.stars", open: $openQuality) {
            QualityExtrasContent()
        }
        CollapsibleSection(title: "Presets", systemImage: "bookmark", open: $openPresets) {
            PresetsSection()
                .padding(.vertical, 4)
        }
        CollapsibleSection(title: "Performance", systemImage: "speedometer", open: $openPerformance) {
            PerformanceContent()
        }
        CollapsibleSection(title: "Storage", systemImage: "internaldrive", open: $openStorage) {
            StorageContent()
        }
        CollapsibleSection(title: "Engine", systemImage: "desktopcomputer", open: $openEngine) {
            EngineSettingsCard()
                .padding(.vertical, 6)
        }
        CollapsibleSection(title: "Servers", systemImage: "cloud", open: $openServers) {
            ServersCard()
                .padding(.vertical, 6)
            ServerHiresCard()
                .padding(.vertical, 6)
            GlobalVideoSettingsCard()
                .padding(.vertical, 6)
        }
        CollapsibleSection(title: "Models", systemImage: "key", open: $openModels) {
            ModelAccountsContent()
        }
        CollapsibleSection(title: "Chat", systemImage: "bubble.left.and.text.bubble.right", open: $openChat) {
            ChatSettingsContent()
        }
        CollapsibleSection(title: "About", systemImage: "info.circle", open: $openAbout) {
            AboutContent()
        }
        AppFixRow()
        SettingsSectionTitle(text: "General")
        GeneralSettingsCard(showHiresFix: false)
    }
}

// MARK: Generation

struct GenerationSettingsContent: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    private var stepsBinding: Binding<Double> {
        Binding(get: { Double(settingsStore.settings.steps) },
                set: { (v: Double) in settingsStore.settings.steps = Int(v.rounded()) })
    }

    var body: some View {
        let s = settingsStore.settings
        CompactSlider(title: "Steps", topic: .steps, value: stepsBinding, range: 1...50, step: 1, valueText: "\(s.steps)")
        SpeedPresetHint()
        CompactSlider(title: "CFG", topic: .cfg, value: $settingsStore.settings.cfgScale, range: 1...20, step: 0.5,
                      valueText: GenerationController.format(s.cfgScale))
        SettingsHairline()
        CompactRow(title: "Sampler", topic: .sampler) {
            SamplerMenu()
        }
        SettingsHairline()
        SeedRow()
        RecommendedAdviceButtons()
        SettingsHairline()
        PositivePromptRow()
        AutoImproveRow()
        AutoQualityTagsRow()
        SettingsHairline()
        NegativePromptRow()
    }
}

struct SamplerMenu: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        let current: Sampler = settingsStore.settings.sampler
        let items: [ThemedMenuItem] = models.activeEngine.supportedSamplers.map { (sampler: Sampler) -> ThemedMenuItem in
            ThemedMenuItem(title: sampler.displayName, selected: sampler == current,
                           action: { settingsStore.settings.sampler = sampler })
        }
        ThemedMenu(items: items, title: "Sampler", width: 240) {
            ThemedMenuLabel(text: current.displayName)
        }
    }
}

/// Seed: "Random" chip; when off, the number with copy and dice buttons.
struct SeedRow: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var app: AppState
    @State private var seedText = ""

    private var isRandom: Bool { settingsStore.settings.seed < 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CompactRow(title: "Seed", topic: .seed) {
                RandomChip(on: isRandom) { setRandom(!isRandom) }
            }
            if !isRandom {
                HStack(spacing: 8) {
                    TextField("Seed", text: $seedText)
                        .keyboardType(.numberPad)
                        .font(.system(size: 15).monospacedDigit())
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                        .onChange(of: seedText) { (_: String, _: String) in commitSeed() }
                    SeedIconButton(systemImage: "doc.on.doc", label: "Copy seed") { copySeed() }
                    SeedIconButton(systemImage: "dice", label: "New random seed") { rollSeed() }
                }
                .padding(.bottom, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onAppear { syncText() }
        .onChange(of: settingsStore.settings.seed) { (_: Int, _: Int) in syncText() }
    }

    private func syncText() {
        let s = settingsStore.settings.seed
        if s >= 0 && seedText != String(s) { seedText = String(s) }
    }

    private func setRandom(_ random: Bool) {
        Haptics.light()
        withAnimation(appSpring) {
            if random {
                settingsStore.settings.seed = -1
            } else {
                let v = Int(UInt32.random(in: 0...UInt32.max))
                settingsStore.settings.seed = v
                seedText = String(v)
            }
        }
    }

    private func rollSeed() {
        Haptics.light()
        let v = Int(UInt32.random(in: 0...UInt32.max))
        settingsStore.settings.seed = v
        seedText = String(v)
    }

    private func copySeed() {
        UIPasteboard.general.string = seedText
        Haptics.light()
        app.showToast("Seed copied")
    }

    private func commitSeed() {
        let trimmed = seedText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let value = Int(trimmed) else { return }
        let clamped = max(0, min(Int(UInt32.max), value))
        if settingsStore.settings.seed != clamped { settingsStore.settings.seed = clamped }
    }
}

struct RandomChip: View {
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "shuffle").font(.system(size: 11, weight: .semibold))
                Text("Random").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(on ? Color.white : Theme.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background {
                if on {
                    Capsule().fill(Theme.accentGradient).opacity(0.8)
                } else {
                    Capsule().fill(Color.white.opacity(0.08))
                }
            }
            .overlay(Capsule().stroke(SettingsStyle.border, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(on ? "Random seed on" : "Random seed off")
    }
}

struct SeedIconButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}

/// Two-line preview with a fade, and an Edit button that opens a full editor.
struct NegativePromptRow: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var editing = false

    var body: some View {
        let text: String = settingsStore.settings.negativePrompt
        VStack(alignment: .leading, spacing: 6) {
            CompactRow(title: "Negative prompt", topic: .negativePrompt) {
                Button("Edit") { editing = true }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .buttonStyle(.plain)
            }
            NegativePreviewText(text: text)
                .onTapGesture { editing = true }
                .padding(.bottom, 10)
        }
        .sheet(isPresented: $editing) {
            NegativePromptEditor(text: $settingsStore.settings.negativePrompt)
                .settingsSheetStyle()
                .presentationDetents([.large])
        }
    }
}

struct NegativePreviewText: View {
    let text: String
    var placeholder: String = "None · tap Edit to add words to avoid"

    var body: some View {
        Text(text.isEmpty ? placeholder : text)
            .font(.system(size: 13))
            .foregroundStyle(text.isEmpty ? Theme.textTertiary : Theme.textSecondary)
            .lineLimit(2)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottomTrailing) {
                if text.count > 70 {
                    LinearGradient(colors: [SettingsStyle.surface.opacity(0), SettingsStyle.surface],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 70, height: 17)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Full-height editor with one-tap starting points.
struct NegativePromptEditor: View {
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss

    static let realistic: String = "blurry, low quality, worst quality, jpeg artifacts, deformed, bad anatomy, extra fingers, mutated hands, watermark, text, signature"
    static let anime: String = "lowres, bad anatomy, bad hands, missing fingers, extra digits, worst quality, low quality, jpeg artifacts, signature, watermark, username, blurry"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeader(title: "Negative prompt") { dismiss() }
            Text("Words for things you don't want in the image.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 16)
            TextEditor(text: $text)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(10)
                .modifier(SettingsCardChrome())
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    NegativeChip(title: "Realistic default") { text = NegativePromptEditor.realistic }
                    NegativeChip(title: "Anime default") { text = NegativePromptEditor.anime }
                    NegativeChip(title: "Clear") { text = "" }
                }
                .padding(.horizontal, 16)
            }
            Button {
                dismiss()
            } label: {
                Text("Done")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Capsule().fill(Theme.accentGradient))
            }
            .buttonStyle(PressableStyle())
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }
}

struct NegativeChip: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .overlay(Capsule().stroke(SettingsStyle.border, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
    }
}

// MARK: Image

struct ImageAdvancedContent: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        let s = settingsStore.settings
        CompactRow(title: "Size", topic: .size) { AspectChipView() }
        if models.activeEngine == .coreML {
            SettingsHairline()
            CompactRow(title: "Photos for Core ML", topic: .size) {
                ThemedSegmented(options: [(title: "Fit", value: true), (title: "Crop", value: false)],
                                selection: $settingsStore.settings.coreMLPhotoPad, width: 120)
            }
        }
        SettingsHairline()
        CompactSlider(title: app.maskImage == nil ? "Strength" : "Area strength",
                      topic: app.maskImage == nil ? .strength : .inpaintStrength,
                      value: $settingsStore.settings.strength, range: 0...1, step: 0.01,
                      valueText: "\(Int((s.strength * 100).rounded()))%")
        SettingsNote(text: "Edit Picture runs \(GenerationSettings.stepsRun(steps: s.steps, strength: s.strength)) of \(s.steps) steps.")
        if models.activeEngine == .mlx {
            SettingsHairline()
            CompactRow(title: "Fast decode", topic: nil) {
                Toggle("Fast decode", isOn: $settingsStore.settings.fastDecode).labelsHidden()
            }
            SettingsNote(text: "Slightly lower quality: the final image uses the tiny decoder, which is much quicker. Live previews always use it.")
        }
        SettingsHairline()
        CompactRow(title: "Live preview", topic: .livePreview) {
            ThemedMenu(items: PreviewFrequency.choices.map { (every: Int) -> ThemedMenuItem in
                ThemedMenuItem(title: PreviewFrequency.label(every), selected: every == s.previewEvery,
                               action: { settingsStore.settings.previewEvery = every })
            }, title: "Live preview", width: 230) {
                ThemedMenuLabel(text: PreviewFrequency.label(s.previewEvery))
            }
        }
    }
}

// MARK: Quality extras

struct QualityExtrasContent: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore

    private var hiresStepsBinding: Binding<Double> {
        Binding(get: { Double(settingsStore.settings.hiresSteps) },
                set: { (v: Double) in settingsStore.settings.hiresSteps = Int(v.rounded()) })
    }

    var body: some View {
        let s = settingsStore.settings
        let mlx: Bool = models.activeEngine == .mlx
        let xlModel: Bool = models.selectedModel?.isSDXL == true
        CompactRow(title: "CLIP skip", topic: .clipSkip) {
            ThemedSegmented(options: [(title: "1", value: 1), (title: "2", value: 2)],
                            selection: $settingsStore.settings.clipSkip, width: 96)
                .disabled(!mlx)
                .opacity(mlx ? 1 : 0.5)
        }
        SettingsHairline()
        CompactRow(title: "Hi-res fix", topic: .hiresFix) {
            Toggle("Hi-res fix", isOn: $settingsStore.settings.hiresFix).labelsHidden().disabled(!mlx || xlModel)
        }
        if xlModel {
            SettingsNote(text: "Hi-res fix is off for SDXL: it already makes high-resolution images. SDXL always uses CLIP skip 2.")
        }
        if s.hiresFix && mlx && !xlModel {
            CompactSlider(title: "Hi-res steps", topic: .hiresSteps, value: hiresStepsBinding, range: 5...40, step: 1,
                          valueText: "\(s.hiresSteps)")
            CompactSlider(title: "Hi-res str.", topic: .hiresStrength, value: $settingsStore.settings.hiresStrength,
                          range: 0.2...0.8, step: 0.05, valueText: "\(Int((s.hiresStrength * 100).rounded()))%")
        }
        SettingsHairline()
        CompactRow(title: "Tiled VAE", topic: .tiledVAE) {
            if xlModel {
                // SDXL always decodes in tiles sized from free memory.
                Text("Auto").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.textSecondary)
            } else {
                Toggle("Tiled VAE", isOn: $settingsStore.settings.tiledVAE).labelsHidden()
            }
        }
        if !mlx {
            SettingsNote(text: "CLIP skip, hi-res fix, Paint area and Extend need an MLX model.")
        }
    }
}

// MARK: Performance

struct PerformanceContent: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @EnvironmentObject private var generator: GenerationController
    @State private var checkingCompute = false
    @State private var computeReport: String?

    var body: some View {
        let s = settingsStore.settings
        let together: Int = GenerationController.maxParallel(kind: models.activeEngine, width: s.width, height: s.height)
        CompactRow(title: "Same-time batches", topic: .parallel) {
            Toggle("Generate at the same time", isOn: $settingsStore.settings.parallelBatch).labelsHidden()
        }
        SettingsNote(text: together >= 4 ? "Up to 4 at once right now. Usually not faster; uses much more memory."
                     : "Up to \(together) at once right now with this model and size. Usually not faster; uses much more memory.")
        SettingsHairline()
        CompactRow(title: "Keep model in memory", topic: .keepInMemory) {
            Toggle("Keep model in memory", isOn: $settingsStore.settings.keepModelInMemory)
                .labelsHidden()
                .onChange(of: settingsStore.settings.keepModelInMemory) { (_: Bool, keep: Bool) in
                    if !keep { generator.unloadModel() }
                }
        }
        SettingsHairline()
        CompactRow(title: "Core ML runs on", topic: .computeUnits) {
            ThemedMenu(items: CoreMLCompute.allCases.map { (choice: CoreMLCompute) -> ThemedMenuItem in
                ThemedMenuItem(title: choice.displayName, selected: choice == s.coreMLCompute,
                               action: { settingsStore.settings.coreMLCompute = choice })
            }, title: "Core ML runs on", width: 260) {
                ThemedMenuLabel(text: s.coreMLCompute.displayName)
            }
        }
        SettingsHairline()
        CompactRow(title: "Prefer Core ML", topic: .preferCoreML) {
            Toggle("Prefer Core ML", isOn: $settingsStore.settings.preferCoreML).labelsHidden()
        }
        computeCheck
        SettingsHairline()
        CompactRow(title: "LoRA weight", topic: .loraWeight) {
            AppTextButton(title: "Open LoRAs") { app.showLoRASheet = true }
        }
    }

    @ViewBuilder
    private var computeCheck: some View {
        if let model = models.selectedModel, model.engine == .coreML {
            SettingsHairline()
            CompactRow(title: "Where it runs", topic: .computeUnits) {
                AppTextButton(title: checkingCompute ? "Checking…" : "Check") { checkCompute(model) }
                    .disabled(checkingCompute || generator.isGenerating)
            }
            if let report = computeReport {
                Text(report).font(Theme.caption).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                    .padding(.bottom, 8)
            }
        }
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
}

// MARK: Storage & About

struct StorageContent: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var models: ModelStore
    @State private var storageText = "…"

    var body: some View {
        CompactRow(title: "Models & LoRAs", topic: nil) {
            Text(storageText).font(.system(size: 14).monospacedDigit()).foregroundStyle(Theme.textSecondary)
        }
        SettingsHairline()
        CompactRow(title: "Memory for app", topic: nil) {
            Text(MemoryInfo.summary).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.trailing)
        }
        SettingsHairline()
        CompactRow(title: "Temporary files", topic: nil) {
            AppTextButton(title: "Clear cache", role: .destructive) { askClear() }
        }
        .task { await refreshStorage() }
    }

    private func askClear() {
        PopupCenter.shared.confirm("Clear temporary files?", message: "Your models and images stay.",
                                   confirmTitle: "Clear cache") {
            Task {
                let freed = await models.clearCache()
                app.showToast("Freed \(AppPaths.formatBytes(freed))")
                await refreshStorage()
            }
        }
    }

    private func refreshStorage() async {
        storageText = AppPaths.formatBytes(await models.storageUsed())
    }
}

struct AboutContent: View {
    var body: some View {
        CompactRow(title: AppInfo.fullName, topic: nil) {
            Text(AppInfo.version).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.textSecondary)
        }
        SettingsNote(text: "Everything runs on this iPhone. No prompts or images ever leave it.",
                     color: Theme.textSecondary)
        SettingsHairline()
        ChatPromptTestRow()
    }
}

// MARK: Positive prompt

/// "Positive prompt (always added)": 2-line preview + Edit sheet with one-tap chips.
struct PositivePromptRow: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var editing = false

    var body: some View {
        let text: String = settingsStore.settings.positivePrompt
        VStack(alignment: .leading, spacing: 6) {
            CompactRow(title: "Positive prompt (always added)", topic: .positivePrompt) {
                Button("Edit") { editing = true }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .buttonStyle(.plain)
            }
            NegativePreviewText(text: text, placeholder: "None · tap Edit to add words to every picture")
                .onTapGesture { editing = true }
                .padding(.bottom, 10)
        }
        .sheet(isPresented: $editing) {
            PositivePromptEditor(text: $settingsStore.settings.positivePrompt)
                .settingsSheetStyle()
                .presentationDetents([.large])
        }
    }
}

struct PositivePromptEditor: View {
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss

    static let realistic: String = "realistic photo, natural skin texture, soft natural light, sharp focus, high detail"
    static let anime: String = "anime style, masterpiece, best quality, clean lineart, vibrant colors"

    var body: some View {
        ThemedSheet(title: "Positive prompt", onClose: { dismiss() }) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Added to the end of every image prompt (Imagine and Chat pictures).")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                TextEditor(text: $text)
                    .font(.system(size: 15))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 160)
                    .modifier(SettingsCardChrome())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(PositivePromptEditor.choices, id: \.name) { (c: (name: String, words: String)) in
                            NegativeChip(title: c.name) { text = c.words }
                        }
                        NegativeChip(title: "Clear") { text = "" }
                    }
                }
                ThemedPillButton(title: "Done", style: .gradient) { dismiss() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }
}

// MARK: Chat

/// Settings › Advanced › Chat: how the chat model writes.
struct ChatSettingsContent: View {
    @ObservedObject private var store: ChatSettingsStore = ChatSettingsStore.shared

    private var temperature: Binding<Double> {
        Binding(get: { store.settings.temperature }, set: { (v: Double) in store.settings.temperature = v })
    }
    private var topP: Binding<Double> {
        Binding(get: { store.settings.topP }, set: { (v: Double) in store.settings.topP = v })
    }
    private var penalty: Binding<Double> {
        Binding(get: { store.settings.repetitionPenalty }, set: { (v: Double) in store.settings.repetitionPenalty = v })
    }
    private var context: Binding<Double> {
        Binding(get: { Double(store.settings.repetitionContext) },
                set: { (v: Double) in store.settings.repetitionContext = Int(v.rounded()) })
    }
    private var fast: Binding<Double> {
        Binding(get: { Double(store.settings.maxTokensFast) },
                set: { (v: Double) in store.settings.maxTokensFast = Int(v.rounded()) })
    }
    private var detailed: Binding<Double> {
        Binding(get: { Double(store.settings.maxTokensDetailed) },
                set: { (v: Double) in store.settings.maxTokensDetailed = Int(v.rounded()) })
    }
    private var loopStop: Binding<Double> {
        Binding(get: { Double(store.settings.repeatStopLimit) },
                set: { (v: Double) in store.settings.repeatStopLimit = Int(v.rounded()) })
    }

    var body: some View {
        let s = store.settings
        ChatModelPickers()
        SettingsHairline()
        AssistantTextRow(kind: .instructions)
        SettingsHairline()
        AssistantTextRow(kind: .memory)
        SettingsHairline()
        AssistantTextRow(kind: .helper)
        SettingsHairline()
        SettingsNote(text: "The settings below are for character chats. Assistant chats use temperature 0.6, top-p 0.9 and repetition 1.05.")
        CompactSlider(title: "Temperature", topic: .chatTemperature, value: temperature, range: 0.1...1.5, step: 0.05,
                      valueText: String(format: "%.2f", s.temperature))
        CompactSlider(title: "Top-p", topic: .chatTopP, value: topP, range: 0.5...1.0, step: 0.01,
                      valueText: String(format: "%.2f", s.topP))
        SettingsHairline()
        CompactSlider(title: "Repetition", topic: .chatRepetition, value: penalty, range: 1.0...1.5, step: 0.01,
                      valueText: String(format: "%.2f", s.repetitionPenalty))
        CompactSlider(title: "Over tokens", topic: .chatRepetition, value: context, range: 16...256, step: 8,
                      valueText: "\(s.repetitionContext)")
        SettingsHairline()
        CompactSlider(title: "Fast max", topic: .chatMaxTokens, value: fast, range: 30...80, step: 5,
                      valueText: "\(s.maxTokensFast)")
        CompactSlider(title: "Detailed max", topic: .chatMaxTokens, value: detailed, range: 60...160, step: 10,
                      valueText: "\(s.maxTokensDetailed)")
        SettingsHairline()
        CompactSlider(title: "Loop stop", topic: .chatLoopStop, value: loopStop, range: 4...30, step: 1,
                      valueText: "\(s.repeatStopLimit)×")
        HStack {
            Spacer()
            AppTextButton(title: "Chat defaults", systemImage: "arrow.counterclockwise") { store.reset() }
        }
        .padding(.vertical, 8)
    }
}

extension PositivePromptEditor {
    /// "Name = words" lines from the rules store (Settings › Advanced › app fix).
    static var choices: [(name: String, words: String)] {
        RulesStore.shared.text("imagine.styleChoices").components(separatedBy: "\n").compactMap { (line: String) -> (name: String, words: String)? in
            guard let eq = line.range(of: "=") else { return nil }
            let name = line[..<eq.lowerBound].trimmingCharacters(in: .whitespaces)
            let words = line[eq.upperBound...].trimmingCharacters(in: .whitespaces)
            return name.isEmpty || words.isEmpty ? nil : (name, words)
        }
    }
}
