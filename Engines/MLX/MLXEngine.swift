import Foundation
import CoreGraphics
import MLX
import MLXNN
import MLXRandom

/// MLX Swift engine (Phase 3) for single-file SD 1.5 checkpoints converted at import.
///
/// - UNet + VAE stay loaded (fp16) while "Keep model in memory" is on.
/// - The text encoder is loaded for each prompt and freed right after encoding.
/// - Text-to-image and image-to-image (VAE encode + strength), any size that's a
///   multiple of 64, five samplers, CFG, seed, negative prompt, CLIP skip.
/// - All MLX work runs on one private serial queue (never the main thread).
final class MLXEngine: ImageGenerationEngine, @unchecked Sendable {
    let kind: EngineKind = .mlx

    private let queue = DispatchQueue(label: "lumina.mlx.engine", qos: .userInitiated)
    private let lock = NSLock()
    private var unet: SD15UNet?
    private var vae: SD15VAE?
    private var folder: URL?
    private var loadedKey: String?
    private var cancelRequested = false
    private var tokenizer: CLIPTokenizer?
    private let schedule = SD15Schedule()

    var isLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return unet != nil && vae != nil
    }

    // MARK: Loading

    func load(model: EngineModelDescriptor?) async throws {
        guard let model = model else { throw EngineError.modelMissing }
        let key = "\(model.url.path)|mlx"
        let modelFolder = model.url
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                if self.currentKey() == key && self.isLoaded {
                    continuation.resume()
                    return
                }
                self.unloadOnQueue()
                do {
                    MLXEngine.configureMemory()
                    let fm = FileManager.default
                    let unetURL = modelFolder.appendingPathComponent(SD15.unetFile)
                    let vaeURL = modelFolder.appendingPathComponent(SD15.vaeFile)
                    guard fm.fileExists(atPath: unetURL.path), fm.fileExists(atPath: vaeURL.path) else {
                        throw MLXEngineError.friendly("This model hasn't been converted yet. Open Models and tap “Convert” on it.")
                    }
                    let unet = SD15UNet()
                    try MLXEngine.loadWeights(into: unet, from: unetURL, what: "UNet")
                    let vae = SD15VAE()
                    try MLXEngine.loadWeights(into: vae, from: vaeURL, what: "VAE")
                    self.store(unet: unet, vae: vae, folder: modelFolder, key: key)
                    continuation.resume()
                } catch {
                    self.unloadOnQueue()
                    continuation.resume(throwing: MLXEngineError.wrap(error))
                }
            }
        }
    }

    func unload() {
        queue.async { self.unloadOnQueue() }
    }

    private func unloadOnQueue() {
        lock.lock()
        unet = nil
        vae = nil
        folder = nil
        loadedKey = nil
        lock.unlock()
        GPU.clearCache()
    }

    static func configureMemory() {
        // Keep MLX's buffer cache small so freed memory goes back to iOS quickly.
        GPU.set(cacheLimit: 256 * 1024 * 1024)
    }

    /// Loads an fp16 safetensors file into a module and checks every name and shape.
    static func loadWeights(into module: Module, from url: URL, what: String) throws {
        let arrays = try loadArrays(url: url)
        var weights: [String: MLXArray] = [:]
        for (k, v) in arrays {
            weights[k] = v.dtype == .float16 ? v : v.asType(.float16)
        }
        do {
            try module.update(parameters: ModuleParameters.unflattened(weights), verify: [.all])
        } catch {
            throw MLXEngineError.friendly("The converted \(what) doesn't match SD 1.5 (\(error.localizedDescription)). Delete the model and import it again.")
        }
        // Materialise now so "model load" time is measured here, not in the first step.
        for (_, array) in module.parameters().flattened() {
            eval(array)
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
                GPU.clearCache()
                continuation.finish()
            }
        }
    }

    func cancel() {
        setCancel(true)
    }

    private func run(_ request: GenerationRequest, continuation: AsyncStream<GenerationEvent>.Continuation) {
        guard let (unet, vae, folder) = current() else {
            continuation.yield(.failed("The MLX model isn't loaded. Please try again."))
            return
        }
        let width = (request.width / 64) * 64, height = (request.height / 64) * 64
        guard width >= 256, height >= 256 else {
            continuation.yield(.failed("Image size must be at least 256×256 and a multiple of 64."))
            return
        }

        do {
            // 1) Prompt → text embeddings (text encoder is freed right after).
            let tokenizer = try loadTokenizer()
            let cond = tokenizer.encode(request.prompt)
            let uncond = tokenizer.encode(request.negativePrompt)
            if cond.truncated {
                continuation.yield(.notice("Your prompt is longer than 77 tokens, so the end was cut off."))
            }
            let context = try encodeText(ids: uncond.ids + cond.ids, folder: folder, clipSkip: request.clipSkip)
            if isCancelled() { return }

            // 2) Starting latents.
            let lh = height / 8, lw = width / 8
            let shape = [1, lh, lw, SD15.latentChannels]
            let seed = UInt64(request.seed)
            let noise = SD15Sampler.noise(shape: shape, seed: seed).asType(.float16)
            var initLatents: MLXArray? = nil
            if let input = request.inputImage {
                guard let pixels = MLXImage.toArray(input, width: width, height: height) else {
                    continuation.yield(.failed("Couldn't prepare the photo for editing."))
                    return
                }
                let encoded = vae.encode(pixels.asType(.float16))
                eval(encoded)
                initLatents = encoded
            }
            let strength = request.inputImage == nil ? 1.0 : min(1.0, max(0.05, request.strength))
            let cfg = Float(request.cfgScale)
            let every = request.previewEvery

            // Classifier-free guidance: run uncond + cond together in one batch.
            func eps(_ x: MLXArray, _ t: Double) -> MLXArray {
                let both = concatenated([x, x], axis: 0)
                let out = unet(both, timestep: t, context: context)
                let parts = split(out, parts: 2, axis: 0)
                return parts[0] + (parts[1] - parts[0]) * cfg
            }

            let onStep: SD15Sampler.StepCallback = { step, total, denoised in
                if self.isCancelled() { return false }
                var preview: CGImage? = nil
                if every > 0 && (step % every == 0 || step == total) {
                    preview = MLXImage.latentPreview(denoised)
                }
                continuation.yield(.progress(step: step, total: total, preview: preview))
                return !self.isCancelled()
            }

            continuation.yield(.progress(step: 0, total: request.steps, preview: nil))
            var result: MLXArray?

            if request.sampler == .ddim {
                var timesteps = SD15Sampler.ddimTimesteps(steps: request.steps)
                var x = noise
                if let x0 = initLatents {
                    let keep = max(1, Int((Double(timesteps.count) * strength).rounded()))
                    timesteps = Array(timesteps.suffix(keep))
                    let a = schedule.alphasCumprod[timesteps[0]]
                    x = x0 * Float(a.squareRoot()) + noise * Float((1 - a).squareRoot())
                }
                result = SD15Sampler.runDDIM(x: x, timesteps: timesteps, schedule: schedule,
                                             predictNoise: { x, t in eps(x, Double(t)) },
                                             onStep: onStep)
            } else {
                var sigmas = request.sampler == .dpmpp2mKarras
                    ? schedule.karrasSigmas(steps: request.steps)
                    : schedule.normalSigmas(steps: request.steps)
                var x = noise * Float(sigmas[0])
                if let x0 = initLatents {
                    let run = max(1, Int((Double(request.steps) * strength).rounded()))
                    sigmas = Array(sigmas.suffix(run + 1))
                    x = x0 + noise * Float(sigmas[0])
                }
                let schedule = self.schedule
                result = SD15Sampler.runK(sampler: request.sampler, x: x, sigmas: sigmas, seed: seed,
                                          denoise: { x, sigma in
                                              let cIn = Float(1 / (sigma * sigma + 1).squareRoot())
                                              let t = schedule.timestep(forSigma: sigma)
                                              let e = eps(x * cIn, t)
                                              return x - e * Float(sigma)
                                          },
                                          onStep: onStep)
            }

            guard let latents = result, !isCancelled() else { return }

            // 3) Decode.
            let image = vae.decode(latents)
            eval(image)
            guard let cg = MLXImage.toCGImage(image) else {
                continuation.yield(.failed("Couldn't turn the result into an image."))
                return
            }
            continuation.yield(.finished(cg))
        } catch {
            if isCancelled() { return }
            continuation.yield(.failed(MLXEngineError.wrap(error).localizedDescription))
        }
    }

    /// Loads the text encoder, encodes [uncond, cond], and frees it again.
    private func encodeText(ids: [Int32], folder: URL, clipSkip: Int) throws -> MLXArray {
        let url = folder.appendingPathComponent(SD15.textFile)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MLXEngineError.friendly("The converted text encoder is missing. Delete the model and import it again.")
        }
        var context: MLXArray
        do {
            let encoder = CLIPTextModel()
            try MLXEngine.loadWeights(into: encoder, from: url, what: "text encoder")
            let input = MLXArray(ids, [2, SD15.maxTokens])
            context = encoder(input, clipSkip: clipSkip)
            eval(context)
        }
        // `encoder` is out of scope here: its weights can be freed.
        GPU.clearCache()
        return context
    }

    private func loadTokenizer() throws -> CLIPTokenizer {
        if let t = tokenizer { return t }
        guard let files = TokenizerLocator.find() else { throw TokenizerError.missing }
        let t = try CLIPTokenizer(vocabURL: files.vocab, mergesURL: files.merges)
        tokenizer = t
        return t
    }

    // MARK: State helpers

    private func store(unet: SD15UNet, vae: SD15VAE, folder: URL, key: String) {
        lock.lock()
        self.unet = unet
        self.vae = vae
        self.folder = folder
        self.loadedKey = key
        lock.unlock()
    }

    private func current() -> (SD15UNet, SD15VAE, URL)? {
        lock.lock(); defer { lock.unlock() }
        guard let u = unet, let v = vae, let f = folder else { return nil }
        return (u, v, f)
    }

    private func currentKey() -> String? {
        lock.lock(); defer { lock.unlock() }
        return loadedKey
    }

    private func setCancel(_ value: Bool) {
        lock.lock(); cancelRequested = value; lock.unlock()
    }

    private func isCancelled() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelRequested
    }
}

