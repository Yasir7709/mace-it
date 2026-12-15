import Foundation

/// One picture for ComfyUI.
struct ComfyJobSpec {
    var model: String
    var loras: [(name: String, weight: Double)]
    var positive: String
    var negative: String
    var width: Int
    var height: Int
    var steps: Int
    var cfg: Double
    var sampler: String
    var scheduler: String
    var seed: UInt32
    var clipSkip: Int
    /// 1 for new pictures; the strength for Repaint / Extend.
    var denoise: Double = 1
    /// Uploaded picture + mask (Repaint / Extend), as LoadImage names.
    var imageName: String? = nil
    var maskName: String? = nil
    /// Extend: InpaintModelConditioning (the whole picture as context) instead of
    /// VAEEncode + SetLatentNoiseMask.
    var inpaintConditioning: Bool = false
    /// IP-Adapter face reference (LoadImage name) for character pictures.
    var faceRefName: String? = nil
}

/// Builds ComfyUI API-format graphs ({"id": {"class_type", "inputs"}}) in code.
enum ComfyWorkflow {
    /// Our sampler → ComfyUI's sampler_name + scheduler.
    static func sampler(_ s: Sampler) -> (name: String, scheduler: String) {
        switch s {
        case .eulerA: return ("euler_ancestral", "normal")
        case .euler: return ("euler", "normal")
        case .ddim: return ("ddim", "ddim_uniform")
        case .dpmpp2m: return ("dpmpp_2m", "normal")
        case .dpmpp2mKarras: return ("dpmpp_2m", "karras")
        case .pndm: return ("dpmpp_2m", "normal")
        case .lcm: return ("lcm", "sgm_uniform")
        case .eulerTrailing: return ("euler", "sgm_uniform")
        case .eulerATrailing: return ("euler_ancestral", "sgm_uniform")
        }
    }

    private static func link(_ id: String, _ index: Int) -> [Any] { [id, index] }

    /// Checkpoint → LoRAs (chained) → CLIP skip → prompts. Returns the graph so far and
    /// the model / positive / negative / vae links.
    private static func base(_ j: ComfyJobSpec) -> (graph: [String: Any], model: [Any], positive: [Any], negative: [Any], vae: [Any]) {
        var g: [String: Any] = [:]
        g["1"] = ["class_type": "CheckpointLoaderSimple", "inputs": ["ckpt_name": j.model]]
        var model: [Any] = link("1", 0)
        var clip: [Any] = link("1", 1)
        for (i, l) in j.loras.enumerated() {
            let id = "\(10 + i)"
            g[id] = ["class_type": "LoraLoader",
                     "inputs": ["lora_name": l.name, "strength_model": l.weight, "strength_clip": l.weight,
                                "model": model, "clip": clip] as [String: Any]]
            model = link(id, 0)
            clip = link(id, 1)
        }
        // Character pictures: the avatar as a face reference (IP-Adapter), when installed.
        if let face = j.faceRefName {
            g["30"] = ["class_type": "LoadImage", "inputs": ["image": face]]
            g["31"] = ["class_type": "IPAdapterUnifiedLoader", "inputs": ["preset": "PLUS FACE (portraits)", "model": model] as [String: Any]]
            g["32"] = ["class_type": "IPAdapter",
                       "inputs": ["model": link("31", 0), "ipadapter": link("31", 1), "image": link("30", 0),
                                  "weight": 0.6, "start_at": 0.0, "end_at": 1.0, "weight_type": "standard"] as [String: Any]]
            model = link("32", 0)
        }
        g["2"] = ["class_type": "CLIPSetLastLayer", "inputs": ["stop_at_clip_layer": -max(1, min(12, j.clipSkip)), "clip": clip] as [String: Any]]
        g["3"] = ["class_type": "CLIPTextEncode", "inputs": ["text": j.positive, "clip": link("2", 0)] as [String: Any]]
        g["4"] = ["class_type": "CLIPTextEncode", "inputs": ["text": j.negative, "clip": link("2", 0)] as [String: Any]]
        return (g, model, link("3", 0), link("4", 0), link("1", 2))
    }

    private static func sampleAndSave(_ g: inout [String: Any], _ j: ComfyJobSpec, model: [Any], positive: [Any],
                                      negative: [Any], latent: [Any], vae: [Any]) {
        g["6"] = ["class_type": "KSampler",
                  "inputs": ["seed": Int(j.seed), "steps": j.steps, "cfg": j.cfg, "sampler_name": j.sampler,
                             "scheduler": j.scheduler, "denoise": j.denoise, "model": model,
                             "positive": positive, "negative": negative, "latent_image": latent] as [String: Any]]
        g["7"] = ["class_type": "VAEDecode", "inputs": ["samples": link("6", 0), "vae": vae] as [String: Any]]
        g["8"] = ["class_type": "SaveImage", "inputs": ["filename_prefix": "MaceItAI", "images": link("7", 0)] as [String: Any]]
    }

