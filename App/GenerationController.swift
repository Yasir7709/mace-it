import SwiftUI
import UIKit

/// One image being made (a batch of 2 has two jobs).
struct GenerationJob: Identifiable {
    enum State { case waiting, running, done, failed }

    let id = UUID()
    var index: Int
    var seed: UInt32
    var step: Int = 0
    var total: Int
    var preview: UIImage?
    var startedAt: Date?
    var state: State = .waiting
}

/// Runs generations. Engines do the heavy work on background threads;
/// this class lives on the main actor and only updates UI state.
@MainActor
final class GenerationController: ObservableObject {
    @Published private(set) var isGenerating: Bool = false
    @Published private(set) var jobs: [GenerationJob] = []
    @Published private(set) var activePrompt: String = ""
    @Published private(set) var activeInfo: String = ""
    @Published private(set) var activeWidth: Int = 512
    @Published private(set) var activeHeight: Int = 512
    @Published private(set) var statusText: String = ""
    @Published var errorMessage: String?
    /// Short messages for a toast (e.g. the prompt was cut at 77 tokens).
    @Published var notice: String?
    /// Background loading state of the selected model (shown next to the model chip).
    @Published private(set) var modelState: ModelLoadState = .idle

    private var engine: ImageGenerationEngine?
    private var engineKind: EngineKind?
    private var loadedModelPath: String?
    private var runTask: Task<Void, Never>?
    /// Models that already made an image this session (their first run is slower).
    private var warmedModels: Set<String> = []
    private var preloadTask: Task<Void, Never>?
    /// True while the current run includes a hi-res pass (for the card text).
    @Published private(set) var activeHires = false
    private var preloadedKey: String?

    var visibleJobs: [GenerationJob] {
        return jobs.filter { $0.state != .done }
    }

    func start(prompt: String,
               mode: GenerationMode,
               inputImage: UIImage?,
               mask: UIImage? = nil,
               settings: GenerationSettings,
               model: ImportedModel?,
               loras: [ImportedLoRA],
               gallery: GalleryStore) {
        guard !isGenerating else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        var s = settings
        s.clamp()
        let kind = model?.engine ?? .preview
        if !kind.supportedSamplers.contains(s.sampler), let first = kind.supportedSamplers.first {
            s.sampler = first
        }
        // Core ML models only work at the size they were built for (usually 512×512).
        if let locked = model?.lockedSize {
            s.width = locked.width
            s.height = locked.height
        }
        if let model = model, model.needsConversion {
            errorMessage = "“\(model.displayName)” needs to be converted for MLX once. Open Models and tap “Convert for MLX”."
            return
        }
        if mode == .edit, let model = model, !model.canEditPictures {
            errorMessage = "“\(model.displayName)” can't edit pictures because it has no VAEEncoder. Switch to Generate, or pick a model that includes VAEEncoder.mlmodelc."
            return
        }
        let baseSeed: UInt32 = s.seed < 0 ? UInt32.random(in: 0...UInt32.max) : UInt32(s.seed)
        let input: CGImage? = (mode == .edit) ? inputImage?.cgImage : nil
        // Painted area and hi-res fix are MLX features.
        let maskImage: CGImage? = (kind == .mlx && input != nil) ? mask?.cgImage : nil
        if mask != nil && input != nil && kind == .coreML {
            notice = "Painted areas need an MLX model, so the whole picture was edited."
        }
        if maskImage != nil && mode == .edit && settings.strength < 0.3 {
            notice = "Strength is low, so the painted area will barely change."
        }
        if kind == .mlx && s.hiresFix && maskImage == nil {
            activeHires = true
        } else {
            activeHires = false
        }
        let modelName = model?.displayName ?? "Preview"

        // LoRAs only apply to MLX models (Phase 4).
        let loraSelections: [LoRASelection] = (kind == .mlx)
            ? loras.map { LoRASelection(name: $0.name, fileURL: $0.url, weight: $0.weight) }
            : []

        jobs = (0..<s.batchSize).map { i in
            GenerationJob(index: i, seed: baseSeed &+ UInt32(i), total: s.steps)
        }
        activePrompt = text
        activeWidth = s.width
        activeHeight = s.height
        activeInfo = "\(modelName) · \(s.steps) steps · CFG \(GenerationController.format(s.cfgScale)) · \(s.sampler.displayName)"
        if !loraSelections.isEmpty { activeInfo += " · \(loraSelections.count) LoRA" + (loraSelections.count == 1 ? "" : "s") }
        if kind == .mlx && s.hiresFix && !(mode == .edit && mask != nil) { activeInfo += " · hi-res" }
        statusText = kind == .preview ? "Loading model…" : preparingText(kind: kind, modelPath: model?.url.path)
        errorMessage = nil
        isGenerating = true

        let descriptor: EngineModelDescriptor? = model.map { GenerationController.descriptor(for: $0, settings: s) }

        runTask = Task { [weak self] in
            guard let self = self else { return }
            await self.run(text: text, mode: mode, input: input, mask: maskImage, settings: s, kind: kind,
                           descriptor: descriptor, modelName: modelName,
                           loras: loraSelections, gallery: gallery)
        }
    }

