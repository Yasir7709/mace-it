import Foundation
import CoreGraphics
import MLX
import MLXNN
import os

/// A UNet the samplers can call (SD 1.5 directly, SDXL with its extra conditioning).
protocol DenoiserUNet {
    func predict(_ x: MLXArray, timestep: Double, context: MLXArray) -> MLXArray
    /// Prompt only (no negative half): used when CFG is 1, which halves the work.
    func predictCond(_ x: MLXArray, timestep: Double, context: MLXArray) -> MLXArray
}

extension SD15UNet: DenoiserUNet {
    func predict(_ x: MLXArray, timestep: Double, context: MLXArray) -> MLXArray {
        self(x, timestep: timestep, context: context)
    }
    func predictCond(_ x: MLXArray, timestep: Double, context: MLXArray) -> MLXArray {
        self(x, timestep: timestep, context: context)
    }
}

/// SDXL UNet + the per-image "added" embedding (pooled text + size ids),
/// rows ordered like the context: [negative, prompt].
struct XLDenoiser: DenoiserUNet {
    let unet: SDXLUNet
    let added: MLXArray
    func predict(_ x: MLXArray, timestep: Double, context: MLXArray) -> MLXArray {
        unet(x, timestep: timestep, context: context, added: added)
    }
    func predictCond(_ x: MLXArray, timestep: Double, context: MLXArray) -> MLXArray {
        let cond = added.dim(0) >= 2 ? split(added, parts: 2, axis: 0)[1] : added
        return unet(x, timestep: timestep, context: context, added: cond)
    }
}

/// What the MLX engine keeps for a loaded SDXL model.
final class SDXLState {
    /// nil while it's been freed to make room (reloaded for the next image).
    var unet: SDXLUNet? {
        didSet { unetPatched = false }
    }
    /// The UNet in memory has the Inpaint Pro patch added (never used for normal images).
    var unetPatched = false
    /// LoRA layer counts of the text encoders (combined with the UNet's in Info).
    var textReports: [SD15LoRA.Report] = []
    /// The last text encoding (same prompt, negative, CLIP skip and LoRAs → reused).
    var textCacheKey = ""
    var textCache: (context: MLXArray, pooled: MLXArray)?
    /// The last encoded edit picture (same picture and size → reused).
    var imageCacheKey = ""
    var imageCache: MLXArray?
    let folder: URL
    let bits: Int
    let inChannels: Int
    let keepResident: Bool
    /// LoRA files currently read (key) and the set attached to `unet`.
    var loraKey = ""
    var unetLoRAKey = ""
    var loraArrays: [String: [String: MLXArray]] = [:]
    var unetReports: [SD15LoRA.Report] = []

    init(folder: URL, bits: Int, inChannels: Int, keepResident: Bool) {
        self.folder = folder
        self.bits = bits
        self.inChannels = inChannels
        self.keepResident = keepResident
    }
}

extension MLXEngine {

    /// The bundled tiny decoder (nil if missing); loaded once on the engine queue.
    func tinyDecoder(sdxl: Bool) -> TinyDecoder? {
        if let t = tinyDecoders[sdxl] { return t }
        if tinyMissing.contains(sdxl) { return nil }
        if let t = TinyDecoder.load(sdxl: sdxl) {
            tinyDecoders[sdxl] = t
            return t
        }
        tinyMissing.insert(sdxl)
        return nil
    }

    func xlState() -> SDXLState? {
        lock.lock(); defer { lock.unlock() }
        return xl
    }

    // MARK: Memory

    static func gigabytes(_ bytes: Double) -> String { String(format: "%.1f GB", bytes / 1e9) }

    /// Throws a friendly message (instead of being killed by iOS) when less than
    /// `needed` bytes are available to the app right now.
    static func checkMemory(_ needed: Double, for what: String) throws {
        let available = Double(os_proc_available_memory())
        guard available > 0 else { return }   // unknown (e.g. simulator): just try
        if available < needed {
            throw MLXEngineError.friendly("Not enough free memory to \(what): it needs about \(gigabytes(needed)), and the app can use \(gigabytes(available)) right now. Close other apps, pick a smaller size (768×768), or convert the model as Small (4-bit).")
        }
    }

    /// UNet working memory for one SDXL image (with guidance, bounded attention).
    static func xlSamplingMemory(width: Int, height: Int) -> Double {
        let scale = Double(width * height) / Double(1024 * 1024)
        return 0.8e9 * scale + 0.4e9
    }

    static func filesSize(_ urls: [URL]) -> Double {
        urls.reduce(0.0) { $0 + Double(AppPaths.sizeOfItem(at: $1)) }
    }

    /// Loads converted files into a module without changing quantized (integer) arrays.
    /// `extract` names are taken out first and returned (e.g. the text projection).
    @discardableResult
    static func loadInto(_ module: Module, files: [URL], what: String, floatType: DType,
                         extract: [String] = [], onlyPrefixes: [String]? = nil) throws -> [String: MLXArray] {
        var weights: [String: MLXArray] = [:]
        for url in files {
            for (k, v) in try loadArrays(url: url) {
                if let p = onlyPrefixes, !p.contains(where: { k.hasPrefix($0) }) { continue }
                let isFloat = v.dtype == .float16 || v.dtype == .float32 || v.dtype == .bfloat16
                weights[k] = (isFloat && v.dtype != floatType) ? v.asType(floatType) : v
            }
        }
        var extracted: [String: MLXArray] = [:]
        for name in extract {
            if let v = weights.removeValue(forKey: name) { extracted[name] = v }
        }
        do {
            try module.update(parameters: ModuleParameters.unflattened(weights), verify: [.all])
        } catch {
            throw MLXEngineError.friendly("The converted \(what) doesn't match SDXL (\(error.localizedDescription)). Delete the model and import it again.")
        }
        for (_, array) in module.parameters().flattened() { eval(array) }
        for (_, array) in extracted { eval(array) }
        return extracted
    }

