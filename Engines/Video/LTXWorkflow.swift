import Foundation

/// "When prompt is empty" (Animate / Extend).
enum VideoEmptyPrompt: String, Codable, CaseIterable, Hashable {
    case writeFromPicture, ltxEnhancer, none

    var title: String {
        switch self {
        case .writeFromPicture: return "Write it from the picture"
        case .ltxEnhancer: return "Use LTX prompt enhancer (slower, +1–2 min)"
        case .none: return "Animate with no prompt"
        }
    }
}

/// Video settings (nothing locked): global default, and per character.
struct VideoSettings: Codable, Hashable {
    var duration: Int = 5
    var fps: Int = 24
    /// Quality = megapixels: 0.5 fast / 0.9 default / 1.2 high.
    var megapixels: Double = 0.9
    var sound: Bool = true
    var strength: Double = 0.7
    /// First-frame strength for Extend (smooth join).
    var extendStrength: Double = 0.9
    var randomSeed: Bool = true
    var fixedSeed: Int = 1
    var negative: String = VideoSettings.defaultNegative
    var sampler: String = "euler_ancestral"
    var sigmas1: String = VideoSettings.defaultSigmas1
    var sigmas2: String = VideoSettings.defaultSigmas2
    var emptyPrompt: VideoEmptyPrompt = .writeFromPicture
    /// "Improve my video prompt" (nil = on) and "First-frame strength: Auto" (nil = on).
    var improvePrompt: Bool? = nil
    /// The video model (nil = Wan 2.2) and the Wan 2.2 values.
    var engineRaw: String? = nil
    var wan: WanSettings? = nil
    /// Video LoRAs on the Cloud GPU that are on (file → strength 0.0–1.5).
    var loras: [String: Double]? = nil

    var videoLoRAs: [String: Double] {
        get { loras ?? [:] }
        set { loras = newValue.isEmpty ? nil : newValue }
    }

    /// The enabled LoRAs, sorted by name.
    var loraList: [(name: String, strength: Double)] {
        videoLoRAs.keys.sorted().map { (k: String) -> (name: String, strength: Double) in (k, videoLoRAs[k] ?? 0.5) }
    }
    var autoStrength: Bool? = nil

    var improve: Bool {
        get { improvePrompt ?? true }
        set { improvePrompt = newValue }
    }

    var strengthAuto: Bool {
        get { autoStrength ?? true }
        set { autoStrength = newValue }
    }

    static var defaultNegative: String { RulesStore.shared.text("video.ltx.negative") }
    static let defaultSigmas1 = "1.0, 0.99375, 0.9875, 0.98125, 0.975, 0.909375, 0.725, 0.421875, 0.0"
    static let defaultSigmas2 = "0.85, 0.7250, 0.4219, 0.0"

    var qualityTitle: String {
        if megapixels <= 0.6 { return "Fast" }
        if megapixels >= 1.1 { return "High" }
        return "Default"
    }

    /// The global default (Settings › Video).
    static var global: VideoSettings {
        get {
            guard let d = UserDefaults.standard.data(forKey: "video.settings"),
                  let s = try? JSONDecoder().decode(VideoSettings.self, from: d) else { return VideoSettings() }
            return s
        }
        set {
            if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: "video.settings") }
        }
    }

    /// A character's own settings, else the global default.
    static func forCharacter(_ c: ChatCharacter?) -> VideoSettings { c?.videoSettings ?? global }
}

/// One LTX-2.5 job (image-to-video with sound), built exactly like the tested workflow.
struct LTXJob {
    var imageName: String
    var aspectOption: String
    var prompt: String
    var useEnhancer: Bool
    var settings: VideoSettings
    var strength: Double
    var seed1: UInt32
    var seed2: UInt32
}

