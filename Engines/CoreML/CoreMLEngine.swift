import Foundation
import CoreML
import CoreGraphics
import os
import StableDiffusion

/// Core ML engine (Phase 2), built on apple/ml-stable-diffusion.
///
/// - Loads compiled resources with `.cpuAndNeuralEngine` and `reduceMemory: true`.
/// - Text-to-image, and image-to-image via `startingImage` + `strength` (needs VAEEncoder).
/// - Live progress with a cheap preview made straight from the latents (no extra
///   decoder run, so previews cost almost nothing).
/// - Stop returns `false` from the progress handler, which ends generation cleanly.
///
/// All heavy work runs on a private serial queue, never on the main thread.
final class CoreMLEngine: ImageGenerationEngine, @unchecked Sendable {
    let kind: EngineKind = .coreML

    private let queue = DispatchQueue(label: "lumina.coreml.engine", qos: .userInitiated)
    private let lock = NSLock()
    /// SD 1.5 (StableDiffusionPipeline) or SDXL (StableDiffusionXLPipeline).
    private var pipeline: (any StableDiffusionPipelineProtocol)?
    private var info: CoreMLModelInfo?
    private var loadedKey: String?
    private var cancelRequested = false


    var isLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return pipeline != nil
    }

    // MARK: Loading

    /// Loads the pipeline once and keeps it for every later image.
    /// The check "is this exact model + configuration already loaded?" runs on the
    /// engine's serial queue, so a background preload and a generation that start
    /// at the same time never load twice: the second simply waits and reuses it.
    func load(model: EngineModelDescriptor?) async throws {
        guard let model = model else { throw EngineError.modelMissing }
        let key = CoreMLEngine.loadKey(model)
        let modelURL = model.url
        let keepResident = model.keepResident
        let wantSafety = model.safetyChecker
        let compute = model.compute

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                if self.currentKey() == key && self.isLoaded {
                    continuation.resume() // already in memory: reuse it
                    return
                }
                self.unloadOnQueue()
                do {
                    let folder = ModelImporter.findCoreMLFolder(in: modelURL) ?? modelURL
                    let found: CoreMLModelInfo
                    switch CoreMLModelInspector.inspect(folder: folder) {
                    case .missing(let files):
                        throw CoreMLEngineError.friendly(CoreMLModelInspector.missingMessage(files))
                    case .valid(let inspected):
                        found = inspected
                    }

                    // Very low free memory → explain instead of letting iOS close the app.
                    let available = os_proc_available_memory()
                    if available > 0 && available < 900_000_000 {
                        throw CoreMLEngineError.friendly(
                            "Not enough free memory to load this model (\(AppPaths.formatBytes(Int64(available))) available). Close other apps and try again.")
                    }

                    let config = MLModelConfiguration()
                    config.computeUnits = CoreMLEngine.computeUnits(compute)
                    // reduceMemory = true makes the pipeline load and unload the text
                    // encoder, Unet and decoder inside EVERY generation (very slow on the
                    // Neural Engine). Only use it when "Keep model in memory" is off.
                    if found.isXL {
                        // SDXL is big: always load each part only while it's needed.
                        if available > 0 && available < 1_500_000_000 {
                            throw CoreMLEngineError.friendly(
                                "Not enough free memory to load this SDXL model (\(AppPaths.formatBytes(Int64(available))) available). Close other apps and try again.")
                        }
                        let xlPipeline = try StableDiffusionXLPipeline(resourcesAt: found.resourcesURL,
                                                                       configuration: config,
                                                                       reduceMemory: true)
                        try xlPipeline.loadResources()
                        self.store(pipeline: xlPipeline, info: found, key: key)
                        continuation.resume()
                        return
                    }
                    let newPipeline = try StableDiffusionPipeline(
                        resourcesAt: found.resourcesURL,
                        controlNet: [],
                        configuration: config,
                        // Safe mode: use the model's own safety checker if it has one.
                        disableSafety: !(wantSafety && found.hasSafetyChecker),
                        reduceMemory: !keepResident
                    )
                    // With reduceMemory off this loads all parts now, once.
                    try newPipeline.loadResources()
                    self.store(pipeline: newPipeline, info: found, key: key)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: CoreMLEngineError.wrap(error, stage: .load))
                }
            }
        }
    }

    func unload() {
        // Runs after any generation already queued, so models are never freed mid-image.
        queue.async {
            self.unloadOnQueue()
        }
    }

    private func unloadOnQueue() {
        lock.lock()
        let old = pipeline
        pipeline = nil
        info = nil
        loadedKey = nil
        lock.unlock()
        old?.unloadResources()
    }

    static func loadKey(_ model: EngineModelDescriptor) -> String {
        return "\(model.url.path)|keep=\(model.keepResident)|\(model.compute.rawValue)|safe=\(model.safetyChecker)"
    }

    static func computeUnits(_ choice: CoreMLCompute) -> MLComputeUnits {
        switch choice {
        case .neuralEngine: return .cpuAndNeuralEngine
        case .gpu: return .cpuAndGPU
        case .all: return .all
        }
    }

    // MARK: Generating

    func generate(_ request: GenerationRequest) -> AsyncStream<GenerationEvent> {
        setCancel(false)
        return AsyncStream<GenerationEvent> { continuation in
            continuation.onTermination = { [weak self] _ in
                self?.cancel()
            }
            queue.async {
                self.run(request, continuation: continuation)
                continuation.finish()
            }
        }
    }

    func cancel() {
        setCancel(true)
    }

    private func run(_ request: GenerationRequest, continuation: AsyncStream<GenerationEvent>.Continuation) {
        guard let (pipeline, info) = current() else {
            continuation.yield(.failed("The Core ML model isn't loaded. Please try again."))
            return
        }
        if isCancelled() { return }

        var config = PipelineConfiguration(prompt: request.prompt)
        if info.isXL {
            // SDXL latent scale and size conditioning (the bundle's fixed size).
            config.encoderScaleFactor = 0.13025
            config.decoderScaleFactor = 0.13025
            config.originalSize = Float32(max(info.width, info.height))
            config.targetSize = Float32(max(info.width, info.height))
        }
        config.negativePrompt = request.negativePrompt
        config.stepCount = max(1, request.steps)
        config.seed = request.seed
        config.guidanceScale = Float(request.cfgScale)
        // Several images in one pipeline run when "Generate at the same time" is on.
        config.imageCount = max(1, min(4, request.batchCount))
        let checking = request.safeMode && info.hasSafetyChecker && !info.isXL
        config.disableSafety = !checking
        switch request.sampler {
        case .pndm:
            config.schedulerType = .pndmScheduler
        default:
            // DPM++ 2M (the only other sampler offered for Core ML).
            config.schedulerType = .dpmSolverMultistepScheduler
        }

        if let input = request.inputImage {
            guard info.hasEncoder else {
                continuation.yield(.failed("This model can't edit pictures because it has no VAEEncoder. Switch to Generate, or use a model that includes VAEEncoder.mlmodelc."))
                return
            }
            guard let fitted = CoreMLEngine.fit(input, width: info.width, height: info.height, pad: request.photoPad) else {
                continuation.yield(.failed("Couldn't prepare the photo for editing."))
                return
            }
            config.startingImage = fitted
            // 1.0 = ignore the photo; lower keeps more of it. Keep it a little above 0
            // so at least one denoising step runs.
            config.strength = Float(min(1.0, max(0.05, request.strength)))
        }

        continuation.yield(.progress(step: 0, total: config.stepCount, preview: nil))

        do {
            let images = try pipeline.generateImages(configuration: config) { progress in
                if self.isCancelled() { return false }
                let step = progress.step + 1
                let total = max(1, progress.stepCount)
                var preview: CGImage? = nil
                // Previews come straight from the latents (a tiny 64x64 colour mix),
                // not from the VAE decoder, so they cost well under a millisecond.
                let every = request.previewEvery
                let wantPreview = every > 0 && (step % every == 0 || step >= total)
                let latents = progress.currentLatentSamples
                if wantPreview && latents.count == 1, let latent = latents.first {
                    preview = LatentPreview.image(from: latent)
                }
                continuation.yield(.progress(step: min(step, total), total: total, preview: preview))
                if wantPreview && latents.count > 1 {
                    // Several images at once: one preview per image.
                    for (k, latent) in latents.enumerated() {
                        if let img = LatentPreview.image(from: latent) {
                            continuation.yield(.imagePreview(index: k, image: img))
                        }
                    }
                }
                return !self.isCancelled()
            }
            if isCancelled() { return }
            let produced = images.compactMap { $0 }
            // With the safety checker on, a blocked image comes back empty.
            let blocked = checking ? images.count - produced.count : 0
            for _ in 0..<blocked { continuation.yield(.blocked) }
            if !produced.isEmpty {
                for image in produced { continuation.yield(.finished(image)) }
            } else if blocked == 0 {
                continuation.yield(.failed("The model finished but didn't return an image. Try again, or try a different seed."))
            }
        } catch {
            if isCancelled() { return }
            continuation.yield(.failed(CoreMLEngineError.wrap(error, stage: .generate).localizedDescription))
        }
    }

    // MARK: Helpers (thread-safe state)

    private func store(pipeline: any StableDiffusionPipelineProtocol, info: CoreMLModelInfo, key: String) {
        lock.lock()
        self.pipeline = pipeline
        self.info = info
        self.loadedKey = key
        lock.unlock()
    }

    private func current() -> (any StableDiffusionPipelineProtocol, CoreMLModelInfo)? {
        lock.lock(); defer { lock.unlock() }
        guard let p = pipeline, let i = info else { return nil }
        return (p, i)
    }

    private func currentKey() -> String? {
        lock.lock(); defer { lock.unlock() }
        return loadedKey
    }

    private func setCancel(_ value: Bool) {
        lock.lock()
        cancelRequested = value
        lock.unlock()
    }

    private func isCancelled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelRequested
    }

    /// Aspect-fills the photo into exactly width × height (the model's only size).
    /// pad = true: the whole photo fits inside, with dark bars; false: centre crop.
    static func fit(_ image: CGImage, width: Int, height: Int, pad: Bool = false) -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        let scale = pad ? min(CGFloat(width) / iw, CGFloat(height) / ih) : max(CGFloat(width) / iw, CGFloat(height) / ih)
        let dw = iw * scale, dh = ih * scale
        if pad {
            ctx.setFillColor(CGColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (CGFloat(width) - dw) / 2, y: (CGFloat(height) - dh) / 2, width: dw, height: dh))
        return ctx.makeImage()
    }
}