    // MARK: Loading

    func loadXL(folder: URL, key: String, keepResident: Bool) throws {
        let info = MLXModelInfo.read(folder: folder)
        guard info.unetBits == 4 || info.unetBits == 8, !SDXLConverter.files(.unet, in: folder).isEmpty else {
            throw MLXEngineError.friendly("This SDXL model hasn't been converted completely. Delete it and import the .safetensors file again.")
        }
        let state = SDXLState(folder: folder, bits: info.unetBits, inChannels: info.inChannels, keepResident: keepResident)
        state.unet = try MLXEngine.loadXLUNet(state)
        lock.lock()
        xl = state
        self.folder = folder
        loadedKey = key
        lock.unlock()
    }

    static func loadXLUNet(_ state: SDXLState) throws -> SDXLUNet {
        let shards = SDXLConverter.files(.unet, in: state.folder)
        try checkMemory(filesSize(shards) * 1.05 + 0.3e9, for: "load the SDXL UNet")
        Memory.clearCache()
        let unet = SDXLUNet(inChannels: state.inChannels, bits: state.bits)
        try loadInto(unet, files: shards, what: "UNet", floatType: .float16)
        state.unetLoRAKey = ""
        return unet
    }

    /// The VAE in fp32 (SDXL's VAE gives black / NaN images in fp16).
    static func loadXLVAE(_ state: SDXLState) throws -> SD15VAE {
        let files = SDXLConverter.files(.vae, in: state.folder)
        guard !files.isEmpty else {
            throw MLXEngineError.friendly("The converted VAE is missing. Delete the model and import it again.")
        }
        try checkMemory(filesSize(files) + 0.9e9, for: "run the SDXL VAE")
        let vae = SD15VAE()
        vae.scale = SDXL.vaeScale
        // fp16 weights; decodeMixed switches single stages to fp32 only when needed.
        try loadInto(vae, files: files, what: "VAE", floatType: .float16)
        return vae
    }

    /// Only the decoder half of the VAE (fp16 weights), for decoding.
    static func loadXLVAEDecoder(_ state: SDXLState) throws -> VAEDecoderPart {
        let files = SDXLConverter.files(.vae, in: state.folder)
        guard !files.isEmpty else {
            throw MLXEngineError.friendly("The converted VAE is missing. Delete the model and import it again.")
        }
        try checkMemory(filesSize(files) * 0.7 + 0.3e9, for: "load the SDXL image decoder")
        let part = VAEDecoderPart()
        try loadInto(part, files: files, what: "VAE decoder", floatType: .float16,
                     onlyPrefixes: ["decoder.", "post_quant_conv."])
        return part
    }

    /// Frees everything SDXL keeps between steps before the VAE decode: the UNet (with
    /// its attached LoRA paths) and the LoRA files read for it. The text encoders only
    /// live inside encodeTextXL, so they're already gone. Then MLX's cache is emptied.
    static func unloadXLForDecode(_ state: SDXLState) {
        state.unet = nil
        state.unetLoRAKey = ""
        state.unetReports = []
        state.loraArrays = [:]
        state.loraKey = ""          // forces the LoRA files to be read again next image
        Memory.clearCache()
    }

    /// Memory cache limit while SDXL runs: small, so freed buffers go back to iOS.
    static let xlCacheLimit: Int = 32 * 1024 * 1024
    /// The normal cache limit (same as MLXEngine.configureMemory).
    static let normalCacheLimit: Int = 256 * 1024 * 1024

    /// Decode tile (in latents: 64 = 512 px, 32 = 256 px, 16 = 128 px) from the memory
    /// the app has right now: 256 px tiles under about 2.5 GB free, 512 px otherwise,
    /// 128 px only when memory is very low.
    static func xlDecodeTile(available: Double) -> Int? {
        if available <= 0 { return 32 }            // unknown (simulator): play safe
        if available >= 2.5e9 { return 64 }
        if available >= 0.9e9 { return 32 }
        if available >= 0.45e9 { return 16 }
        return nil
    }

    /// Decodes with tiles sized from free memory; checks memory again before deciding.
    func xlDecodeTiled(_ latents: MLXArray, decode: @escaping (MLXArray) -> MLXArray) throws -> CGImage? {
        Memory.clearCache()
        let available = Double(os_proc_available_memory())
        guard let tile = MLXEngine.xlDecodeTile(available: available) else {
            throw MLXEngineError.friendly("Not enough free memory to decode the image (\(MLXEngine.gigabytes(available)) free). Close other apps and use “Finish last image” when the app asks.")
        }
        PendingDecode.note("decoding with \(tile * 8) px tiles: \(MLXEngine.gigabytes(available)) free")
        let out = VAETiler.decodeTiles(latents, tile: tile, overlap: max(4, tile / 4), run: decode)
        return MLXImage.toCGImage(pixels: out.pixels, width: out.width, height: out.height)
    }

    /// Free memory the whole-image decode needs (fp16 with fp32 stages): never under 3 GB.
    static func xlWholeDecodeNeed(_ latents: MLXArray) -> Double {
        let pixels = Double(latents.dim(1) * latents.dim(2) * 64)
        return max(3.0e9, pixels * 128 * 4 * 4 + 0.4e9)
    }