    func stop() {
        engine?.cancel()
        runTask?.cancel()
        statusText = "Stopping…"
    }

    private func obtainEngine(kind: EngineKind, modelPath: String?) -> ImageGenerationEngine {
        if let existing = engine, engineKind == kind, loadedModelPath == modelPath {
            return existing
        }
        engine?.unload()
        let fresh = EngineFactory.makeEngine(for: kind)
        engine = fresh
        engineKind = kind
        loadedModelPath = modelPath
        return fresh
    }

    private func run(text: String, mode: GenerationMode, input: CGImage?, mask: CGImage?, settings s: GenerationSettings,
                     kind: EngineKind, descriptor: EngineModelDescriptor?, modelName: String,
                     loras: [LoRASelection], gallery: GalleryStore) async {
        let engine = obtainEngine(kind: kind, modelPath: descriptor?.url.path)
        // If the model is already in memory (kept, or preloaded in the background)
        // this returns almost instantly; otherwise it waits for the load.
        let loadStarted = Date()
        if kind != .preview { modelState = .loading(modelName) }
        do {
            try await engine.load(model: descriptor)
        } catch {
            errorMessage = error.localizedDescription
            modelState = .failed(error.localizedDescription)
            finish(unloadEngine: true)
            return
        }
        var loadSeconds: Double = Date().timeIntervalSince(loadStarted)
        if kind != .preview { modelState = .ready }
        if let d = descriptor, kind == .coreML { preloadedKey = CoreMLEngine.loadKey(d) }
        if let d = descriptor, kind == .mlx { preloadedKey = CoreMLEngine.loadKey(d) }

        let count = jobs.count
        for i in 0..<count {
            if Task.isCancelled { break }
            guard i < jobs.count else { break }
            jobs[i].state = .running
            let jobStarted = Date()
            jobs[i].startedAt = jobStarted
            statusText = preparingText(kind: kind, modelPath: descriptor?.url.path)
            var firstStepAt: Date?
            var firstStep = 0
            var lastStepAt: Date?
            var lastStep = 0
            var stepsTotal = s.steps

            let request = GenerationRequest(
                prompt: text,
                negativePrompt: s.negativePrompt,
                width: s.width,
                height: s.height,
                steps: s.steps,
                cfgScale: s.cfgScale,
                sampler: s.sampler,
                seed: jobs[i].seed,
                strength: input == nil ? 1.0 : s.strength,
                inputImage: input,
                loras: loras,
                clipSkip: s.clipSkip,
                tiledVAE: s.tiledVAE,
                previewEvery: s.previewEvery,
                mask: mask,
                hiresFix: kind == .mlx && s.hiresFix,
                hiresSteps: s.hiresSteps,
                hiresStrength: s.hiresStrength
            )

            var finalImage: CGImage?
            var finishedAt: Date?
            var failure: String?
            for await event in engine.generate(request) {
                switch event {
                case .progress(let step, let total, let preview):
                    guard i < jobs.count else { break }
                    jobs[i].step = step
                    jobs[i].total = total
                    stepsTotal = total
                    if step > 0 {
                        let now = Date()
                        if firstStepAt == nil { firstStepAt = now; firstStep = step }
                        lastStepAt = now
                        lastStep = step
                    }
                    if let preview = preview {
                        jobs[i].preview = UIImage(cgImage: preview)
                    }
                case .finished(let image):
                    finalImage = image
                    finishedAt = Date()
                case .failed(let message):
                    failure = message
                case .notice(let message):
                    notice = message
                }
            }

            if Task.isCancelled { break }
            if let failure = failure {
                errorMessage = failure
                if i < jobs.count { jobs[i].state = .failed }
                break
            }
            guard let image = finalImage else { break }
            if let path = descriptor?.url.path { warmedModels.insert(path) }
            var secondsPerStep: Double? = nil
            if let a = firstStepAt, let b = lastStepAt, lastStep > firstStep {
                secondsPerStep = b.timeIntervalSince(a) / Double(lastStep - firstStep)
            }

            let started = (i < jobs.count ? jobs[i].startedAt : nil) ?? Date()
            let metadata = ImageMetadata(
                prompt: text,
                negativePrompt: s.negativePrompt,
                width: image.width,
                height: image.height,
                steps: s.steps,
                cfgScale: s.cfgScale,
                sampler: s.sampler,
                seed: request.seed,
                strength: input == nil ? nil : s.strength,
                mode: input == nil ? .generate : mode,
                modelName: modelName,
                engine: kind,
                clipSkip: s.clipSkip,
                tiledVAE: s.tiledVAE,
                loras: loras.map { ImageMetadata.LoRAUse(name: $0.name, weight: $0.weight) },
                createdAt: Date(),
                durationSeconds: Date().timeIntervalSince(started),
                appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                stepsRun: stepsTotal,
                secondsPerStep: secondsPerStep,
                loadSeconds: loadSeconds,
                firstStepSeconds: firstStepAt.map { $0.timeIntervalSince(jobStarted) },
                decodeSeconds: { () -> Double? in
                    guard let a = lastStepAt, let b = finishedAt else { return nil }
                    return b.timeIntervalSince(a)
                }(),
                computeUnits: GenerationController.computeDescription(kind: kind, settings: s),
                hiresFix: (kind == .mlx && s.hiresFix && mask == nil) ? true : nil,
                paintedArea: mask != nil ? true : nil
            )
            loadSeconds = 0 // the 2nd image of a batch reuses the loaded model

            do {
                _ = try await gallery.add(image: image, metadata: metadata)
                if i < jobs.count {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                        jobs[i].state = .done
                    }
                }
            } catch {
                errorMessage = "Couldn't save the image: \(error.localizedDescription)"
                break
            }
        }
        finish(unloadEngine: !s.keepModelInMemory)
    }

    /// Text shown on the card until the first step arrives.
    private func preparingText(kind: EngineKind, modelPath: String?) -> String {
        guard kind != .preview else { return "Starting…" }
        if let path = modelPath, warmedModels.contains(path) {
            return "Preparing model…"
        }
        return "Preparing model… (first run takes longer)"
    }

    private func finish(unloadEngine: Bool) {
        if unloadEngine {
            engine?.unload()
            engine = nil
            engineKind = nil
            loadedModelPath = nil
            preloadedKey = nil
            if case .failed = modelState {} else { modelState = .idle }
        }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            jobs = []
            isGenerating = false
        }
        statusText = ""
        runTask = nil
    }

    /// Frees the model from memory (Settings › Keep model in memory off, or memory warning).
    func unloadModel() {
        guard !isGenerating else { return }
        preloadTask?.cancel()
        preloadTask = nil
        preloadedKey = nil
        modelState = .idle
        engine?.unload()
        engine = nil
        engineKind = nil
        loadedModelPath = nil
    }

    // MARK: Background loading

    /// Starts loading the selected Core ML model in the background (when "Keep model
    /// in memory" is on), so the first image doesn't wait for it. Safe to call often:
    /// it does nothing if that exact model + configuration is already loaded.
    func preload(model: ImportedModel?, settings: GenerationSettings) {
        guard let model = model, model.engine == .coreML || (model.engine == .mlx && model.isConvertedMLX) else {
            if case .loading = modelState {} else { modelState = .idle }
            return
        }
        guard settings.keepModelInMemory, !isGenerating else { return }
        let descriptor = GenerationController.descriptor(for: model, settings: settings)
        let key = CoreMLEngine.loadKey(descriptor)
        if preloadedKey == key, case .ready = modelState { return }
        if preloadedKey == key, case .loading = modelState { return }

        let engine = obtainEngine(kind: model.engine, modelPath: model.url.path)
        preloadedKey = key
        modelState = .loading(model.displayName)
        preloadTask = Task { [weak self] in
            do {
                try await engine.load(model: descriptor)
                guard let self = self, self.preloadedKey == key else { return }
                if !self.isGenerating { self.modelState = .ready }
            } catch {
                guard let self = self, self.preloadedKey == key else { return }
                self.preloadedKey = nil
                self.modelState = .failed(error.localizedDescription)
            }
        }
    }

    static func descriptor(for model: ImportedModel, settings: GenerationSettings) -> EngineModelDescriptor {
        return EngineModelDescriptor(name: model.name, url: model.url, engine: model.engine,
                                     keepResident: settings.keepModelInMemory,
                                     compute: settings.coreMLCompute)
    }

    static func computeDescription(kind: EngineKind, settings: GenerationSettings) -> String {
        switch kind {
        case .coreML: return settings.coreMLCompute.displayName
        case .mlx: return "GPU (MLX)"
        case .preview: return "CPU (preview painter)"
        }
    }

    static func format(_ value: Double) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }
}

/// Loading state of the selected model, shown next to the model chip.
enum ModelLoadState: Equatable {
    case idle
    case loading(String)
    case ready
    case failed(String)
}
