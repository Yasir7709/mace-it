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

    private var engine: ImageGenerationEngine?
    private var engineKind: EngineKind?
    private var loadedModelPath: String?
    private var runTask: Task<Void, Never>?

    var visibleJobs: [GenerationJob] {
        return jobs.filter { $0.state != .done }
    }

    func start(prompt: String,
               mode: GenerationMode,
               inputImage: UIImage?,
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
        if mode == .edit, let model = model, !model.canEditPictures {
            errorMessage = "“\(model.name)” can't edit pictures because it has no VAEEncoder. Switch to Generate, or pick a model that includes VAEEncoder.mlmodelc."
            return
        }
        let baseSeed: UInt32 = s.seed < 0 ? UInt32.random(in: 0...UInt32.max) : UInt32(s.seed)
        let input: CGImage? = (mode == .edit) ? inputImage?.cgImage : nil
        let modelName = model?.name ?? "Preview"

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
        statusText = (kind == .coreML && engineKind != .coreML) ? "Loading model… the first time can take a minute" : "Loading model…"
        errorMessage = nil
        isGenerating = true

        let descriptor: EngineModelDescriptor? = model.map {
            EngineModelDescriptor(name: $0.name, url: $0.url, engine: $0.engine)
        }

        runTask = Task { [weak self] in
            guard let self = self else { return }
            await self.run(text: text, mode: mode, input: input, settings: s, kind: kind,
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

    private func run(text: String, mode: GenerationMode, input: CGImage?, settings s: GenerationSettings,
                     kind: EngineKind, descriptor: EngineModelDescriptor?, modelName: String,
                     loras: [LoRASelection], gallery: GalleryStore) async {
        let engine = obtainEngine(kind: kind, modelPath: descriptor?.url.path)
        do {
            try await engine.load(model: descriptor)
        } catch {
            errorMessage = error.localizedDescription
            finish(unloadEngine: true)
            return
        }

        let count = jobs.count
        for i in 0..<count {
            if Task.isCancelled { break }
            guard i < jobs.count else { break }
            jobs[i].state = .running
            jobs[i].startedAt = Date()
            statusText = "Sampling…"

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
                tiledVAE: s.tiledVAE
            )

            var finalImage: CGImage?
            var failure: String?
            for await event in engine.generate(request) {
                switch event {
                case .progress(let step, let total, let preview):
                    guard i < jobs.count else { break }
                    jobs[i].step = step
                    jobs[i].total = total
                    if let preview = preview {
                        jobs[i].preview = UIImage(cgImage: preview)
                    }
                case .finished(let image):
                    finalImage = image
                case .failed(let message):
                    failure = message
                }
            }

            if Task.isCancelled { break }
            if let failure = failure {
                errorMessage = failure
                if i < jobs.count { jobs[i].state = .failed }
                break
            }
            guard let image = finalImage else { break }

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
                appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            )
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

    private func finish(unloadEngine: Bool) {
        if unloadEngine {
            engine?.unload()
            engine = nil
            engineKind = nil
            loadedModelPath = nil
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
        engine?.unload()
        engine = nil
        engineKind = nil
        loadedModelPath = nil
    }

    static func format(_ value: Double) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }
}