    /// Decodes the whole image in one go when there's enough free memory (fastest), else in
    /// tiles sized from free memory. Returns the image and whether tiles were used.
    func xlDecodeAuto(_ latents: MLXArray, decoder: VAEDecoderPart, allowWhole: Bool) throws -> (CGImage?, Bool) {
        Memory.clearCache()
        let available = Double(os_proc_available_memory())
        if allowWhole && available > MLXEngine.xlWholeDecodeNeed(latents) {
            PendingDecode.note("decoding in one go: \(MLXEngine.gigabytes(available)) free")
            let (image, _) = decoder.decodeMixed(latents)
            return (MLXImage.toCGImage(image), false)
        }
        return (try xlDecodeTiled(latents) { decoder.decodeMixed($0).0 }, true)
    }

    /// After the first pass of an Extend: keep the UNet (and its LoRAs) for the seam pass
    /// instead of loading it again, when there's plenty of memory left with it loaded.
    static func canKeepUNetForSeam() -> Bool {
        let available = Double(os_proc_available_memory())
        return available > 3.5e9
    }

    // MARK: LoRAs

    /// Reads the LoRA files when the set changes (kept for the text encoders).
    func readXLLoRAs(_ state: SDXLState, loras: [LoRASelection],
                     continuation: AsyncStream<GenerationEvent>.Continuation) {
        let key = loras.map { "\($0.fileURL.path)#\($0.weight)" }.sorted().joined(separator: "|")
        if key == state.loraKey { return }
        var arrays: [String: [String: MLXArray]] = [:]
        for lora in loras {
            do {
                arrays[lora.fileURL.path] = try loadArrays(url: lora.fileURL)
            } catch {
                continuation.yield(.notice("LoRA “\(lora.name)” couldn't be read and was skipped."))
            }
        }
        state.loraArrays = arrays
        state.loraKey = key
    }

    func xlLoRASets(_ state: SDXLState, _ loras: [LoRASelection]) -> [(name: String, arrays: [String: MLXArray], weight: Double)] {
        loras.compactMap { lora in
            guard let a = state.loraArrays[lora.fileURL.path] else { return nil }
            return (lora.name, a, lora.weight)
        }
    }

    /// Attaches (or clears) the UNet LoRA paths when the set changed. Instant: no reload.
    func attachXLUNetLoRAs(_ state: SDXLState, unet: SDXLUNet, loras: [LoRASelection],
                           continuation: AsyncStream<GenerationEvent>.Continuation) {
        if state.unetLoRAKey == state.loraKey && !(state.unetLoRAKey.isEmpty && !loras.isEmpty) { return }
        let reports = SDXLLoRA.attach(xlLoRASets(state, loras), part: .unet, layers: unet.loraLayers())
        state.unetReports = reports
        state.unetLoRAKey = state.loraKey
        for r in reports where r.applied == 0 && r.total > 0 {
            continuation.yield(.notice("LoRA “\(r.name)” didn't match this SDXL model's UNet (it may be for another base model)."))
        }
    }

    // MARK: Text

    /// Second encoder pads with 0 after the end token (the first encoder pads with the end token).
    static func secondEncoderIds(_ ids: [Int32]) -> [Int32] {
        var out = ids
        let n = SD15.maxTokens
        for row in 0..<(ids.count / n) {
            var ended = false
            for i in 0..<n {
                let k = row * n + i
                if ended { out[k] = 0; continue }
                if i > 0 && ids[k] == Int32(SD15.eosToken) { ended = true }
            }
        }
        return out
    }

    static func eosIndex(_ ids: [Int32], row: Int) -> Int {
        let n = SD15.maxTokens
        for i in 1..<n where ids[row * n + i] == Int32(SD15.eosToken) { return i }
        return n - 1
    }