/// Image ↔ MLX array helpers.
enum MLXImage {
    /// CGImage → [1, H, W, 3] in [-1, 1] (aspect-filled to exactly width × height).
    static func toArray(_ image: CGImage, width: Int, height: Int) -> MLXArray? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data else { return nil }
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        let scale = max(CGFloat(width) / iw, CGFloat(height) / ih)
        let dw = iw * scale, dh = ih * scale
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (CGFloat(width) - dw) / 2, y: (CGFloat(height) - dh) / 2, width: dw, height: dh))
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var values = [Float](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            values[i * 3] = Float(bytes[i * 4]) / 127.5 - 1
            values[i * 3 + 1] = Float(bytes[i * 4 + 1]) / 127.5 - 1
            values[i * 3 + 2] = Float(bytes[i * 4 + 2]) / 127.5 - 1
        }
        return MLXArray(values, [1, height, width, 3])
    }

    /// [1, H, W, 3] in [-1, 1] → CGImage.
    static func toCGImage(_ array: MLXArray) -> CGImage? {
        let h = array.dim(1), w = array.dim(2)
        let scaled = clip((array.asType(.float32) + Float(1)) * Float(127.5), min: Float(0), max: Float(255))
        let values = scaled.asArray(Float.self)
        guard values.count == w * h * 3 else { return nil }
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            pixels[i * 4] = UInt8(values[i * 3].rounded())
            pixels[i * 4 + 1] = UInt8(values[i * 3 + 1].rounded())
            pixels[i * 4 + 2] = UInt8(values[i * 3 + 2].rounded())
        }
        return makeImage(pixels: pixels, width: w, height: h)
    }

    /// Cheap preview straight from latents [1, h, w, 4] (no VAE decoder).
    static func latentPreview(_ latents: MLXArray) -> CGImage? {
        let h = latents.dim(1), w = latents.dim(2)
        let values = latents.asType(.float32).asArray(Float.self)
        guard values.count == h * w * 4 else { return nil }
        let f: [[Float]] = [[0.3512, 0.2297, 0.3227], [0.3250, 0.4974, 0.2350],
                            [-0.2829, 0.1762, 0.2721], [-0.2120, -0.2616, -0.7177]]
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            for k in 0..<3 {
                var v: Float = 0
                for c in 0..<4 { v += values[i * 4 + c] * f[c][k] }
                pixels[i * 4 + k] = UInt8(max(0, min(255, (v + 1) * 127.5)))
            }
        }
        return makeImage(pixels: pixels, width: w, height: h)
    }

    static func makeImage(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

enum MLXEngineError: LocalizedError {
    case friendly(String)

    var errorDescription: String? {
        switch self {
        case .friendly(let text): return text
        }
    }

    static func wrap(_ error: Error) -> Error {
        if error is MLXEngineError || error is TokenizerError || error is ConversionError { return error }
        let text = error.localizedDescription
        if text.lowercased().contains("memory") {
            return MLXEngineError.friendly("The iPhone ran out of memory. Try a smaller size (512×512), close other apps, or turn on the extra-memory version of the app.")
        }
        return MLXEngineError.friendly("The MLX engine failed: \(text)")
    }
}