    /// New picture: … → EmptyLatentImage → KSampler → VAEDecode → SaveImage.
    static func txt2img(_ j: ComfyJobSpec) -> [String: Any] {
        var b = base(j)
        b.graph["5"] = ["class_type": "EmptyLatentImage", "inputs": ["width": j.width, "height": j.height, "batch_size": 1] as [String: Any]]
        sampleAndSave(&b.graph, j, model: b.model, positive: b.positive, negative: b.negative, latent: link("5", 0), vae: b.vae)
        return b.graph
    }

    /// Repaint / Extend: LoadImage → VAEEncode → SetLatentNoiseMask (LoadImageMask) →
    /// KSampler (denoise = strength) → VAEDecode → SaveImage.
    static func inpaint(_ j: ComfyJobSpec) -> [String: Any] {
        var b = base(j)
        b.graph["20"] = ["class_type": "LoadImage", "inputs": ["image": j.imageName ?? ""]]
        b.graph["22"] = ["class_type": "VAEEncode", "inputs": ["pixels": link("20", 0), "vae": b.vae] as [String: Any]]
        var latent: [Any] = link("22", 0)
        if let m = j.maskName, j.inpaintConditioning {
            b.graph["21"] = ["class_type": "LoadImageMask", "inputs": ["image": m, "channel": "red"]]
            b.graph["24"] = ["class_type": "InpaintModelConditioning",
                             "inputs": ["positive": b.positive, "negative": b.negative, "vae": b.vae,
                                        "pixels": link("20", 0), "mask": link("21", 0), "noise_mask": true] as [String: Any]]
            b.graph.removeValue(forKey: "22")
            sampleAndSave(&b.graph, j, model: b.model, positive: link("24", 0), negative: link("24", 1),
                          latent: link("24", 2), vae: b.vae)
            return b.graph
        }
        if let m = j.maskName {
            b.graph["21"] = ["class_type": "LoadImageMask", "inputs": ["image": m, "channel": "red"]]
            b.graph["23"] = ["class_type": "SetLatentNoiseMask", "inputs": ["samples": link("22", 0), "mask": link("21", 0)] as [String: Any]]
            latent = link("23", 0)
        }
        sampleAndSave(&b.graph, j, model: b.model, positive: b.positive, negative: b.negative, latent: latent, vae: b.vae)
        return b.graph
    }

    /// Upscale: LoadImage → UpscaleModelLoader + ImageUpscaleWithModel → SaveImage.
    static func upscale(imageName: String, model: String) -> [String: Any] {
        [
            "1": ["class_type": "LoadImage", "inputs": ["image": imageName]],
            "2": ["class_type": "UpscaleModelLoader", "inputs": ["model_name": model]],
            "3": ["class_type": "ImageUpscaleWithModel", "inputs": ["upscale_model": link("2", 0), "image": link("1", 0)] as [String: Any]],
            "4": ["class_type": "SaveImage", "inputs": ["filename_prefix": "MaceItAI-upscaled", "images": link("3", 0)] as [String: Any]]
        ]
    }