    /// Both text encoders, one after the other (each freed right after use).
    /// Returns context [2, 77·n, 2048] and pooled [2, 1280] (rows: negative, prompt).
    func encodeTextXL(_ state: SDXLState, uncond: PromptChunks, cond: PromptChunks, clipSkip: Int,
                      loras: [LoRASelection],
                      continuation: AsyncStream<GenerationEvent>.Continuation) throws -> (MLXArray, MLXArray) {
        let f1 = SDXLConverter.files(.text1, in: state.folder)
        let f2 = SDXLConverter.files(.text2, in: state.folder)
        guard !f1.isEmpty, !f2.isEmpty else {
            throw MLXEngineError.friendly("The converted text encoders are missing. Delete the model and import it again.")
        }
        let sets = xlLoRASets(state, loras)
        let n = cond.ids.count
        let weighted = cond.hasWeights || uncond.hasWeights
        var ids1: [Int32] = []
        for chunk in uncond.ids + cond.ids { ids1.append(contentsOf: chunk) }
        if weighted { ids1.append(contentsOf: PromptChunks.emptyChunk.0) }
        let batch = 2 * n + (weighted ? 1 : 0)
        let ids2 = MLXEngine.secondEncoderIds(ids1)
        // SDXL always uses the second-to-last layer (= "CLIP skip 2"); 3+ goes deeper.
        let skip = max(1, clipSkip - 1)
        var reports1: [SD15LoRA.Report] = []
        var reports2: [SD15LoRA.Report] = []

        let h1: MLXArray
        do {
            try MLXEngine.checkMemory(MLXEngine.filesSize(f1) * 1.2 + 0.3e9, for: "load the first text encoder")
            let te1 = XLCLIPTextModel(second: false, bits: SDXL.textBits)
            try MLXEngine.loadInto(te1, files: f1, what: "text encoder 1", floatType: .float16)
            if !sets.isEmpty { reports1 = SDXLLoRA.attach(sets, part: .text1, layers: te1.loraLayers()) }
            h1 = te1(MLXArray(ids1, [batch, SD15.maxTokens]), skip: skip, wantFinal: false).hidden
            eval(h1)
        }
        Memory.clearCache()
        if isCancelled() { throw CancellationError() }

        let h2: MLXArray
        let pooled: MLXArray
        do {
            try MLXEngine.checkMemory(MLXEngine.filesSize(f2) * 1.2 + 0.4e9, for: "load the second text encoder")
            let te2 = XLCLIPTextModel(second: true, bits: SDXL.textBits)
            let extra = try MLXEngine.loadInto(te2, files: f2, what: "text encoder 2", floatType: .float16,
                                               extract: [SDXLKeyMap.textProjectionName])
            guard let projection = extra[SDXLKeyMap.textProjectionName] else {
                throw MLXEngineError.friendly("The second text encoder has no text projection. Delete the model and import it again.")
            }
            if !sets.isEmpty { reports2 = SDXLLoRA.attach(sets, part: .text2, layers: te2.loraLayers()) }
            let out = te2(MLXArray(ids2, [batch, SD15.maxTokens]), skip: skip, wantFinal: true)
            h2 = out.hidden
            let final = out.final ?? out.hidden
            // Pooled text: the end token of the FIRST chunk of each prompt, projected.
            let rows = [MLXEngine.eosIndex(ids2, row: 0), n * SD15.maxTokens + MLXEngine.eosIndex(ids2, row: n)]
            let flat = final.reshaped([batch * SD15.maxTokens, SDXL.te2Hidden])
            let picked = take(flat, MLXArray(rows.map { Int32($0) }, [2]), axis: 0)
            pooled = matmul(picked, projection.asType(picked.dtype))
            eval(h2, pooled)
        }
        Memory.clearCache()

        let hidden = concatenated([h1, h2.asType(h1.dtype)], axis: -1)   // [batch, 77, 2048]
        var parts = batch == 1 ? [hidden] : split(hidden, parts: batch, axis: 0)
        if weighted {
            let empty = parts[batch - 1]
            let allWeights = uncond.weights + cond.weights
            for k in 0..<(2 * n) where allWeights[k].contains(where: { abs($0 - 1) > 0.001 }) {
                let w = MLXArray(allWeights[k], [1, SD15.maxTokens, 1]).asType(parts[k].dtype)
                parts[k] = empty + (parts[k] - empty) * w
            }
        }
        let u = n == 1 ? parts[0] : concatenated(Array(parts[0..<n]), axis: 1)
        let c = n == 1 ? parts[n] : concatenated(Array(parts[n..<(2 * n)]), axis: 1)
        let context = concatenated([u, c], axis: 0)
        eval(context)

        // The LoRA layer counts are reported after the UNet's LoRAs are attached (sampleXL).
        state.textReports = reports1 + reports2
        return (context, pooled)
    }

    // MARK: VAE (fp32, always tiled)

    /// Whole picture in one go when there's enough free memory (encoding runs before the
    /// UNet is loaded, so there usually is); 512 px tiles only when memory is low.
    func xlEncode(_ pixels: [Float], width: Int, height: Int, vae: SD15VAE) -> MLXArray {
        xlEncodeReport(pixels, width: width, height: height, vae: vae).latents
    }

    func xlEncodeReport(_ pixels: [Float], width: Int, height: Int, vae: SD15VAE) -> (latents: MLXArray, tiled: Bool) {
        let need = Double(width * height) * 128 * 4 * 5 + 0.4e9
        let available = Double(os_proc_available_memory())
        if available > need && pixels.count == width * height * 3 {
            let x = MLXArray(pixels, [1, height, width, 3]).asType(.float32)
            let latents = vae.encode(x).asType(.float16)
            eval(latents)
            return (latents, false)
        }
        let latents = VAETiler.encode(pixels, width: width, height: height, vae: vae, dtype: .float32)
        eval(latents)
        return (latents, true)
    }

    /// Whole image at once when memory allows (fastest), otherwise 512 px tiles.
    /// fp16 with fp32 only for stages that would overflow (see decodeMixed).
    func xlDecode(_ latents: MLXArray, vae: SD15VAE) -> CGImage? {
        let pixels = Double(latents.dim(1) * latents.dim(2) * 64)
        let needWhole = pixels * 128 * 4 * 5 + 0.4e9     // worst case: fp32 at full size
        let available = Double(os_proc_available_memory())
        if available <= 0 || available > needWhole {
            let (image, _) = vae.decodeMixed(latents)
            return MLXImage.toCGImage(image)
        }
        let out = VAETiler.decode(latents, vae: vae, dtype: .float32, tile: 64, mixed: true)
        return MLXImage.toCGImage(pixels: out.pixels, width: out.width, height: out.height)
    }

    // MARK: Generating

