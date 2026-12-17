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
    /// Images made together in one job (EmptyLatentImage batch_size).
    var batch: Int = 1
    /// Ultra on a server: 1.5× latent upscale + a second pass at denoise 0.35.
    var hires: Bool = false
    /// Hires fix values (chat picture settings): scale, second-pass steps (nil = half) and denoise.
    var hiresScale: Double = 1.5
    var hiresSteps: Int? = nil
    var hiresDenoise: Double = 0.35
    /// IP-Adapter face weight.
    var faceWeight: Double = 0.6
    /// IP-Adapter end (share of the steps) and weight type ("ease in-out" for Illustrious).
    var faceEnd: Double = 1.0
    var faceWeightType: String = "standard"
    /// img2img: the uploaded picture is scaled to this (SDXL base) size first.
    var scaleSourceTo: (Int, Int)? = nil
    /// Hires in pixel space with this upscale model (nil = latent upscale).
    var hiresUpscaler: String? = nil
    /// A separate VAE (SDXL fp16-fix) and tiled decoding (black-picture retry).
    var vaeName: String? = nil
    var tiledDecode: Bool = false
    /// Made again after a black picture (Info).
    var blackRetried: Bool = false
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
                                  "weight": j.faceWeight, "start_at": 0.0, "end_at": j.faceEnd, "weight_type": j.faceWeightType] as [String: Any]]
            model = link("32", 0)
        }
        g["2"] = ["class_type": "CLIPSetLastLayer", "inputs": ["stop_at_clip_layer": -max(1, min(12, j.clipSkip)), "clip": clip] as [String: Any]]
        g["3"] = ["class_type": "CLIPTextEncode", "inputs": ["text": j.positive, "clip": link("2", 0)] as [String: Any]]
        g["4"] = ["class_type": "CLIPTextEncode", "inputs": ["text": j.negative, "clip": link("2", 0)] as [String: Any]]
        // SDXL fp16-fix VAE (or the model's own) for every decode / encode.
        var vae: [Any] = link("1", 2)
        if let v = j.vaeName {
            g["9"] = ["class_type": "VAELoader", "inputs": ["vae_name": v]]
            vae = link("9", 0)
        }
        return (g, model, link("3", 0), link("4", 0), vae)
    }

    private static func sampleAndSave(_ g: inout [String: Any], _ j: ComfyJobSpec, model: [Any], positive: [Any],
                                      negative: [Any], latent: [Any], vae: [Any]) {
        g["6"] = ["class_type": "KSampler",
                  "inputs": ["seed": Int(j.seed), "steps": j.steps, "cfg": j.cfg, "sampler_name": j.sampler,
                             "scheduler": j.scheduler, "denoise": j.denoise, "model": model,
                             "positive": positive, "negative": negative, "latent_image": latent] as [String: Any]]
        var samples: [Any] = link("6", 0)
        if j.hires {
            let hiresLatent: [Any]
            if let up = j.hiresUpscaler {
                // Pixel space (best): decode → upscale model → exact size (lanczos) → encode.
                let w = Int(Double(j.width) * j.hiresScale) / 8 * 8, h = Int(Double(j.height) * j.hiresScale) / 8 * 8
                g["46"] = ["class_type": j.tiledDecode ? "VAEDecodeTiled" : "VAEDecode",
                           "inputs": decodeInputs(samples: link("6", 0), vae: vae, tiled: j.tiledDecode)]
                g["42"] = ["class_type": "UpscaleModelLoader", "inputs": ["model_name": up]]
                g["43"] = ["class_type": "ImageUpscaleWithModel", "inputs": ["upscale_model": link("42", 0), "image": link("46", 0)] as [String: Any]]
                g["44"] = ["class_type": "ImageScale", "inputs": ["upscale_method": "lanczos", "width": w, "height": h,
                                                                  "crop": "disabled", "image": link("43", 0)] as [String: Any]]
                g["45"] = ["class_type": "VAEEncode", "inputs": ["pixels": link("44", 0), "vae": vae] as [String: Any]]
                hiresLatent = link("45", 0)
            } else {
                g["40"] = ["class_type": "LatentUpscaleBy", "inputs": ["upscale_method": "nearest-exact", "scale_by": j.hiresScale,
                                                                       "samples": link("6", 0)] as [String: Any]]
                hiresLatent = link("40", 0)
            }
            g["41"] = ["class_type": "KSampler",
                       "inputs": ["seed": Int(j.seed &+ 1), "steps": j.hiresSteps ?? max(10, j.steps / 2), "cfg": j.cfg,
                                  "sampler_name": j.sampler, "scheduler": j.scheduler, "denoise": j.hiresDenoise, "model": model,
                                  "positive": positive, "negative": negative, "latent_image": hiresLatent] as [String: Any]]
            samples = link("41", 0)
        }
        g["7"] = ["class_type": j.tiledDecode ? "VAEDecodeTiled" : "VAEDecode",
                  "inputs": decodeInputs(samples: samples, vae: vae, tiled: j.tiledDecode)]
        g["8"] = ["class_type": "SaveImage", "inputs": ["filename_prefix": "MaceItAI", "images": link("7", 0)] as [String: Any]]
    }

    private static func decodeInputs(samples: [Any], vae: [Any], tiled: Bool) -> [String: Any] {
        var i: [String: Any] = ["samples": samples, "vae": vae]
        if tiled {
            i["tile_size"] = 512
            i["overlap"] = 64
            i["temporal_size"] = 64
            i["temporal_overlap"] = 8
        }
        return i
    }

    /// New picture: … → EmptyLatentImage → KSampler → VAEDecode → SaveImage.
    static func txt2img(_ j: ComfyJobSpec) -> [String: Any] {
        var b = base(j)
        b.graph["5"] = ["class_type": "EmptyLatentImage", "inputs": ["width": j.width, "height": j.height,
                                                                     "batch_size": max(1, j.batch)] as [String: Any]]
        sampleAndSave(&b.graph, j, model: b.model, positive: b.positive, negative: b.negative, latent: link("5", 0), vae: b.vae)
        return b.graph
    }

    /// Repaint / Extend: LoadImage → VAEEncode → SetLatentNoiseMask (LoadImageMask) →
    /// KSampler (denoise = strength) → VAEDecode → SaveImage.
    static func inpaint(_ j: ComfyJobSpec) -> [String: Any] {
        var b = base(j)
        b.graph["20"] = ["class_type": "LoadImage", "inputs": ["image": j.imageName ?? ""]]
        var pixels: [Any] = link("20", 0)
        if let to = j.scaleSourceTo, j.maskName == nil {
            // img2img at SDXL's base size (never directly above it), then the hires fix.
            b.graph["25"] = ["class_type": "ImageScale", "inputs": ["upscale_method": "lanczos", "width": to.0, "height": to.1,
                                                                    "crop": "disabled", "image": link("20", 0)] as [String: Any]]
            pixels = link("25", 0)
        }
        b.graph["22"] = ["class_type": "VAEEncode", "inputs": ["pixels": pixels, "vae": b.vae] as [String: Any]]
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

    /// Qwen Image 2.1 Turbo edit (the tested workflow): the previous picture (+ the avatar as
    /// image_2), TextEncodeQwenImage21 at resolution 0 (= the input size), 8 manual sigmas,
    /// CFG 1, PreviewImage (temp). No prompt-enhancer nodes: the chat model writes it.
    static func qwenEdit(lists l: ComfyLists, image: String, instruction: String, seed: UInt32,
                         face: String? = nil, config q: QwenPictureConfig = QwenPictureConfig()) -> [String: Any]? {
        guard l.qwenReady, let unet = l.qwenUnet, let clipName = l.qwenClip, let vaeName = l.qwenVae else { return nil }
        var g: [String: Any] = [:]
        // The 8-step turbo values only with a turbo model or a Lightning LoRA; else the full values.
        let speed: QwenSpeed = QwenSpeed.detect(l)
        let q: QwenPictureConfig = q.effective(speed)
        g["1"] = ["class_type": "LoadImage", "inputs": ["image": image]]
        g["2"] = ["class_type": "UNETLoader", "inputs": ["unet_name": unet, "weight_dtype": "default"]]
        g["3"] = ["class_type": "CLIPLoader", "inputs": ["clip_name": clipName, "type": "qwen_image", "device": "default"]]
        g["4"] = ["class_type": "VAELoader", "inputs": ["vae_name": vaeName]]
        var modelLink: [Any] = link("2", 0)
        if case .lightningLoRA(let f) = speed {
            g["16"] = ["class_type": "LoraLoaderModelOnly", "inputs": ["lora_name": f, "strength_model": 1.0, "model": link("2", 0)] as [String: Any]]
            modelLink = link("16", 0)
        }
        g["5"] = ["class_type": "QwenImage21Cache", "inputs": ["device": "auto", "dtype": "default", "model": modelLink] as [String: Any]]
        var encode: [String: Any] = ["prompt": instruction, "negative_prompt": "", "resolution": max(0, q.resolution),
                                     "clip": link("3", 0), "vae": link("4", 0), "images.image_1": link("1", 0)]
        if let f = face {
            g["14"] = ["class_type": "LoadImage", "inputs": ["image": f]]
            encode["images.image_2"] = link("14", 0)
        }
        g["6"] = ["class_type": "TextEncodeQwenImage21", "inputs": encode]
        g["7"] = ["class_type": "RandomNoise", "inputs": ["noise_seed": Int(seed)]]
        g["8"] = ["class_type": "KSamplerSelect", "inputs": ["sampler_name": q.sampler]]
        if q.manualSigmas {
            g["9"] = ["class_type": "ManualSigmas", "inputs": ["sigmas": QwenPictureConfig.turboSigmas]]
        } else {
            g["9"] = ["class_type": "BasicScheduler", "inputs": ["scheduler": q.scheduler, "steps": max(1, q.steps), "denoise": 1.0,
                                                              "model": link("5", 0)] as [String: Any]]
        }
        g["10"] = ["class_type": "CFGGuider", "inputs": ["cfg": q.cfg, "model": link("5", 0), "positive": link("6", 0),
                                                       "negative": link("6", 1)] as [String: Any]]
        g["11"] = ["class_type": "SamplerCustomAdvanced", "inputs": ["noise": link("7", 0), "guider": link("10", 0),
                                                                     "sampler": link("8", 0), "sigmas": link("9", 0),
                                                                     "latent_image": link("6", 2)] as [String: Any]]
        g["12"] = ["class_type": "VAEDecode", "inputs": ["samples": link("11", 0), "vae": link("4", 0)] as [String: Any]]
        g["13"] = ["class_type": "PreviewImage", "inputs": ["images": link("12", 0)] as [String: Any]]
        return g
    }

    /// Qwen Image 2.1 Turbo text-to-image: the tested edit graph with no image inputs on
    /// TextEncodeQwenImage21 and an EmptyLatentImage (Shape size, Images batch). 8 steps
    /// (manual sigmas), euler, CFG 1; no LoRAs, no CLIP skip.
    static func qwenGenerate(lists l: ComfyLists, prompt: String, width: Int, height: Int, batch: Int, seed: UInt32,
                             sigmas: String = "1.0, 0.978453, 0.95418, 0.926626, 0.89508, 0.845148, 0.704534, 0.414568, 0") -> [String: Any]? {
        guard l.qwenReady, let unet = l.qwenUnet, let clipName = l.qwenClip, let vaeName = l.qwenVae else { return nil }
        var g: [String: Any] = [:]
        g["2"] = ["class_type": "UNETLoader", "inputs": ["unet_name": unet, "weight_dtype": "default"]]
        g["3"] = ["class_type": "CLIPLoader", "inputs": ["clip_name": clipName, "type": "qwen_image", "device": "default"]]
        g["4"] = ["class_type": "VAELoader", "inputs": ["vae_name": vaeName]]
        g["5"] = ["class_type": "QwenImage21Cache", "inputs": ["device": "auto", "dtype": "default", "model": link("2", 0)] as [String: Any]]
        g["6"] = ["class_type": "TextEncodeQwenImage21",
                  "inputs": ["prompt": prompt, "negative_prompt": "", "resolution": 0, "clip": link("3", 0), "vae": link("4", 0)] as [String: Any]]
        g["15"] = ["class_type": "EmptyLatentImage", "inputs": ["width": width, "height": height, "batch_size": max(1, batch)] as [String: Any]]
        g["7"] = ["class_type": "RandomNoise", "inputs": ["noise_seed": Int(seed)]]
        g["8"] = ["class_type": "KSamplerSelect", "inputs": ["sampler_name": "euler"]]
        g["9"] = ["class_type": "ManualSigmas", "inputs": ["sigmas": sigmas]]
        g["10"] = ["class_type": "CFGGuider", "inputs": ["cfg": 1, "model": link("5", 0), "positive": link("6", 0),
                                                       "negative": link("6", 1)] as [String: Any]]
        g["11"] = ["class_type": "SamplerCustomAdvanced", "inputs": ["noise": link("7", 0), "guider": link("10", 0),
                                                                     "sampler": link("8", 0), "sigmas": link("9", 0),
                                                                     "latent_image": link("15", 0)] as [String: Any]]
        g["12"] = ["class_type": "VAEDecode", "inputs": ["samples": link("11", 0), "vae": link("4", 0)] as [String: Any]]
        g["13"] = ["class_type": "PreviewImage", "inputs": ["images": link("12", 0)] as [String: Any]]
        return g
    }

    /// The instruction sent: with a face reference it names both images.
    /// Chat edits whose previous picture shows the face: no avatar, "keep the same person".
    static func qwenInstruction(_ text: String, withFace: Bool, samePerson: Bool = false) -> String {
        if samePerson && !withFace {
            return "Edit <image1>. Keep the same person, face, hair and body exactly as in <image1>. " + text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard withFace else { return text }
        let clothes: [String] = ["cloth", "outfit", "dress", "shirt", "top", "skirt", "jeans", "bikini", "wearing", "naked",
                                 "nude", "undress", "lingerie", "jacket", "pants", "shorts"]
        let lower = text.lowercased()
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clothes.contains(where: { lower.contains($0) }) {
            if !body.isEmpty && !body.hasSuffix(".") && !body.hasSuffix(",") { body += "," }
            body += " same clothes as in <image1>"
        }
        return "Edit <image1>. Use <image2> only for the person's face. Keep the clothing, body, room and lighting from <image1>. " + body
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

// MARK: Upscale on the server (Cloud GPU / My PC)

/// "Upscale + refine": SDXL img2img at a low denoise after the upscale (tiled VAE).
struct UpscaleRefine {
    var checkpoint: String
    var positive: String
    var negative: String
    var steps: Int
    var cfg: Double
    var sampler: String
    var scheduler: String
    var seed: UInt32
    var denoise: Double = 0.3
    /// SDXL fp16-fix VAE (nil = the model's own).
    var vae: String? = nil
}

extension ComfyWorkflow {
    /// The upscale model's own factor from its name ("x2" → 2, else 4).
    static func modelScale(_ name: String) -> Int {
        let n = name.lowercased()
        if n.contains("x2") || n.contains("2x") { return 2 }
        if n.contains("x8") || n.contains("8x") { return 8 }
        if n.contains("x1") || n.contains("1x") { return 1 }
        return 4
    }

    /// LoadImage (original PNG) → UpscaleModelLoader → ImageUpscaleWithModel → ImageScaleBy
    /// (to the chosen factor) → [VAEEncodeTiled → KSampler (denoise 0.3) → VAEDecodeTiled] → SaveImage.
    static func serverUpscale(imageName: String, model: String, factor: Double, refine: UpscaleRefine?) -> [String: Any] {
        let scaleBy: Double = factor / Double(max(1, modelScale(model)))
        var g: [String: Any] = [
            "1": ["class_type": "LoadImage", "inputs": ["image": imageName]],
            "2": ["class_type": "UpscaleModelLoader", "inputs": ["model_name": model]],
            "3": ["class_type": "ImageUpscaleWithModel", "inputs": ["upscale_model": ["2", 0] as [Any], "image": ["1", 0] as [Any]] as [String: Any]],
            "4": ["class_type": "ImageScaleBy", "inputs": ["upscale_method": "lanczos", "scale_by": scaleBy,
                                                           "image": ["3", 0] as [Any]] as [String: Any]]
        ]
        var out: [Any] = ["4", 0]
        if let r = refine {
            g["10"] = ["class_type": "CheckpointLoaderSimple", "inputs": ["ckpt_name": r.checkpoint]]
            var vae: [Any] = ["10", 2]
            if let v = r.vae {
                g["16"] = ["class_type": "VAELoader", "inputs": ["vae_name": v]]
                vae = ["16", 0]
            }
            g["11"] = ["class_type": "CLIPTextEncode", "inputs": ["text": r.positive, "clip": ["10", 1] as [Any]] as [String: Any]]
            g["12"] = ["class_type": "CLIPTextEncode", "inputs": ["text": r.negative, "clip": ["10", 1] as [Any]] as [String: Any]]
            g["13"] = ["class_type": "VAEEncodeTiled", "inputs": ["pixels": ["4", 0] as [Any], "vae": vae,
                                                                  "tile_size": 1024, "overlap": 64, "temporal_size": 64,
                                                                  "temporal_overlap": 8] as [String: Any]]
            g["14"] = ["class_type": "KSampler",
                       "inputs": ["seed": Int(r.seed), "steps": r.steps, "cfg": r.cfg, "sampler_name": r.sampler,
                                  "scheduler": r.scheduler, "denoise": r.denoise, "model": ["10", 0] as [Any],
                                  "positive": ["11", 0] as [Any], "negative": ["12", 0] as [Any],
                                  "latent_image": ["13", 0] as [Any]] as [String: Any]]
            g["15"] = ["class_type": "VAEDecodeTiled", "inputs": ["samples": ["14", 0] as [Any], "vae": vae,
                                                                  "tile_size": 1024, "overlap": 64, "temporal_size": 64,
                                                                  "temporal_overlap": 8] as [String: Any]]
            out = ["15", 0]
        }
        g["9"] = ["class_type": "SaveImage", "inputs": ["filename_prefix": "MaceItAI-upscaled", "images": out] as [String: Any]]
        return g
    }
}
