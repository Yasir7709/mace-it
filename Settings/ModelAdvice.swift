import Foundation

/// A model creator's recommended settings, shown in a sheet first (Apply / Undo).
struct ModelAdvice {
    var modelName: String
    var steps: Int? = nil
    var cfg: Double? = nil
    /// ComfyUI names ("euler_ancestral", "normal").
    var sampler: String? = nil
    var scheduler: String? = nil
    var clipSkip: Int? = nil
    var width: Int? = nil
    var height: Int? = nil
    var qualityTags: String? = nil
    var negative: String? = nil
    /// "Built-in" or "Civitai page by <creator>".
    var source: String = "Built-in"

    var isEmpty: Bool { steps == nil && cfg == nil && sampler == nil && clipSkip == nil }

    /// Label / value rows for the sheet.
    var rows: [(String, String)] {
        var out: [(String, String)] = []
        if let v = steps { out.append(("Steps", "\(v)")) }
        if let v = cfg { out.append(("CFG", String(format: "%g", v))) }
        if let v = sampler { out.append(("Sampler", v)) }
        if let v = scheduler { out.append(("Scheduler", v)) }
        if let v = clipSkip { out.append(("CLIP skip", "\(v)")) }
        if let w = width, let h = height { out.append(("Size", "\(w)×\(h)")) }
        if let v = qualityTags, !v.isEmpty { out.append(("Quality tags", v)) }
        if let v = negative, !v.isEmpty { out.append(("Negative", v)) }
        return out
    }

    /// Writes the values into Imagine's settings (nothing locked afterwards).
    func apply(to s: inout GenerationSettings) {
        if let v = steps { s.steps = v }
        if let v = cfg { s.cfgScale = v }
        if let v = sampler { s.sampler = ComfyNames.appSampler(v, scheduler: scheduler ?? "normal") }
        if let v = clipSkip { s.clipSkip = v }
        if let w = width, let h = height { s.width = w; s.height = h }
        if let q = qualityTags, !q.isEmpty, !s.positivePrompt.lowercased().contains(q.lowercased()) {
            s.positivePrompt = s.positivePrompt.isEmpty ? q : s.positivePrompt + ", " + q
        }
        if let n = negative, !n.isEmpty { s.negativePrompt = n }
        s.qualityLevel = nil
        s.presetName = nil
        s.clamp()
    }
}

enum ModelAdviceTable {
    private static let illustriousQuality = "masterpiece, best quality, amazing quality"
    private static let illustriousNegative = "bad quality, worst quality, worst detail, sketch, censor"