    func runXL(_ request: GenerationRequest, continuation: AsyncStream<GenerationEvent>.Continuation) {
        guard let state = xlState() else {
            continuation.yield(.failed("The SDXL model isn't loaded. Please try again."))
            return
        }
        // Several images: one after another (SDXL is large; never batched).
        let count = max(1, min(4, request.batchCount))
        if count > 1 {
            for k in 0..<count {
                if isCancelled() { return }
                var single = request
                single.batchCount = 1
                single.seed = request.seed &+ UInt32(k)
                runXL(single, continuation: continuation)
            }
            return
        }
        let width = (request.width / 64) * 64, height = (request.height / 64) * 64
        guard width >= 512, height >= 512 else {
            continuation.yield(.failed("SDXL needs at least 512×512 (best at 1024×1024 or 832×1216)."))
            return
        }
        if request.hiresFix {
            continuation.yield(.notice("Hi-res fix is off for SDXL: it already makes high-resolution images."))
        }
        Memory.peakMemory = 0   // measure this image only
        // Small MLX cache while SDXL runs so freed memory really goes back to iOS.
        Memory.cacheLimit = MLXEngine.xlCacheLimit
        defer { Memory.cacheLimit = MLXEngine.normalCacheLimit }
        let keep = request.keepModelLoaded
        func free() -> String { MLXEngine.gigabytes(Double(os_proc_available_memory())) }

        PendingDecode.begin(PendingDecodeInfo(
            modelFolderName: state.folder.lastPathComponent, modelName: request.modelName, sdxl: true,
            width: width, height: height, prompt: request.prompt, negativePrompt: request.negativePrompt,
            steps: request.steps, cfgScale: request.cfgScale, sampler: request.sampler, seed: request.seed,
            clipSkip: request.clipSkip, createdAt: Date(), stages: ["start: \(free()) free"]))

        do {
            // 1) LoRA files (attached to the text encoders and UNet when they're loaded).
            var mark = Date()
            readXLLoRAs(state, loras: request.loras, continuation: continuation)
            PendingDecode.note("LoRA files read: \(free())")
            if !request.loras.isEmpty { continuation.yield(.timing(name: "LoRA files", seconds: Date().timeIntervalSince(mark))) }

            // 2) Text encoders → encode → free (reused when the prompt, negative, CLIP skip
            //    and LoRAs are the same as last time). Free the UNet first when it isn't kept,
            //    or when memory is too tight for both.
            mark = Date()
            let textKey = [request.prompt, request.negativePrompt, "\(request.clipSkip)", state.loraKey].joined(separator: "\u{1}")
            let context: MLXArray
            let pooled: MLXArray
            if textKey == state.textCacheKey, let cached = state.textCache {
                context = cached.context
                pooled = cached.pooled
                continuation.yield(.timing(name: "Text encoding (reused)", seconds: Date().timeIntervalSince(mark)))
            } else {
                let textNeed = MLXEngine.filesSize(SDXLConverter.files(.text2, in: state.folder)) * 1.2 + 0.5e9
                let available = Double(os_proc_available_memory())
                if state.unet != nil && (!keep || (available > 0 && available < textNeed)) {
                    state.unet = nil
                    Memory.clearCache()
                }
                PendingDecode.note("text encode start: \(free())")
                let tokenizer = try loadTokenizer()
                var cond = PromptChunks.make(request.prompt, tokenizer: tokenizer)
                var uncond = PromptChunks.make(request.negativePrompt, tokenizer: tokenizer)
                let chunkCount = max(cond.ids.count, uncond.ids.count)
                cond.pad(to: chunkCount)
                uncond.pad(to: chunkCount)
                (context, pooled) = try encodeTextXL(state, uncond: uncond, cond: cond, clipSkip: request.clipSkip,
                                                     loras: request.loras, continuation: continuation)
                PendingDecode.note("text encoded, encoders freed: \(free())")
                state.textCacheKey = textKey
                state.textCache = (context, pooled)
                continuation.yield(.timing(name: "Text encoding", seconds: Date().timeIntervalSince(mark)))
            }
            Memory.clearCache()
            if isCancelled() { PendingDecode.clear(); return }

            // 3) Edit Picture / painted area / inpainting: VAE encode now, then free it
            //    (before the UNet is loaded, so they're never in memory together).
            let lh = height / 8, lw = width / 8
            let seed = UInt64(request.seed)
            let isInpaintModel = state.inChannels == 9
            var originalPixels: [Float]? = nil
            var initLatents: MLXArray? = nil
            var pixelMask: [Float]? = nil
            var latentMask: MLXArray? = nil
            var softMask: MLXArray? = nil
            var inpaintExtras: MLXArray? = nil
            var inpaintFeature: MLXArray? = nil
            /// Whether the VAE used tiles anywhere in this image (Info).
            var vaeTiled = false
            if let input = request.inputImage {
                mark = Date()
                guard let pixels = MLXImage.toFloats(input, width: width, height: height) else {
                    continuation.yield(.failed("Couldn't prepare the photo for editing."))
                    PendingDecode.clear()
                    return
                }
                originalPixels = pixels
                PendingDecode.note("picture loaded \(width)×\(height): \(free())")
                if let mask = request.mask,
                   let pm = MLXImage.maskValues(mask, width: width, height: height),
                   let lm = MLXImage.maskValues(mask, width: lw, height: lh) {
                    pixelMask = pm
                    latentMask = MLXArray(lm.map { $0 > 0.02 ? Float(1) : Float(0) }, [1, lh, lw, 1]).asType(.float16)
                    // Soft (feathered) version for differential-diffusion blending.
                    if let soft = MLXImage.samplerMask(mask, pixelWidth: width, pixelHeight: height,
                                                          latentWidth: lw, latentHeight: lh, extend: request.isExtend) {
                        softMask = MLXArray(soft.map { max($0, 0) }, [1, lh, lw, 1]).asType(.float16)
                    }
                }
                PendingDecode.note("mask feathered: \(free())")
                let imageKey = MLXEngine.imageKey(input, width: width, height: height)
                let reuse: Bool = imageKey == state.imageCacheKey && state.imageCache != nil
                    && !isInpaintModel && request.inpaintPro == nil
                if reuse { initLatents = state.imageCache }
                continuation.yield(.timing(name: "Picture + mask prep", seconds: Date().timeIntervalSince(mark)))
                mark = Date()
                PendingDecode.note(reuse ? "VAE encode reused" : "VAE encode start: \(free())")
                if !reuse { try autoreleasepool {
                    let v = try MLXEngine.loadXLVAE(state)
                    let encoded = xlEncodeReport(pixels, width: width, height: height, vae: v)
                    initLatents = encoded.latents
                    if encoded.tiled { vaeTiled = true }
                    state.imageCacheKey = imageKey
                    state.imageCache = initLatents
                    if isInpaintModel {
                        let maskL = latentMask ?? MLXArray([Float](repeating: 1, count: lw * lh), [1, lh, lw, 1]).asType(.float16)
                        var masked = [Float](repeating: 0, count: width * height * 3)
                        for i in 0..<(width * height) {
                            let keepPixel: Float = (pixelMask.map { $0[i] < 0.5 } ?? false) ? 1 : 0
                            for k in 0..<3 { masked[i * 3 + k] = pixels[i * 3 + k] * keepPixel }
                        }
                        inpaintExtras = concatenated([maskL, xlEncode(masked, width: width, height: height, vae: v)], axis: -1)
                        eval(inpaintExtras!)
                    }
                    // Inpaint Pro (experimental): latents of the picture with the painted area
                    // blanked, for the inpaint head.
                    if !isInpaintModel, request.inpaintPro != nil, let maskL = latentMask {
                        var masked = [Float](repeating: 0, count: width * height * 3)
                        for i in 0..<(width * height) {
                            let keepPixel: Float = (pixelMask.map { $0[i] < 0.5 } ?? false) ? 1 : 0
                            for k in 0..<3 { masked[i * 3 + k] = pixels[i * 3 + k] * keepPixel }
                        }
                        let maskedLatents = xlEncode(masked, width: width, height: height, vae: v)
                        if let folder = request.inpaintPro {
                            do {
                                let head = try InpaintPro.loadHead(folder: folder)
                                inpaintFeature = InpaintPro.feature(head: head, mask: maskL, maskedLatents: maskedLatents)
                            } catch {
                                continuation.yield(.editReport("Standard (Inpaint Pro head couldn't be read: \(error.localizedDescription))"))
                            }
                        }
                    }
                } }
                PendingDecode.note("VAE encode done, VAE freed: \(free())")
                continuation.yield(.timing(name: reuse ? "Picture encoding (reused)" : (request.inpaintPro != nil ? "Picture encoding + Inpaint Pro head" : "Picture encoding"),
                                           seconds: Date().timeIntervalSince(mark)))
                Memory.clearCache()
            }

            // 4) Steps (first pass + light seam pass for Extend), shown as one counter.
            //    Extend: the new area is always made from fresh noise (strength 100 %).
            let editing = request.inputImage != nil
            let strength = request.isExtend ? ExtendTuning.strength : (editing ? min(1.0, max(0.05, request.strength)) : 1.0)
            let run1 = editing ? GenerationSettings.stepsRun(steps: request.steps, strength: strength) : request.steps
            let doSeam = request.isExtend && latentMask != nil && !isInpaintModel && inpaintFeature == nil
            let seamStrength = 0.3
            let run3 = doSeam ? GenerationSettings.stepsRun(steps: request.steps, strength: seamStrength) : 0
            let totalSteps = run1 + run3
            continuation.yield(.progress(step: 0, total: totalSteps, preview: nil))

            let noise = SD15Sampler.noise(shape: [1, lh, lw, SDXL.latentChannels], seed: seed).asType(.float16)
            guard let latents = try sampleXL(state, request: request, context: context, pooled: pooled,
                                             width: width, height: height, extras: inpaintExtras,
                                             strength: strength, initLatents: initLatents, noise: noise, seed: seed,
                                             mask: isInpaintModel ? nil : (softMask ?? latentMask),
                                             stepOffset: 0, totalSteps: totalSteps, continuation: continuation,
                                             inpaintPro: inpaintFeature.flatMap { (f: MLXArray) -> (URL, MLXArray)? in
                                                 request.inpaintPro.map { ($0, f) }
                                             })
            else { PendingDecode.clear(); return }
            eval(latents)
            PendingDecode.note("after sampling: \(free()) free")

            // 5) Before decoding: ALWAYS unload the UNet, its LoRA paths and the LoRA
            //    files (even with "Keep model in memory" on). The text encoders were
            //    already freed after encoding. They're reloaded for the next image.
            //    Keeping the UNet during decode got the app killed by iOS on 8 GB phones.
            PendingDecode.saveLatents(latents)
            // Extend with plenty of memory: the UNet stays for the seam pass (loaded once).
            let keepForSeam: Bool = doSeam && MLXEngine.canKeepUNetForSeam()
            if keepForSeam {
                PendingDecode.note("UNet kept for the seam pass: \(free()) free")
            } else {
                MLXEngine.unloadXLForDecode(state)
                PendingDecode.note("after full unload: \(free()) free")
            }

            // 6) Decode: tiny decoder ("Fast decode"), or the VAE decoder in tiles sized
            //    from free memory, fp16 with fp32 only for stages that would overflow.
            var result: CGImage? = nil
            if request.fastDecode, let tiny = tinyDecoder(sdxl: true) {
                result = tiny.image(latents)
            }
            if result == nil {
                try autoreleasepool {
                    let decoder = try MLXEngine.loadXLVAEDecoder(state)
                    let decoded = try xlDecodeAuto(latents, decoder: decoder, allowWhole: editing)
                    result = decoded.0
                    if decoded.1 { vaeTiled = true }
                }
                Memory.clearCache()
            }
            guard var image = result else {
                continuation.yield(.failed("Couldn't turn the result into an image."))
                return
            }
            PendingDecode.note("decoded: \(free()) free")

            // 7) Painted area / Extend: paste onto the original with soft edges.
            if latentMask != nil, let mask = request.mask, let original = request.inputImage {
                var generated = image
                if request.isExtend, let pm = pixelMask, let orig = originalPixels,
                   let matched = MLXImage.matchSeamColours(generated, original: orig, mask: pm, width: width, height: height) {
                    generated = matched
                }
                if let merged = MLXImage.composite(generated: generated, original: original, mask: mask,
                                                   feather: max(4, 0.012 * Double(min(width, height)))) {
                    image = merged
                }
                // Extend: redo only the band along the seam at low strength.
                if doSeam, let seamValues = MLXImage.seamBand(mask: mask, width: lw, height: lh),
                   let seamImage = MLXImage.grayImage(values: seamValues, width: lw, height: lh),
                   let px = MLXImage.toFloats(image, width: width, height: height) {
                    if isCancelled() { PendingDecode.clear(); return }
                    var x0: MLXArray? = nil
                    try autoreleasepool {
                        let v = try MLXEngine.loadXLVAE(state)
                        let encoded = xlEncodeReport(px, width: width, height: height, vae: v)
                        x0 = encoded.latents
                        if encoded.tiled { vaeTiled = true }
                    }
                    Memory.clearCache()
                    let seamMask = MLXArray(seamValues, [1, lh, lw, 1]).asType(.float16)
                    // The LoRA files were freed before decoding (unless the UNet was kept):
                    // read them again so the seam pass uses the same LoRAs.
                    readXLLoRAs(state, loras: request.loras, continuation: continuation)
                    let noise3 = SD15Sampler.noise(shape: [1, lh, lw, SDXL.latentChannels], seed: seed &+ 2).asType(.float16)
                    guard let latents3 = try sampleXL(state, request: request, context: context, pooled: pooled,
                                                      width: width, height: height, extras: nil,
                                                      strength: seamStrength, initLatents: x0, noise: noise3, seed: seed &+ 2,
                                                      mask: seamMask, stepOffset: run1, totalSteps: totalSteps,
                                                      continuation: continuation, showPreviews: false)
                    else { PendingDecode.clear(); return }
                    eval(latents3)
                    MLXEngine.unloadXLForDecode(state)
                    var seamed: CGImage? = nil
                    try autoreleasepool {
                        let decoder = try MLXEngine.loadXLVAEDecoder(state)
                        let decoded = try xlDecodeAuto(latents3, decoder: decoder, allowWhole: true)
                        seamed = decoded.0
                        if decoded.1 { vaeTiled = true }
                    }
                    Memory.clearCache()
                    if let s = seamed, let merged = MLXImage.composite(generated: s, original: image, mask: seamImage, feather: 8) {
                        image = merged
                    }
                }
            }
            // The UNet is already unloaded here; with "Keep model in memory" on it's
            // reloaded at the start of the next image's sampling (a few seconds).
            if keepForSeam && state.unet != nil {
                MLXEngine.unloadXLForDecode(state)      // seam pass skipped: free it now
            }
            Memory.clearCache()
            continuation.yield(.memory(peakBytes: Int64(Memory.peakMemory)))
            if editing {
                continuation.yield(.tiledVAE(on: vaeTiled))
            }
            continuation.yield(.finished(image))
            PendingDecode.clear()
        } catch is CancellationError {
            PendingDecode.clear()
            return
        } catch {
            PendingDecode.clear()
            if isCancelled() { return }
            continuation.yield(.failed(MLXEngineError.wrap(error).localizedDescription))
        }
    }