enum LTXWorkflow {
    static var unet: String { RulesStore.shared.text("model.ltx.unet") }
    static var textEncoder: String { RulesStore.shared.text("model.ltx.textEncoder") }
    static var enhancerEncoder: String { RulesStore.shared.text("model.ltx.enhancerEncoder") }
    static var videoVAE: String { RulesStore.shared.text("model.ltx.videoVAE") }
    static var audioVAE: String { RulesStore.shared.text("model.ltx.audioVAE") }
    static var upscaler: String { RulesStore.shared.text("model.ltx.upscaler") }
    static let modelName = "LTX-2.5 (uncensored, fp8)"

    /// Every node class the graph uses.
    static let nodes: [String] = [
        "LoadImage", "ResolutionSelector", "ResizeImageMaskNode", "LTXVPreprocess", "PrimitiveStringMultiline",
        "PrimitiveBoolean", "CLIPLoader", "TextGenerateLTX2Prompt", "ComfySwitchNode", "PreviewAny", "UNETLoader",
        "VAELoader", "LatentUpscaleModelLoader", "CLIPTextEncode", "PrimitiveInt", "ComfyMathExpression",
        "LTXVConditioning", "EmptyLTXVLatentVideo", "LTXVImgToVideoInplace", "LTXVEmptyLatentAudio",
        "LTXVConcatAVLatent", "LTXVDualCFGGuider", "KSamplerSelect", "RandomNoise", "ManualSigmas",
        "SamplerCustomAdvanced", "LTXVSeparateAVLatent", "LTXVLatentUpsampler", "VAEDecodeTiled",
        "LTXVAudioVAEDecode", "CreateVideo", "SaveVideo"]

    /// (node, input, file) for every model file.
    static let files: [(String, String, String)] = [
        ("UNETLoader", "unet_name", unet), ("CLIPLoader", "clip_name", textEncoder),
        ("CLIPLoader", "clip_name", enhancerEncoder), ("VAELoader", "vae_name", videoVAE),
        ("VAELoader", "vae_name", audioVAE), ("LatentUpscaleModelLoader", "model_name", upscaler)]

    /// The ResolutionSelector option closest to the picture's shape ("9:16 (Portrait Widescreen)"…).
    static func aspectOption(width: Int, height: Int, options: [String]) -> String {
        let ratio = Double(max(1, width)) / Double(max(1, height))
        var best: (String, Double)? = nil
        for o in options {
            let head = o.split(separator: " ").first.map(String.init) ?? o
            let parts = head.split(separator: ":").compactMap { Double($0) }
            guard parts.count == 2, parts[1] > 0 else { continue }
            let d = abs(log((parts[0] / parts[1]) / ratio))
            if best == nil || d < best!.1 { best = (o, d) }
        }
        if let b = best { return b.0 }
        if ratio < 0.8 { return "9:16 (Portrait Widescreen)" }
        if ratio > 1.25 { return "16:9 (Widescreen)" }
        return "1:1 (Square)"
    }

    private static func l(_ id: String, _ i: Int) -> [Any] { [id, i] }

