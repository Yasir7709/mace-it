import Foundation
import CoreGraphics
import MLX
import MLXNN
import MLXRandom
import os

/// MLX Swift engine (Phase 3) for single-file SD 1.5 checkpoints converted at import.
///
/// - UNet + VAE stay loaded (fp16) while "Keep model in memory" is on.
/// - The text encoder is loaded for each prompt and freed right after encoding.
/// - Text-to-image and image-to-image (VAE encode + strength), any size that's a
///   multiple of 64, five samplers, CFG, seed, negative prompt, CLIP skip.
/// - All MLX work runs on one private serial queue (never the main thread).
final class MLXEngine: ImageGenerationEngine, @unchecked Sendable {
    let kind: EngineKind = .mlx

    let queue = DispatchQueue(label: "lumina.mlx.engine", qos: .userInitiated)
    let lock = NSLock()
    private var unet: SD15UNet?
    private var vae: SD15VAE?
    var folder: URL?
    var loadedKey: String?
    private var cancelRequested = false
    var tokenizer: CLIPTokenizer?
    /// LoRAs currently merged into the UNet ("" = clean weights) and their tensors.
    private var appliedLoRAKey: String = ""
    private var loraArrays: [String: [String: MLXArray]] = [:]
    private var unetReports: [SD15LoRA.Report] = []
    let schedule = SD15Schedule()
    /// The loaded SDXL model (nil when an SD 1.5 model or nothing is loaded).
    var xl: SDXLState?
    /// Tiny decoders (TAESD for SD 1.5, TAESDXL for SDXL), loaded once.
    var tinyDecoders: [Bool: TinyDecoder] = [:]
    var tinyMissing: Set<Bool> = []

    var isLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return (unet != nil && vae != nil) || xl != nil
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
                    if MLXModelInfo.read(folder: modelFolder).family == .sdxl {
                        try self.loadXL(folder: modelFolder, key: key, keepResident: model.keepResident)
                        continuation.resume()
                        return
                    }
                    let fm = FileManager.default
                    let unetURL = modelFolder.appendingPathComponent(SD15.unetFile)
                    let vaeURL = modelFolder.appendingPathComponent(SD15.vaeFile)
                    guard fm.fileExists(atPath: unetURL.path), fm.fileExists(atPath: vaeURL.path) else {
                        throw MLXEngineError.friendly("This model hasn't been converted yet. Open Models and tap “Convert” on it.")
                    }
                    let unet = SD15UNet(inChannels: SD15Converter.storedInChannels(folder: modelFolder))
                    try MLXEngine.loadWeights(into: unet, from: unetURL, what: "UNet")
                    let vae = SD15VAE()
                    try MLXEngine.loadWeights(into: vae, from: vaeURL, what: "VAE")
                    self.store(unet: unet, vae: vae, folder: modelFolder, key: key)
                    self.appliedLoRAKey = ""
                    self.loraArrays = [:]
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

    func unloadOnQueue() {
        lock.lock()
        unet = nil
        appliedLoRAKey = ""
        loraArrays = [:]
        unetReports = []
        vae = nil
        xl = nil
        folder = nil
        loadedKey = nil
        lock.unlock()
        Memory.clearCache()
    }

    /// Rough memory needed for a hi-res pass at this size (UNet activations with
    /// guidance, bounded attention chunks, tiled VAE) plus a safety margin.
    static func hiresMemoryNeeded(width: Int, height: Int) -> Double {
        let scale = Double(width * height) / Double(512 * 512)
        return 0.55e9 * scale + 0.6e9
    }

    static func configureMemory() {
        // Keep MLX's buffer cache small so freed memory goes back to iOS quickly.
        Memory.cacheLimit = 256 * 1024 * 1024
    }