    /// Inpaint Pro (experimental): adds the Fooocus patch to the UNet and checks every
    /// layer. If anything doesn't fit, a clean UNet is loaded and Standard is used instead.
    func patchInpaintPro(_ state: SDXLState, unet: SDXLUNet, folder: URL,
                         continuation: AsyncStream<GenerationEvent>.Continuation) throws -> SDXLUNet {
        continuation.yield(.notice("Inpaint Pro: patching the model (experimental)…"))
        let patchStart = Date()
        defer { continuation.yield(.timing(name: "Inpaint Pro patch", seconds: Date().timeIntervalSince(patchStart))) }
        do {
            let name = state.folder.lastPathComponent
            PendingDecode.note("Inpaint Pro patch start: \(MLXEngine.freeText())")
            let report = try InpaintPro.apply(folder: folder, to: unet, isCancelled: { self.isCancelled() },
                                              progress: { (p: Double) in
                continuation.yield(.status("Preparing Inpaint Pro for \(name)… \(Int(p * 100))%"))
            })
            PendingDecode.note("Inpaint Pro patch done: \(MLXEngine.freeText())")
            if report.ok {
                state.unetPatched = true
                // Saved once, so next time it loads like a normal model.
                let saved: Bool = InpaintPro.saveReady(unet, for: state)
                continuation.yield(.editReport("Inpaint Pro · head OK · " + report.summary + (saved ? " · saved for next time" : "")))
                return unet
            }
            let bad = report.unmatched.count + report.mismatched.count
            continuation.yield(.notice("Inpaint Pro isn't compatible yet (\(bad) layers unmatched). Standard was used."))
            continuation.yield(.editReport("Standard (Inpaint Pro fell back) · " + report.summary + (report.details.isEmpty ? "" : "\n" + report.details)))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            continuation.yield(.notice("Inpaint Pro couldn't be applied: \(error.localizedDescription). Standard was used."))
            continuation.yield(.editReport("Standard (Inpaint Pro failed: \(error.localizedDescription))"))
        }
        // Partly patched: throw it away and load a clean one.
        state.unet = nil
        state.unetLoRAKey = ""
        Memory.clearCache()
        let clean = try MLXEngine.loadXLUNet(state)
        state.unet = clean
        return clean
    }