    static func graph(_ j: LTXJob) -> [String: Any] {
        let s = j.settings
        var g: [String: Any] = [:]
        g["395"] = ["class_type": "LoadImage", "inputs": ["image": j.imageName]]
        g["403"] = ["class_type": "ResolutionSelector",
                    "inputs": ["aspect_ratio": j.aspectOption, "megapixels": s.megapixels, "multiple": 32] as [String: Any]]
        g["398:351"] = ["class_type": "ResizeImageMaskNode",
                        "inputs": ["resize_type": "scale longer dimension", "resize_type.longer_size": 1536,
                                   "scale_method": "lanczos", "input": l("395", 0)] as [String: Any]]
        g["398:350"] = ["class_type": "LTXVPreprocess", "inputs": ["img_compression": 18, "image": l("398:351", 0)] as [String: Any]]
        g["398:376"] = ["class_type": "PrimitiveStringMultiline", "inputs": ["value": j.prompt]]
        g["398:383"] = ["class_type": "PrimitiveBoolean", "inputs": ["value": j.useEnhancer]]
        g["398:393"] = ["class_type": "CLIPLoader", "inputs": ["clip_name": enhancerEncoder, "type": "ltxv", "device": "default"]]
        g["398:380"] = ["class_type": "TextGenerateLTX2Prompt",
                        "inputs": ["prompt": l("398:376", 0), "max_length": 600, "sampling_mode": "on",
                                   "sampling_mode.temperature": 0.7, "sampling_mode.top_k": 64, "sampling_mode.top_p": 0.95,
                                   "sampling_mode.min_p": 0.05, "sampling_mode.repetition_penalty": 1.15,
                                   "sampling_mode.seed": 0, "sampling_mode.presence_penalty": 0, "thinking": false,
                                   "use_default_template": true, "mtp": "auto", "clip": l("398:393", 0),
                                   "image": l("398:350", 0)] as [String: Any]]
        g["398:382"] = ["class_type": "ComfySwitchNode",
                        "inputs": ["switch": l("398:383", 0), "on_false": l("398:376", 0), "on_true": l("398:380", 0)] as [String: Any]]
        g["398:381"] = ["class_type": "PreviewAny", "inputs": ["source": l("398:382", 0)] as [String: Any]]
        g["398:384"] = ["class_type": "UNETLoader", "inputs": ["unet_name": unet, "weight_dtype": "default"]]
        g["398:387"] = ["class_type": "CLIPLoader", "inputs": ["clip_name": textEncoder, "type": "ltxv", "device": "default"]]
        g["398:385"] = ["class_type": "VAELoader", "inputs": ["vae_name": videoVAE]]
        g["398:386"] = ["class_type": "VAELoader", "inputs": ["vae_name": audioVAE]]
        g["398:371"] = ["class_type": "LatentUpscaleModelLoader", "inputs": ["model_name": upscaler]]
        g["398:364"] = ["class_type": "CLIPTextEncode", "inputs": ["text": l("398:382", 0), "clip": l("398:387", 0)] as [String: Any]]
        g["398:373"] = ["class_type": "CLIPTextEncode", "inputs": ["text": s.negative, "clip": l("398:387", 0)] as [String: Any]]
        g["398:362"] = ["class_type": "PrimitiveInt", "inputs": ["value": max(1, min(20, s.duration))]]
        g["398:361"] = ["class_type": "PrimitiveInt", "inputs": ["value": max(1, s.fps)]]
        g["398:363"] = ["class_type": "PrimitiveBoolean", "inputs": ["value": false]]
        g["398:359"] = ["class_type": "ComfyMathExpression", "inputs": ["expression": "a", "values.a": l("398:361", 0)] as [String: Any]]
        g["398:378"] = ["class_type": "ComfyMathExpression",
                        "inputs": ["expression": "a * b + 1", "values.a": l("398:362", 0), "values.b": l("398:361", 0)] as [String: Any]]
        g["398:372"] = ["class_type": "PrimitiveInt", "inputs": ["value": l("403", 0)] as [String: Any]]
        g["398:360"] = ["class_type": "PrimitiveInt", "inputs": ["value": l("403", 1)] as [String: Any]]
        g["398:353"] = ["class_type": "ComfyMathExpression", "inputs": ["expression": "a/2", "values.a": l("398:372", 0)] as [String: Any]]
        g["398:355"] = ["class_type": "ComfyMathExpression", "inputs": ["expression": "a/2", "values.a": l("398:360", 0)] as [String: Any]]
        g["398:365"] = ["class_type": "LTXVConditioning",
                        "inputs": ["frame_rate": l("398:359", 0), "positive": l("398:364", 0), "negative": l("398:373", 0)] as [String: Any]]
        g["398:356"] = ["class_type": "EmptyLTXVLatentVideo",
                        "inputs": ["width": l("398:353", 1), "height": l("398:355", 1), "length": l("398:378", 1), "batch_size": 1] as [String: Any]]
        g["398:357"] = ["class_type": "LTXVImgToVideoInplace",
                        "inputs": ["strength": j.strength, "bypass": l("398:363", 0), "vae": l("398:385", 0),
                                   "image": l("398:350", 0), "latent": l("398:356", 0)] as [String: Any]]
        g["398:366"] = ["class_type": "LTXVEmptyLatentAudio",
                        "inputs": ["frames_number": l("398:378", 1), "frame_rate": l("398:359", 1), "batch_size": 1,
                                   "audio_vae": l("398:386", 0)] as [String: Any]]
        g["398:377"] = ["class_type": "LTXVConcatAVLatent",
                        "inputs": ["video_latent": l("398:357", 0), "audio_latent": l("398:366", 0)] as [String: Any]]
        // Video LoRAs: LoraLoaderModelOnly chained after the UNETLoader; the last one feeds both guiders.
        var model: [Any] = l("398:384", 0)
        for (i, lora) in s.loras(for: .ltx).enumerated() {
            let id = "398:\(500 + i)"
            g[id] = ["class_type": "LoraLoaderModelOnly",
                     "inputs": ["lora_name": lora.name, "strength_model": lora.strength, "model": model] as [String: Any]]
            model = l(id, 0)
        }
        g["398:388"] = ["class_type": "LTXVDualCFGGuider",
                        "inputs": ["video_cfg": 1, "audio_cfg": 1, "model": model, "positive": l("398:365", 0),
                                   "negative": l("398:365", 1)] as [String: Any]]
        g["398:352"] = ["class_type": "KSamplerSelect", "inputs": ["sampler_name": s.sampler]]
        g["398:339"] = ["class_type": "RandomNoise", "inputs": ["noise_seed": Int(j.seed1)]]
        g["398:397"] = ["class_type": "ManualSigmas", "inputs": ["sigmas": s.sigmas1]]
        g["398:344"] = ["class_type": "SamplerCustomAdvanced",
                        "inputs": ["noise": l("398:339", 0), "guider": l("398:388", 0), "sampler": l("398:352", 0),
                                   "sigmas": l("398:397", 0), "latent_image": l("398:377", 0)] as [String: Any]]
        g["398:367"] = ["class_type": "LTXVSeparateAVLatent", "inputs": ["av_latent": l("398:344", 0)] as [String: Any]]
        g["398:348"] = ["class_type": "LTXVLatentUpsampler",
                        "inputs": ["samples": l("398:367", 0), "upscale_model": l("398:371", 0), "vae": l("398:385", 0)] as [String: Any]]
        g["398:349"] = ["class_type": "LTXVImgToVideoInplace",
                        "inputs": ["strength": 1, "bypass": l("398:363", 0), "vae": l("398:385", 0),
                                   "image": l("398:350", 0), "latent": l("398:348", 0)] as [String: Any]]
        g["398:340"] = ["class_type": "LTXVConcatAVLatent",
                        "inputs": ["video_latent": l("398:349", 0), "audio_latent": l("398:367", 1)] as [String: Any]]
        g["398:391"] = ["class_type": "LTXVDualCFGGuider",
                        "inputs": ["video_cfg": 1, "audio_cfg": 1, "model": model, "positive": l("398:365", 0),
                                   "negative": l("398:365", 1)] as [String: Any]]
        g["398:341"] = ["class_type": "KSamplerSelect", "inputs": ["sampler_name": s.sampler]]
        g["398:338"] = ["class_type": "RandomNoise", "inputs": ["noise_seed": Int(j.seed2)]]
        g["398:396"] = ["class_type": "ManualSigmas", "inputs": ["sigmas": s.sigmas2]]
        g["398:368"] = ["class_type": "SamplerCustomAdvanced",
                        "inputs": ["noise": l("398:338", 0), "guider": l("398:391", 0), "sampler": l("398:341", 0),
                                   "sigmas": l("398:396", 0), "latent_image": l("398:340", 0)] as [String: Any]]
        g["398:369"] = ["class_type": "LTXVSeparateAVLatent", "inputs": ["av_latent": l("398:368", 0)] as [String: Any]]
        g["398:374"] = ["class_type": "VAEDecodeTiled",
                        "inputs": ["tile_size": 512, "overlap": 64, "temporal_size": 64, "temporal_overlap": 16,
                                   "samples": l("398:369", 0), "vae": l("398:385", 0)] as [String: Any]]
        var create: [String: Any] = ["fps": l("398:359", 0), "bit_depth": 8, "color_space": "sRGB",
                                     "chroma_subsampling": "auto", "codec": "none", "images": l("398:374", 0)]
        if s.sound {
            g["398:358"] = ["class_type": "LTXVAudioVAEDecode",
                            "inputs": ["samples": l("398:369", 1), "audio_vae": l("398:386", 0)] as [String: Any]]
            create["audio"] = l("398:358", 0)
        }
        g["398:370"] = ["class_type": "CreateVideo", "inputs": create]
        g["75"] = ["class_type": "SaveVideo",
                   "inputs": ["filename_prefix": "video/MaceIt", "format": "auto", "format.codec": "auto", "codec": "auto",
                              "video": l("398:370", 0)] as [String: Any]]
        return g
    }
}