    /// Loads an fp16 safetensors file into a module and checks every name and shape.
    /// `merge` (optional) can change the complete weight list before it is loaded
    /// (used to add LoRAs).
    static func loadWeights(into module: Module, from url: URL, what: String,
                            merge: ((inout [String: MLXArray]) -> Void)? = nil) throws {
        let arrays = try loadArrays(url: url)
        var weights: [String: MLXArray] = [:]
        for (k, v) in arrays {
            weights[k] = v.dtype == .float16 ? v : v.asType(.float16)
        }
        merge?(&weights)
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
                Memory.clearCache()
                continuation.finish()
            }
        }
    }

    func cancel() {
        setCancel(true)
    }

    func run(_ request: GenerationRequest, continuation: AsyncStream<GenerationEvent>.Continuation) {
        if xlState() != nil {
            runXL(request, continuation: continuation)
            return
        }
        Memory.peakMemory = 0   // measure this image only
        guard let (_, vae, folder) = current() else {
            continuation.yield(.failed("The MLX model isn't loaded. Please try again."))
            return
        }
        // Several images: painted edits, inpainting models and hi-res fix run them one
        // after another; plain images and edits run as one real batch.
        let count = max(1, min(4, request.batchCount))
        let isInpaintUNet = (current()?.0.inChannels ?? 4) == 9
        if count > 1 && (request.mask != nil || request.hiresFix || isInpaintUNet) {
            for k in 0..<count {
                if isCancelled() { return }
                var single = request
                single.batchCount = 1
                single.seed = request.seed &+ UInt32(k)
                run(single, continuation: continuation)
            }
            return
        }
        let width = (request.width / 64) * 64, height = (request.height / 64) * 64
        guard width >= 256, height >= 256 else {
            continuation.yield(.failed("Image size must be at least 256×256 and a multiple of 64."))
            return
        }

        do {
            // 0) LoRAs: merged into clean UNet weights, only when the LoRA set changes.
            let unet = try prepareUNet(loras: request.loras, continuation: continuation)
            if isCancelled() { return }

            // 1) Prompt → text embeddings (text encoder freed right after).
            let tokenizer = try loadTokenizer()
            // Long prompts: 75-token chunks (BREAK starts a new one), (word:1.2) weights.
            var cond = PromptChunks.make(request.prompt, tokenizer: tokenizer)
            var uncond = PromptChunks.make(request.negativePrompt, tokenizer: tokenizer)
            let chunkCount = max(cond.ids.count, uncond.ids.count)
            cond.pad(to: chunkCount)
            uncond.pad(to: chunkCount)
            let context = try encodeText(uncond: uncond, cond: cond, folder: folder, clipSkip: request.clipSkip,
                                         loras: request.loras, continuation: continuation)
            if isCancelled() { return }

            // 2) Inputs for Edit Picture / painted mask / inpainting models.
            let lh = height / 8, lw = width / 8
            let seed = UInt64(request.seed)
            let isInpaintModel = unet.inChannels == 9
            let bigImage = width * height > 512 * 768
            var originalPixels: [Float]? = nil
            var initLatents: MLXArray? = nil
            if let input = request.inputImage {
                guard let pixels = MLXImage.toFloats(input, width: width, height: height) else {
                    continuation.yield(.failed("Couldn't prepare the photo for editing."))
                    return
                }
                originalPixels = pixels
                initLatents = encodePixels(pixels, width: width, height: height, vae: vae, tiled: request.tiledVAE || bigImage)
            }
            var pixelMask: [Float]? = nil
            var latentMask: MLXArray? = nil
            var softMask: MLXArray? = nil
            if let mask = request.mask, request.inputImage != nil,
               let pm = MLXImage.maskValues(mask, width: width, height: height),
               let lm = MLXImage.maskValues(mask, width: lw, height: lh) {
                pixelMask = pm
                // Grow the latent mask a little so the edit has room at its edges.
                latentMask = MLXArray(lm.map { $0 > 0.02 ? Float(1) : Float(0) }, [1, lh, lw, 1]).asType(.float16)
                // Soft (feathered) version for differential-diffusion blending.
                if let soft = MLXImage.samplerMask(mask, pixelWidth: width, pixelHeight: height,
                                                      latentWidth: lw, latentHeight: lh, extend: request.isExtend) {
                    softMask = MLXArray(soft.map { max($0, 0) }, [1, lh, lw, 1]).asType(.float16)
                }
            }

            // Inpainting models get [latents, mask, masked-image latents] as input.
            var inpaintExtras: MLXArray? = nil
            if isInpaintModel {
                let ones = [Float](repeating: 1, count: lw * lh)
                let maskL = latentMask ?? MLXArray(ones, [1, lh, lw, 1]).asType(.float16)
                var masked = [Float](repeating: 0, count: width * height * 3)
                if let px = originalPixels {
                    for i in 0..<(width * height) {
                        let keep: Float = (pixelMask.map { $0[i] < 0.5 } ?? false) ? 1 : 0
                        for k in 0..<3 { masked[i * 3 + k] = px[i * 3 + k] * keep }
                    }
                }
                let maskedLatents = encodePixels(masked, width: width, height: height, vae: vae, tiled: request.tiledVAE || bigImage)
                inpaintExtras = concatenated([maskL, maskedLatents], axis: -1)
            }

            // 3) Steps for every pass (shown as one counter).
            let editing = request.inputImage != nil
            let strength = editing ? min(1.0, max(0.05, request.strength)) : 1.0
            let run1 = editing ? GenerationSettings.stepsRun(steps: request.steps, strength: strength) : request.steps
            let doHires = request.hiresFix && latentMask == nil
            let hiresStrength = min(0.8, max(0.2, request.hiresStrength))
            let run2 = doHires ? GenerationSettings.stepsRun(steps: request.hiresSteps, strength: hiresStrength) : 0
            // Extend: a light (30 %) second pass along the seam, plain UNets only.
            let doSeam = request.isExtend && latentMask != nil && !isInpaintModel && count == 1
            let seamStrength = 0.3
            let run3 = doSeam ? GenerationSettings.stepsRun(steps: request.steps, strength: seamStrength) : 0
            let totalSteps = run1 + run2 + run3
            continuation.yield(.progress(step: 0, total: totalSteps, preview: nil))

            // 4) First pass.
            // Batch: one noise per image (seed, seed+1, …), the prompt repeated per image.
            var noises: [MLXArray] = []
            for k in 0..<count {
                noises.append(SD15Sampler.noise(shape: [1, lh, lw, SD15.latentChannels], seed: seed &+ UInt64(k)))
            }
            let noise1 = (count == 1 ? noises[0] : concatenated(noises, axis: 0)).asType(.float16)
            var batchContext = context
            var batchInit = initLatents
            if count > 1 {
                let halves = split(context, parts: 2, axis: 0)
                batchContext = concatenated(Array(repeating: halves[0], count: count) + Array(repeating: halves[1], count: count), axis: 0)
                if let x0 = initLatents { batchInit = concatenated(Array(repeating: x0, count: count), axis: 0) }
            }
            let blend: MLXArray? = (isInpaintModel ? nil : (softMask ?? latentMask))
            guard let latents = samplePass(unet: unet, context: batchContext, extras: inpaintExtras,
                                           sampler: request.sampler, steps: request.steps, strength: strength,
                                           initLatents: batchInit, noise: noise1, seed: seed,
                                           cfg: Float(request.cfgScale), mask: blend,
                                           stepOffset: 0, totalSteps: totalSteps, batch: count,
                                           previewEvery: request.previewEvery,
                                           tiny: request.previewEvery > 0 ? tinyDecoder(sdxl: false) : nil,
                                           continuation: continuation)
            else { return }
            if isCancelled() { return }

            // 5) Decode (tiled when asked, or when the image is large).
            if count > 1 {
                for part in split(latents, parts: count, axis: 0) {
                    if isCancelled() { return }
                    if let img = finalDecode(part, vae: vae, tiled: request.tiledVAE || bigImage, fast: request.fastDecode) {
                        continuation.yield(.finished(img))
                    }
                }
                return
            }
            // With hi-res fix the first image is only a step, so it uses the real VAE.
            var image = doHires ? decodeLatents(latents, vae: vae, tiled: request.tiledVAE || bigImage)
                                : finalDecode(latents, vae: vae, tiled: request.tiledVAE || bigImage, fast: request.fastDecode)

            // 6) Hi-res fix: enlarge (1.5×, or 1.25× when memory is tight; longest side at
            //    most 1024), then img2img at ~50 % with its own steps. Tiled VAE always.
            if doHires, let base = image {
                // Free everything the first pass left in MLX's buffer cache.
                Memory.clearCache()
                var target: (Int, Int)? = nil
                var usedFactor = 1.5
                let available = Double(os_proc_available_memory())
                for factor in [1.5, 1.25] {
                    let size = GenerationSettings.hiresSize(width: width, height: height, factor: factor)
                    guard size.0 > width || size.1 > height else { continue }
                    if available <= 0 || MLXEngine.hiresMemoryNeeded(width: size.0, height: size.1) < available {
                        target = size
                        usedFactor = factor
                        break
                    }
                }
                if let (w2, h2) = target {
                    if usedFactor < 1.5 {
                        continuation.yield(.notice("Memory is tight, so hi-res fix used 1.25× (\(w2)×\(h2))."))
                    }
                    if let up = MLXImage.toFloats(base, width: w2, height: h2) {
                        let upLatents = VAETiler.encode(up, width: w2, height: h2, vae: vae)
                        eval(upLatents)
                        Memory.clearCache()
                        let noise2 = SD15Sampler.noise(shape: [1, h2 / 8, w2 / 8, SD15.latentChannels], seed: seed &+ 1).asType(.float16)
                        var extras2: MLXArray? = nil
                        if isInpaintModel {
                            let ones = MLXArray([Float](repeating: 1, count: (w2 / 8) * (h2 / 8)), [1, h2 / 8, w2 / 8, 1]).asType(.float16)
                            let zeros = VAETiler.encode([Float](repeating: 0, count: w2 * h2 * 3), width: w2, height: h2, vae: vae)
                            extras2 = concatenated([ones, zeros], axis: -1)
                        }
                        guard let latents2 = samplePass(unet: unet, context: context, extras: extras2,
                                                        sampler: request.sampler, steps: request.hiresSteps,
                                                        strength: hiresStrength, initLatents: upLatents, noise: noise2,
                                                        seed: seed &+ 1, cfg: Float(request.cfgScale), mask: nil,
                                                        stepOffset: run1, totalSteps: totalSteps,
                                                        previewEvery: request.previewEvery, continuation: continuation)
                        else { return }
                        if isCancelled() { return }
                        Memory.clearCache()
                        image = finalDecode(latents2, vae: vae, tiled: true, fast: request.fastDecode)
                    }
                } else {
                    continuation.yield(.notice("Not enough free memory for hi-res fix right now, so the normal-size image was kept."))
                }
            } else if request.hiresFix && latentMask != nil {
                continuation.yield(.notice("Hi-res fix is skipped for painted-area edits."))
            }

            guard var result = image else {
                continuation.yield(.failed("Couldn't turn the result into an image."))
                return
            }

            // 7) Painted area: paste the result onto the original with soft edges.
            if latentMask != nil, let mask = request.mask, let original = request.inputImage {
                var generated = result
                // Extend: match the new area's colour and brightness to the original at the seam.
                if request.isExtend, let pm = pixelMask, let orig = originalPixels,
                   let matched = MLXImage.matchSeamColours(generated, original: orig, mask: pm,
                                                           width: width, height: height) {
                    generated = matched
                }
                if let merged = MLXImage.composite(generated: generated, original: original, mask: mask,
                                                   feather: max(4, 0.012 * Double(min(width, height)))) {
                    result = merged
                }
                // Extend: redo only the band around the seam at low strength so it blends.
                if doSeam, let seamValues = MLXImage.seamBand(mask: mask, width: lw, height: lh),
                   let seamImage = MLXImage.grayImage(values: seamValues, width: lw, height: lh),
                   let px = MLXImage.toFloats(result, width: width, height: height) {
                    if isCancelled() { return }
                    Memory.clearCache()
                    let x0 = encodePixels(px, width: width, height: height, vae: vae, tiled: request.tiledVAE || bigImage)
                    let seamMask = MLXArray(seamValues, [1, lh, lw, 1]).asType(.float16)
                    let noise3 = SD15Sampler.noise(shape: [1, lh, lw, SD15.latentChannels], seed: seed &+ 2).asType(.float16)
                    guard let latents3 = samplePass(unet: unet, context: context, extras: nil,
                                                    sampler: request.sampler, steps: request.steps,
                                                    strength: seamStrength, initLatents: x0, noise: noise3,
                                                    seed: seed &+ 2, cfg: Float(request.cfgScale), mask: seamMask,
                                                    stepOffset: run1 + run2, totalSteps: totalSteps,
                                                    previewEvery: request.previewEvery, continuation: continuation)
                    else { return }
                    if isCancelled() { return }
                    if let seamed = decodeLatents(latents3, vae: vae, tiled: request.tiledVAE || bigImage),
                       let merged = MLXImage.composite(generated: seamed, original: result, mask: seamImage, feather: 8) {
                        result = merged
                    }
                }
            }
            continuation.yield(.memory(peakBytes: Int64(Memory.peakMemory)))
            continuation.yield(.finished(result))
        } catch {
            if isCancelled() { return }
            continuation.yield(.failed(MLXEngineError.wrap(error).localizedDescription))
        }
    }

    /// One denoising pass. Returns nil when stopped.
    func samplePass(unet: DenoiserUNet, context: MLXArray, extras: MLXArray?, sampler: Sampler,
                            steps: Int, strength: Double, initLatents: MLXArray?, noise: MLXArray,
                            seed: UInt64, cfg: Float, mask: MLXArray?, stepOffset: Int, totalSteps: Int,
                            batch: Int = 1,
                            previewEvery: Int,
                            tiny: TinyDecoder? = nil,
                            continuation: AsyncStream<GenerationEvent>.Continuation) -> MLXArray? {
        // Classifier-free guidance: uncond + cond in one batch.
        // CFG 1 (speed LoRAs): the negative prompt has no effect, so skip that half.
        let skipNegative = cfg <= 1.0001
        let condContext = skipNegative ? split(context, parts: 2, axis: 0)[1] : context
        func eps(_ x: MLXArray, _ t: Double) -> MLXArray {
            var input = x
            if let extras = extras { input = concatenated([x, extras], axis: -1) }
            if skipNegative {
                return unet.predictCond(input, timestep: t, context: condContext)
            }
            let both = concatenated([input, input], axis: 0)
            let out = unet.predict(both, timestep: t, context: context)
            let parts = split(out, parts: 2, axis: 0)
            return parts[0] + (parts[1] - parts[0]) * cfg
        }
        let onStep: SD15Sampler.StepCallback = { step, _, denoised in
            if self.isCancelled() { return false }
            let shown = stepOffset + step
            var preview: CGImage? = nil
            let wantPreview = previewEvery > 0 && (shown % previewEvery == 0 || shown == totalSteps)
            if wantPreview && batch == 1 {
                preview = tiny?.preview(denoised) ?? MLXImage.latentPreview(denoised)
            }
            continuation.yield(.progress(step: shown, total: totalSteps, preview: preview))
            if wantPreview && batch > 1 {
                // Each image of the batch gets its own preview (cheap 64×64 colour mix).
                for (k, part) in split(denoised, parts: batch, axis: 0).enumerated() {
                    if let img = MLXImage.latentPreview(part) {
                        continuation.yield(.imagePreview(index: k, image: img))
                    }
                }
            }
            return !self.isCancelled()
        }
        let run = initLatents == nil ? steps : GenerationSettings.stepsRun(steps: steps, strength: strength)

        if sampler == .ddim {
            var timesteps = SD15Sampler.ddimTimesteps(steps: steps)
            var x = noise
            if let x0 = initLatents {
                timesteps = Array(timesteps.suffix(run))
                let a = schedule.alphasCumprod[timesteps[0]]
                x = x0 * Float(a.squareRoot()) + noise * Float((1 - a).squareRoot())
            }
            let ts = timesteps
            let schedule = self.schedule
            var hook: ((MLXArray, Int) -> MLXArray)? = nil
            if let m = mask, let x0 = initLatents {
                let count = max(1, ts.count)
                hook = { x, i in
                    // Differential diffusion: a soft mask value v only changes once the
                    // steps have passed 1 - v, so edges blend in gradually.
                    let mi = MLXEngine.stepMask(m, step: i, of: count)
                    let prevT = i + 1 < ts.count ? ts[i + 1] : -1
                    if prevT < 0 { return x * mi + x0 * (Float(1) - mi) }
                    let a = schedule.alphasCumprod[prevT]
                    let orig = x0 * Float(a.squareRoot()) + noise * Float((1 - a).squareRoot())
                    return x * mi + orig * (Float(1) - mi)
                }
            }
            return SD15Sampler.runDDIM(x: x, timesteps: timesteps, schedule: schedule,
                                       predictNoise: { x, t in eps(x, Double(t)) },
                                       onStep: onStep, afterStep: hook)
        }

        var sigmas: [Double]
        switch sampler {
        case .dpmpp2mKarras: sigmas = schedule.karrasSigmas(steps: steps)
        case .lcm, .eulerTrailing, .eulerATrailing: sigmas = schedule.trailingSigmas(steps: steps)
        default: sigmas = schedule.normalSigmas(steps: steps)
        }
        var x = noise * Float(sigmas[0])
        if let x0 = initLatents {
            sigmas = Array(sigmas.suffix(run + 1))
            x = x0 + noise * Float(sigmas[0])
        }
        let sig = sigmas
        var hook: ((MLXArray, Int) -> MLXArray)? = nil
        if let m = mask, let x0 = initLatents {
            // Outside the painted area, put back the original noised to the next level.
            // Differential diffusion: soft mask values join in as the steps go on.
            let count = max(1, sig.count - 1)
            hook = { x, i in
                let mi = MLXEngine.stepMask(m, step: i, of: count)
                let next = sig[i + 1]
                let orig = next > 0 ? x0 + noise * Float(next) : x0
                return x * mi + orig * (Float(1) - mi)
            }
        }
        let schedule = self.schedule
        return SD15Sampler.runK(sampler: sampler, x: x, sigmas: sigmas, seed: seed,
                                denoise: { x, sigma in
                                    let cIn = Float(1 / (sigma * sigma + 1).squareRoot())
                                    let t = schedule.timestep(forSigma: sigma)
                                    let e = eps(x * cIn, t)
                                    return x - e * Float(sigma)
                                },
                                onStep: onStep, afterStep: hook)
    }

    /// The part of a soft mask that changes at this step: values above a threshold that
    /// goes from ~1 (first step) down to 0 (last step). A hard 0/1 mask is unchanged.
    static func stepMask(_ m: MLXArray, step: Int, of count: Int) -> MLXArray {
        let threshold = Float(max(0.0, 1.0 - Double(step + 1) / Double(count)))
        return greater(m, MLXArray(threshold)).asType(m.dtype)
    }

    func encodePixels(_ pixels: [Float], width: Int, height: Int, vae: SD15VAE, tiled: Bool) -> MLXArray {
        if tiled { return VAETiler.encode(pixels, width: width, height: height, vae: vae) }
        let encoded = vae.encode(MLXArray(pixels, [1, height, width, 3]).asType(.float16))
        eval(encoded)
        return encoded
    }

    /// The final image: the tiny decoder when "Fast decode" is on (and bundled), else the VAE.
    func finalDecode(_ latents: MLXArray, vae: SD15VAE, tiled: Bool, fast: Bool) -> CGImage? {
        if fast, let tiny = tinyDecoder(sdxl: false), let img = tiny.image(latents) { return img }
        return decodeLatents(latents, vae: vae, tiled: tiled)
    }

    func decodeLatents(_ latents: MLXArray, vae: SD15VAE, tiled: Bool) -> CGImage? {
        if tiled {
            let out = VAETiler.decode(latents, vae: vae)
            return MLXImage.toCGImage(pixels: out.pixels, width: out.width, height: out.height)
        }
        let image = vae.decode(latents)
        eval(image)
        return MLXImage.toCGImage(image)
    }

    // MARK: LoRAs

    /// Returns a UNet with exactly the requested LoRAs merged. The LoRA deltas are added
    /// to the complete clean weight list read from disk, which is then loaded with the
    /// same full, verified update as a normal load — so the model really uses them.
    /// Only happens when the LoRA set or a weight changes.
    private func prepareUNet(loras: [LoRASelection], continuation: AsyncStream<GenerationEvent>.Continuation) throws -> SD15UNet {
        guard let (unet, _, folder) = current() else { throw MLXEngineError.friendly("The MLX model isn't loaded.") }
        let key = loras.map { "\($0.fileURL.path)#\($0.weight)" }.sorted().joined(separator: "|")
        if key == appliedLoRAKey { return unet }

        // Read the LoRA files (kept while this set is active; the text encoder needs them too).
        var newArrays: [String: [String: MLXArray]] = [:]
        var sets: [(name: String, arrays: [String: MLXArray], weight: Double)] = []
        for lora in loras {
            do {
                let arrays = try loadArrays(url: lora.fileURL)
                newArrays[lora.fileURL.path] = arrays
                sets.append((lora.name, arrays, lora.weight))
            } catch {
                continuation.yield(.notice("LoRA “\(lora.name)” couldn't be read and was skipped."))
            }
        }

        if appliedLoRAKey.isEmpty && sets.isEmpty {
            return unet // clean model, no LoRAs: nothing to do
        }

        // Start from clean weights on disk and load them (with LoRAs merged) fresh.
        replaceUNet(nil)
        Memory.clearCache()
        let fresh = SD15UNet(inChannels: SD15Converter.storedInChannels(folder: folder))
        var reports: [SD15LoRA.Report] = []
        try MLXEngine.loadWeights(into: fresh, from: folder.appendingPathComponent(SD15.unetFile), what: "UNet") { weights in
            reports = SD15LoRA.merge(sets, into: &weights, part: .unet)
        }
        replaceUNet(fresh)
        loraArrays = newArrays
        appliedLoRAKey = key
        unetReports = reports
        for r in reports where r.applied == 0 && r.total > 0 {
            continuation.yield(.notice("LoRA “\(r.name)” didn't match this model's UNet (it may be for another base model)."))
        }
        return fresh
    }

    private func replaceUNet(_ newUNet: SD15UNet?) {
        lock.lock()
        unet = newUNet
        lock.unlock()
    }

    /// Loads the text encoder (with text LoRAs merged), encodes [uncond, cond], frees it.
    private func encodeText(uncond: PromptChunks, cond: PromptChunks, folder: URL, clipSkip: Int,
                            loras: [LoRASelection],
                            continuation: AsyncStream<GenerationEvent>.Continuation) throws -> MLXArray {
        let url = folder.appendingPathComponent(SD15.textFile)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MLXEngineError.friendly("The converted text encoder is missing. Delete the model and import it again.")
        }
        let sets: [(name: String, arrays: [String: MLXArray], weight: Double)] = loras.compactMap { lora in
            guard let arrays = loraArrays[lora.fileURL.path] else { return nil }
            return (lora.name, arrays, lora.weight)
        }
        var textReports: [SD15LoRA.Report] = []
        var context: MLXArray
        do {
            let encoder = CLIPTextModel()
            try MLXEngine.loadWeights(into: encoder, from: url, what: "text encoder") { weights in
                if !sets.isEmpty { textReports = SD15LoRA.merge(sets, into: &weights, part: .text) }
            }
            // One batch: all negative chunks, all prompt chunks, plus an empty chunk
            // when weights are used (weights move each token away from "empty").
            let n = cond.ids.count
            let weighted = cond.hasWeights || uncond.hasWeights
            var allIds: [Int32] = []
            for chunk in uncond.ids + cond.ids { allIds.append(contentsOf: chunk) }
            if weighted { allIds.append(contentsOf: PromptChunks.emptyChunk.0) }
            let batch = 2 * n + (weighted ? 1 : 0)
            let hidden = encoder(MLXArray(allIds, [batch, SD15.maxTokens]), clipSkip: clipSkip)
            var parts = batch == 1 ? [hidden] : split(hidden, parts: batch, axis: 0)
            if weighted {
                let empty = parts[batch - 1]
                let allWeights = uncond.weights + cond.weights
                for k in 0..<(2 * n) where allWeights[k].contains(where: { abs($0 - 1) > 0.001 }) {
                    let w = MLXArray(allWeights[k], [1, SD15.maxTokens, 1]).asType(parts[k].dtype)
                    parts[k] = empty + (parts[k] - empty) * w
                }
            }
            // Join the chunks along the token axis: [1, 77·n, 768] each.
            let u = n == 1 ? parts[0] : concatenated(Array(parts[0..<n]), axis: 1)
            let c = n == 1 ? parts[n] : concatenated(Array(parts[n..<(2 * n)]), axis: 1)
            context = concatenated([u, c], axis: 0)
            eval(context)
        }
        Memory.clearCache()

        // Tell the app how many layers of each LoRA were applied (UNet + text encoder).
        for lora in loras {
            let u = unetReports.first { $0.name == lora.name }
            let t = textReports.first { $0.name == lora.name }
            let applied = (u?.applied ?? 0) + (t?.applied ?? 0)
            let total = (u?.total ?? 0) + (t?.total ?? 0)
            continuation.yield(.loraReport(name: lora.name, applied: applied, total: total))
        }
        return context
    }

    func loadTokenizer() throws -> CLIPTokenizer {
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

    func current() -> (SD15UNet, SD15VAE, URL)? {
        lock.lock(); defer { lock.unlock() }
        guard let u = unet, let v = vae, let f = folder else { return nil }
        return (u, v, f)
    }

    func currentKey() -> String? {
        lock.lock(); defer { lock.unlock() }
        return loadedKey
    }

    func setCancel(_ value: Bool) {
        lock.lock(); cancelRequested = value; lock.unlock()
    }

    func isCancelled() -> Bool {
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

extension MLXEngine {
    /// Unloads every model part (UNet, VAE, text encoders, LoRAs) on the engine's own
    /// queue and returns only when that has finished (used before upscaling).
    func unloadAndWait() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                self.unloadOnQueue()
                cont.resume()
            }
        }
    }
}