    /// One SDXL sampling pass. The UNet and its wrapper only live inside this function,
    /// so once it returns, setting `state.unet = nil` really frees the UNet's memory.
    func sampleXL(_ state: SDXLState, request: GenerationRequest, context: MLXArray, pooled: MLXArray,
                  width: Int, height: Int, extras: MLXArray?, strength: Double, initLatents: MLXArray?,
                  noise: MLXArray, seed: UInt64, mask: MLXArray?, stepOffset: Int, totalSteps: Int,
                  continuation: AsyncStream<GenerationEvent>.Continuation,
                  showPreviews: Bool = true,
                  inpaintPro: (URL, MLXArray)? = nil) throws -> MLXArray? {
        // A patched UNet is never used for a normal image: reload it clean.
        if state.unetPatched && inpaintPro == nil {
            state.unet = nil
            state.unetLoRAKey = ""
            Memory.clearCache()
        }
        // Inpaint Pro: the ready patched UNet from disk (built once per model) is loaded
        // like a normal model, instead of patching again.
        if inpaintPro != nil && !state.unetPatched, let ready = InpaintProBuilder.preparedShards(state.folder) {
            state.unet = nil
            state.unetLoRAKey = ""
            Memory.clearCache()
            let loadStart = Date()
            PendingDecode.note("Inpaint Pro UNet load start: \(MLXEngine.freeText())")
            let u = SDXLUNet(inChannels: state.inChannels, bits: state.bits)
            do {
                try MLXEngine.loadInto(u, files: ready, what: "Inpaint Pro UNet", floatType: .float16)
                state.unet = u
                state.unetPatched = true
                continuation.yield(.editReport("Inpaint Pro · head OK · prepared model (" + InpaintProBuilder.summary(state.folder) + ")"))
            } catch {
                InpaintProBuilder.deletePrepared(state.folder)      // broken: prepare it again
                continuation.yield(.notice("The prepared Inpaint Pro model couldn't be read; Standard was used. Prepare it again in Models › Editing."))
            }
            PendingDecode.note("Inpaint Pro UNet loaded: \(MLXEngine.freeText())")
            continuation.yield(.timing(name: "Inpaint Pro UNet load", seconds: Date().timeIntervalSince(loadStart)))
        }
        var unet: SDXLUNet
        if let u = state.unet {
            unet = u
        } else {
            let loadStart = Date()
            PendingDecode.note("UNet load start: \(MLXEngine.freeText())")
            unet = try MLXEngine.loadXLUNet(state)
            PendingDecode.note("UNet loaded: \(MLXEngine.freeText())")
            state.unet = unet
            continuation.yield(.timing(name: "UNet load", seconds: Date().timeIntervalSince(loadStart)))
        }
        unet.inpaint.feature = nil
        // Inpaint Pro is never patched at run time (that needed too much memory): only the
        // prepared UNet is used; without it this picture uses Standard.
        if let (_, feature) = inpaintPro {
            if state.unetPatched {
                unet.inpaint.feature = feature
            } else {
                continuation.yield(.editReport("Standard (Inpaint Pro isn't prepared for this model yet)"))
            }
        }
        attachXLUNetLoRAs(state, unet: unet, loras: request.loras, continuation: continuation)
        PendingDecode.note("LoRAs applied, sampling starts: \(MLXEngine.freeText())")
        // LoRA layers really applied (UNet + text encoders), the same in every path.
        for lora in request.loras {
            let all = (state.unetReports + state.textReports).filter { $0.name == lora.name }
            continuation.yield(.loraReport(name: lora.name,
                                           applied: all.reduce(0) { $0 + $1.applied },
                                           total: all.reduce(0) { $0 + $1.total }))
        }
        try MLXEngine.checkMemory(MLXEngine.xlSamplingMemory(width: width, height: height),
                                  for: "make a \(width)×\(height) SDXL image")
        let added = unet.addedEmbedding(pooled: pooled.asType(.float16), width: width, height: height)
        eval(added)
        let denoiser = XLDenoiser(unet: unet, added: added)
        let wantPreview = showPreviews && request.previewEvery > 0
        let latents = samplePass(unet: denoiser, context: context, extras: extras,
                                 sampler: request.sampler, steps: request.steps, strength: strength,
                                 initLatents: initLatents, noise: noise, seed: seed,
                                 cfg: Float(request.cfgScale), mask: mask,
                                 stepOffset: stepOffset, totalSteps: totalSteps,
                                 previewEvery: wantPreview ? request.previewEvery : 0,
                                 tiny: wantPreview ? tinyDecoder(sdxl: true) : nil,
                                 continuation: continuation)
        if isCancelled() { return nil }
        return latents
    }
}

extension MLXEngine {
    /// "Finish last image": decodes the latents saved before the app was closed, with
    /// everything else unloaded first and small tiles if memory is tight.
    func decodePending(_ info: PendingDecodeInfo) async throws -> CGImage {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<CGImage, Error>) in
            queue.async {
                self.unloadOnQueue()
                do {
                    guard let latents = try loadArrays(url: PendingDecode.latentsURL)["latents"] else {
                        throw MLXEngineError.friendly("The saved image data is missing.")
                    }
                    let folder = AppPaths.modelsFolder.appendingPathComponent(info.modelFolderName)
                    let state = SDXLState(folder: folder, bits: 4, inChannels: 4, keepResident: false)
                    var image: CGImage? = nil
                    try autoreleasepool {
                        let decoder = try MLXEngine.loadXLVAEDecoder(state)
                        image = try self.xlDecodeTiled(latents.asType(.float16)) { decoder.decodeMixed($0).0 }
                    }
                    Memory.clearCache()
                    guard let result = image else { throw MLXEngineError.friendly("Couldn't turn the saved data into an image.") }
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: MLXEngineError.wrap(error))
                }
            }
        }
    }
}