    /// Qwen Image Edit (like ComfyUI's template): UNETLoader + CLIPLoader (qwen_image) +
    /// VAELoader, the previous picture encoded with the instruction, Lightning 4 steps · CFG 1
    /// when that LoRA is there (else 20 steps · CFG 2.5). Same size as the previous picture.
    static func qwenEdit(lists l: ComfyLists, image: String, instruction: String, seed: UInt32) -> [String: Any]? {
        guard let unet = l.qwenUnet, let clipName = l.qwenClip, let vaeName = l.qwenVae, let node = l.qwenNode else { return nil }
        var g: [String: Any] = [:]
        g["1"] = ["class_type": "UNETLoader", "inputs": ["unet_name": unet, "weight_dtype": "default"]]
        g["2"] = ["class_type": "CLIPLoader", "inputs": ["clip_name": clipName, "type": "qwen_image", "device": "default"]]
        g["3"] = ["class_type": "VAELoader", "inputs": ["vae_name": vaeName]]
        var model: [Any] = link("1", 0)
        if let lightning = l.qwenLightning {
            g["4"] = ["class_type": "LoraLoaderModelOnly", "inputs": ["lora_name": lightning, "strength_model": 1.0, "model": model] as [String: Any]]
            model = link("4", 0)
        }
        g["5"] = ["class_type": "ModelSamplingAuraFlow", "inputs": ["shift": 3.0, "model": model] as [String: Any]]
        g["6"] = ["class_type": "CFGNorm", "inputs": ["strength": 1.0, "model": link("5", 0)] as [String: Any]]
        g["10"] = ["class_type": "LoadImage", "inputs": ["image": image]]
        let imageKey: String = node == "TextEncodeQwenImageEditPlus" ? "image1" : "image"
        g["12"] = ["class_type": node, "inputs": ["clip": link("2", 0), "prompt": instruction, "vae": link("3", 0),
                                                  imageKey: link("10", 0)] as [String: Any]]
        g["13"] = ["class_type": node, "inputs": ["clip": link("2", 0), "prompt": "", "vae": link("3", 0),
                                                  imageKey: link("10", 0)] as [String: Any]]
        g["14"] = ["class_type": "VAEEncode", "inputs": ["pixels": link("10", 0), "vae": link("3", 0)] as [String: Any]]
        let fast: Bool = l.qwenLightning != nil
        g["15"] = ["class_type": "KSampler",
                   "inputs": ["seed": Int(seed), "steps": fast ? 4 : 20, "cfg": fast ? 1.0 : 2.5, "sampler_name": "euler",
                              "scheduler": "simple", "denoise": 1.0, "model": link("6", 0), "positive": link("12", 0),
                              "negative": link("13", 0), "latent_image": link("14", 0)] as [String: Any]]
        g["16"] = ["class_type": "VAEDecode", "inputs": ["samples": link("15", 0), "vae": link("3", 0)] as [String: Any]]
        g["17"] = ["class_type": "SaveImage", "inputs": ["filename_prefix": "MaceItAI-edit", "images": link("16", 0)] as [String: Any]]
        return g
    }

    /// Cloud GPU: nothing saved on the rented machine (SaveImage → PreviewImage, temp folder).
    static func toTemp(_ graph: [String: Any]) -> [String: Any] {
        var g = graph
        for (id, value) in graph {
            guard var node = value as? [String: Any], (node["class_type"] as? String) == "SaveImage" else { continue }
            var inputs = (node["inputs"] as? [String: Any]) ?? [:]
            inputs.removeValue(forKey: "filename_prefix")
            node["class_type"] = "PreviewImage"
            node["inputs"] = inputs
            g[id] = node
        }
        return g
    }

    // MARK: Custom workflows

    enum CustomError: LocalizedError {
        case notJSON
        case uiFormat
        case notAPI
        var errorDescription: String? {
            switch self {
            case .notJSON: return "This file isn't valid JSON."
            case .uiFormat: return "This is a ComfyUI UI workflow. In ComfyUI use Workflow › Export (API) and import that file."
            case .notAPI: return "This doesn't look like a ComfyUI API workflow (nodes with class_type and inputs)."
            }
        }
    }

    /// Checks a ComfyUI API-format workflow (nodes with class_type).
    static func validate(_ text: String) throws {
        guard let d = text.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            throw CustomError.notJSON
        }
        if obj["nodes"] is [Any] { throw CustomError.uiFormat }
        let nodes = obj.values.compactMap { $0 as? [String: Any] }
        guard !nodes.isEmpty, nodes.allSatisfy({ $0["class_type"] is String }) else { throw CustomError.notAPI }
    }

    /// Placeholders a custom workflow may use.
    static let placeholders: [String] = ["{{prompt}}", "{{negative}}", "{{seed}}", "{{width}}", "{{height}}",
                                         "{{steps}}", "{{cfg}}", "{{model}}"]

    /// Fills {{prompt}}, {{negative}}, {{model}} (text) and {{seed}}, {{width}}, {{height}},
    /// {{steps}}, {{cfg}} (numbers; "{{seed}}" in quotes becomes a plain number).
    static func fill(_ text: String, j: ComfyJobSpec) throws -> [String: Any] {
        var t = text
        let numbers: [(String, String)] = [("seed", "\(j.seed)"), ("width", "\(j.width)"), ("height", "\(j.height)"),
                                           ("steps", "\(j.steps)"), ("cfg", String(format: "%.2f", j.cfg))]
        for (key, value) in numbers {
            t = t.replacingOccurrences(of: "\"{{\(key)}}\"", with: value)
            t = t.replacingOccurrences(of: "{{\(key)}}", with: value)
        }
        let strings: [(String, String)] = [("prompt", j.positive), ("negative", j.negative), ("model", j.model)]
        for (key, value) in strings {
            t = t.replacingOccurrences(of: "{{\(key)}}", with: escape(value))
        }
        guard let d = t.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            throw CustomError.notJSON
        }
        return obj
    }

    /// Text made safe to sit inside a JSON string.
    static func escape(_ s: String) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: [s]), let json = String(data: d, encoding: .utf8),
              json.count >= 4 else { return s }
        return String(json.dropFirst(2).dropLast(2))
    }
}