    /// The built-in table (matched by the model's name).
    static func find(_ rawName: String) -> ModelAdvice? {
        let n = rawName.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        if rawName == PCLink.qwenModelID || n.contains("qwen") {
            return ModelAdvice(modelName: "Qwen Image 2.1 Turbo", steps: 8, cfg: 1, sampler: "euler", scheduler: "simple",
                               width: 1056, height: 1584, source: "Built-in (manual 8-step turbo sigmas)")
        }
        if rawName == TurboModel.zImage.rawValue || n.contains("z image") || n.contains("zimage") {
            return ModelAdvice(modelName: "Z-Image Turbo", steps: 9, cfg: 1, sampler: "res_multistep", scheduler: "simple",
                               width: 1088, height: 1632, negative: "", source: "Built-in")
        }
        if rawName == TurboModel.krea.rawValue || n.contains("krea") {
            return ModelAdvice(modelName: "Krea 2 Turbo", steps: 8, cfg: 1, sampler: "euler", scheduler: "simple",
                               width: 960, height: 1440, negative: "", source: "Built-in")
        }
        if n.contains("wai") && n.contains("realis") {
            return ModelAdvice(modelName: "WAI Realism", steps: 30, cfg: 5, sampler: "euler_ancestral", scheduler: "normal",
                               clipSkip: 2, width: 832, height: 1216, qualityTags: illustriousQuality,
                               negative: illustriousNegative, source: "Built-in")
        }
        if n.contains("wai") && (n.contains("nsfw") || n.contains("illustrious") || n.contains("v17") || n.contains("v14") || n.contains("v15")) {
            let name: String = n.contains("nsfw") ? "WAI NSFW Illustrious" : "WAI Illustrious"
            return ModelAdvice(modelName: name, steps: 28, cfg: 5.5, sampler: "euler_ancestral", scheduler: "normal",
                               clipSkip: 2, width: 832, height: 1216, qualityTags: illustriousQuality,
                               negative: illustriousNegative, source: "Built-in")
        }
        if n.contains("animagine") {
            return ModelAdvice(modelName: "Animagine XL 4.0", steps: 28, cfg: 5, sampler: "euler_ancestral", scheduler: "normal",
                               clipSkip: 2, width: 832, height: 1216, qualityTags: "masterpiece, high score, great score, absurdres",
                               negative: "lowres, bad anatomy, bad hands, text, error, missing finger, extra digits, fewer digits, cropped, worst quality, low quality, low score, bad score, average score, signature, watermark, username, blurry",
                               source: "Built-in")
        }
        if n.contains("lustify") {
            return ModelAdvice(modelName: "Lustify", steps: 30, cfg: 4, sampler: "dpmpp_2m_sde", scheduler: "karras",
                               clipSkip: 1, width: 832, height: 1216, negative: "", source: "Built-in")
        }
        if n.contains("dreamshaper") && (n.contains("8") || !n.contains("xl")) {
            return ModelAdvice(modelName: "DreamShaper 8", steps: 30, cfg: 7, sampler: "dpmpp_sde", scheduler: "karras",
                               clipSkip: 2, width: 512, height: 768, source: "Built-in")
        }
        if n.contains("epicrealism") || n.contains("epic realism") {
            return ModelAdvice(modelName: "epiCRealism", steps: 25, cfg: 5, sampler: "dpmpp_sde", scheduler: "karras",
                               clipSkip: 1, width: 512, height: 768, source: "Built-in")
        }
        if n.contains("v1 5") || n.contains("sd15") || n.contains("sd 1.5") || n.contains("stable diffusion v1") {
            return ModelAdvice(modelName: "Stable Diffusion 1.5", steps: 25, cfg: 7.5, sampler: "euler_ancestral",
                               scheduler: "normal", clipSkip: 1, width: 512, height: 768, source: "Built-in")
        }
        return nil
    }

    /// Civitai's result as advice.
    static func from(_ f: Civitai.Found) -> ModelAdvice {
        var a = ModelAdvice(modelName: f.modelName)
        a.steps = f.steps
        a.cfg = f.cfg
        if let s = f.sampler {
            let m = ComfyWorkflow.sampler(s)
            a.sampler = m.name
            a.scheduler = m.scheduler
        }
        a.clipSkip = f.clipSkip
        a.width = f.width
        a.height = f.height
        a.negative = f.negativePrompt
        a.source = "Civitai: \(f.modelName) (\(f.matchedBy))" + (f.source.isEmpty ? "" : " · " + f.source)
        return a
    }
}

/// One enabled LoRA's recommended settings.
struct LoRAAdvice: Identifiable {
    let id: String
    let name: String
    var weight: Double
    var words: [String]
    var speed: SpeedLoRAInfo?
    var source: String

    /// DMD2: 4 steps, CFG 1, lcm · sgm_uniform; Hyper-SDXL 8-step: 8, CFG 1, euler · sgm_uniform.
    var speedText: String? {
        guard let s = speed else { return nil }
        switch s.kind {
        case .dmd2: return "4 steps · CFG 1 · lcm · sgm_uniform"
        case .hyper: return "8 steps · CFG 1 · euler · sgm_uniform"
        default: return "\(s.steps) steps · CFG \(String(format: "%g", s.cfg)) · \(s.sampler.displayName)"
        }
    }

    /// The speed LoRA's steps / CFG / sampler into Imagine's settings.
    func applySpeed(to s: inout GenerationSettings) {
        guard let sp = speed else { return }
        switch sp.kind {
        case .dmd2:
            s.steps = 4; s.cfgScale = 1; s.sampler = ComfyNames.appSampler("lcm", scheduler: "sgm_uniform")
        case .hyper:
            s.steps = 8; s.cfgScale = 1; s.sampler = ComfyNames.appSampler("euler", scheduler: "sgm_uniform")
        default:
            s.steps = sp.steps; s.cfgScale = sp.cfg; s.sampler = sp.sampler
        }
        s.qualityLevel = nil
        s.presetName = nil
    }
}