/// Turns SD 1.5 latents (4 × h × w) into a small RGB preview with a fixed linear mix.
/// This is the common "latent to RGB" approximation; it's blurry but instant.
enum LatentPreview {
    private static let factors: [[Float]] = [
        [0.3512, 0.2297, 0.3227],
        [0.3250, 0.4974, 0.2350],
        [-0.2829, 0.1762, 0.2721],
        [-0.2120, -0.2616, -0.7177]
    ]

    static func image(from latent: MLShapedArray<Float32>) -> CGImage? {
        let shape = latent.shape
        guard shape.count >= 3 else { return nil }
        let h = shape[shape.count - 2]
        let w = shape[shape.count - 1]
        let channels = shape[shape.count - 3]
        guard channels >= 4, h > 0, w > 0 else { return nil }
        let scalars = latent.scalars
        let plane = h * w
        guard scalars.count >= 4 * plane else { return nil }

        var pixels = [UInt8](repeating: 255, count: plane * 4)
        for i in 0..<plane {
            var rgb: [Float] = [0, 0, 0]
            for c in 0..<4 {
                let v = scalars[c * plane + i]
                rgb[0] += v * factors[c][0]
                rgb[1] += v * factors[c][1]
                rgb[2] += v * factors[c][2]
            }
            for k in 0..<3 {
                let mapped = (rgb[k] + 1) * 127.5
                pixels[i * 4 + k] = UInt8(max(0, min(255, mapped)))
            }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Friendly error messages instead of raw Core ML errors.
enum CoreMLEngineError: LocalizedError {
    enum Stage { case load, generate }

    case friendly(String)

    var errorDescription: String? {
        switch self {
        case .friendly(let message): return message
        }
    }

    static func wrap(_ error: Error, stage: Stage) -> Error {
        if error is CoreMLEngineError { return error }
        let text = String(describing: error)
        let lower = text.lowercased()
        if lower.contains("startingimageprovidedwithoutencoder") || lower.contains("encoder") && lower.contains("starting") {
            return CoreMLEngineError.friendly("This model can't edit pictures because it has no VAEEncoder. Switch to Generate.")
        }
        if lower.contains("memory") || lower.contains("jetsam") || lower.contains("resource") && lower.contains("insufficient") {
            return CoreMLEngineError.friendly("The iPhone ran out of memory. Close other apps, turn off \"Keep model in memory\" for other models, and try again.")
        }
        let ns = error as NSError
        switch stage {
        case .load:
            if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError) {
                return CoreMLEngineError.friendly("Some model files are missing. Delete this model and import it again.")
            }
            return CoreMLEngineError.friendly("This Core ML model couldn't be loaded. It may be damaged, incomplete, or made for a newer iOS. Try downloading it again. (\(ns.localizedDescription))")
        case .generate:
            return CoreMLEngineError.friendly("Generation failed: \(ns.localizedDescription). If this keeps happening, try fewer steps or restart the app.")
        }
    }
}