/// The server's /object_info, read once per server session (node names, model files,
/// ResolutionSelector options) to check a video job before sending it.
@MainActor
final class LTXServerCheck {
    static let shared = LTXServerCheck()
    private var cache: [String: [String: Any]] = [:]
    private init() {}

    func forget(_ key: String) { cache[key] = nil }

    func objectInfo(_ client: ComfyClient, key: String) async throws -> [String: Any] {
        try await info(client, key: key)
    }

    private func info(_ client: ComfyClient, key: String) async throws -> [String: Any] {
        if let c = cache[key] { return c }
        guard let any = try await client.json("/object_info", timeout: 60) as? [String: Any] else {
            throw ComfyError(kind: .bad, message: "The Cloud GPU's /object_info couldn't be read.")
        }
        cache[key] = any
        return any
    }

    /// The aspect option to use, or throws naming what's missing.
    func check(_ client: ComfyClient, key: String, width: Int, height: Int, loras: [String] = []) async throws -> String {
        let all = try await info(client, key: key)
        if !loras.isEmpty {
            guard all["LoraLoaderModelOnly"] != nil else {
                throw ComfyError(kind: .comfy, message: "The Cloud GPU's ComfyUI doesn't have the node LoraLoaderModelOnly. Update ComfyUI.")
            }
            let have: [String] = ComfyClient.options(all, node: "LoraLoaderModelOnly", input: "lora_name")
            if let missing = loras.first(where: { !have.contains($0) }) {
                cache[key] = nil
                throw ComfyError(kind: .comfy, message: "The Cloud GPU is missing the LoRA \(missing) (models/loras).")
            }
        }
        if let missing = LTXWorkflow.nodes.first(where: { all[$0] == nil }) {
            cache[key] = nil
            throw ComfyError(kind: .comfy, message: "The Cloud GPU's ComfyUI doesn't have the node \(missing). Update ComfyUI / install the LTX-2.5 nodes.")
        }
        for (node, input, file) in LTXWorkflow.files {
            let list: [String] = ComfyClient.options(all, node: node, input: input)
            if !list.contains(where: { ($0 as NSString).lastPathComponent == file }) {
                cache[key] = nil
                throw ComfyError(kind: .comfy, message: "The Cloud GPU is missing the model file \(file) (\(node)).")
            }
        }
        let options: [String] = ComfyClient.options(all, node: "ResolutionSelector", input: "aspect_ratio")
        return LTXWorkflow.aspectOption(width: width, height: height, options: options)
    }
}
