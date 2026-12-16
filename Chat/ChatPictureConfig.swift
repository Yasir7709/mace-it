import Foundation

/// ComfyUI's sampler and scheduler names (the full lists in the settings menus).
enum ComfyNames {
    static let samplers: [String] = [
        "euler", "euler_cfg_pp", "euler_ancestral", "euler_ancestral_cfg_pp", "heun", "heunpp2", "dpm_2",
        "dpm_2_ancestral", "lms", "dpm_fast", "dpm_adaptive", "dpmpp_2s_ancestral", "dpmpp_2s_ancestral_cfg_pp",
        "dpmpp_sde", "dpmpp_sde_gpu", "dpmpp_2m", "dpmpp_2m_cfg_pp", "dpmpp_2m_sde", "dpmpp_2m_sde_gpu",
        "dpmpp_3m_sde", "dpmpp_3m_sde_gpu", "ddpm", "lcm", "ipndm", "ipndm_v", "deis", "res_multistep",
        "res_multistep_cfg_pp", "res_multistep_ancestral", "gradient_estimation", "er_sde", "seeds_2", "seeds_3",
        "ddim", "uni_pc", "uni_pc_bh2"]
    static let schedulers: [String] = ["normal", "karras", "exponential", "sgm_uniform", "simple", "ddim_uniform",
                                       "beta", "linear_quadratic", "kl_optimal"]

    /// The closest app sampler (pictures made on the iPhone).
    static func appSampler(_ name: String, scheduler: String) -> Sampler {
        switch name {
        case "euler_ancestral", "euler_ancestral_cfg_pp": return scheduler == "sgm_uniform" ? .eulerATrailing : .eulerA
        case "euler", "euler_cfg_pp": return scheduler == "sgm_uniform" ? .eulerTrailing : .euler
        case "ddim": return .ddim
        case "lcm": return .lcm
        case "dpmpp_2m", "dpmpp_2m_sde", "dpmpp_2m_sde_gpu", "dpmpp_3m_sde": return scheduler == "karras" ? .dpmpp2mKarras : .dpmpp2m
        default: return .eulerA
        }
    }
}

/// Speed LoRA for chat pictures (never forced: steps / CFG stay the person's values).
enum ChatSpeedLoRA: String, Codable, CaseIterable, Hashable {
    case none, dmd2, hyper

    var title: String {
        switch self {
        case .none: return "None"
        case .dmd2: return "DMD2"
        case .hyper: return "Hyper-SD"
        }
    }

    /// Its usual settings (shown as a hint only).
    var usual: String? {
        switch self {
        case .none: return nil
        case .dmd2: return "usually 4–8 steps, CFG 1, lcm · sgm_uniform"
        case .hyper: return "usually 8 steps, CFG 1, euler · sgm_uniform"
        }
    }
}

/// Which picture an edit / remix starts from.
enum ChatEditSource: String, Codable, CaseIterable {
    case previous, lastNew

    var title: String { self == .previous ? "Previous picture" : "Last picture made with \"new\"" }
}

/// SDXL chat picture values (every one editable; recommended = the defaults).
struct SDXLPictureConfig: Codable, Hashable {
    var steps: Int = 28
    var cfg: Double = 5.5
    var sampler: String = "euler_ancestral"
    var scheduler: String = "normal"
    /// Base size (SDXL is never made above it directly; bigger = hires fix).
    var width: Int = 832
    var height: Int = 1216
    var speedLoRA: ChatSpeedLoRA = .none
    var speedLoRAStrength: Double = 1.0
    var editDenoise: Double = 0.45
    var remixDenoise: Double = 0.75
    var hires: Bool = true
    var hiresScale: Double = 1.5
    var hiresSteps: Int = 12
    var hiresDenoise: Double = 0.35
    var clipSkip: Int = 2
    /// Added to the built negative prompt.
    var negative: String = ""
    var faceRef: Bool = true
    var faceWeight: Double = 0.7
    var editFrom: ChatEditSource = .previous
    /// Hires in pixel space (nil = yes) and the SDXL fp16-fix VAE (nil = yes).
    var hiresPixel: Bool? = nil
    var vaeFix: Bool? = nil
    /// Face reference end (share of the steps) and weight type (nil = the family's).
    var faceEnd: Double? = nil
    var faceType: String? = nil

    static let recommended = SDXLPictureConfig()

    /// "832×1216 → 1248×1824" (hires fix) or "832×1216".
    var sizeText: String {
        guard hires else { return "\(width)×\(height)" }
        let fw = Int(Double(width) * hiresScale) / 8 * 8, fh = Int(Double(height) * hiresScale) / 8 * 8
        return "\(width)×\(height) → \(fw)×\(fh)"
    }

    /// Unusual combinations (shown as a small warning; the values are still used).
    var warnings: [String] {
        var out: [String] = []
        if speedLoRA != .none && steps > 12 { out.append("A speed LoRA usually needs 4–8 steps; \(steps) steps is slow and may overcook.") }
        if speedLoRA != .none && cfg > 2 { out.append("A speed LoRA usually needs CFG 1–2; CFG \(String(format: "%g", cfg)) may burn colours.") }
        if speedLoRA == .none && steps < 12 { out.append("Without a speed LoRA, \(steps) steps is usually too few.") }
        if width * height > 1_200_000 { out.append("Above SDXL's base size SDXL makes duplicate bodies; use the hires fix for bigger pictures.") }
        return out
    }
}

/// Qwen Image 2.1 chat edit values.
struct QwenPictureConfig: Codable, Hashable {
    enum SeedMode: String, Codable, CaseIterable, Hashable {
        case random, previous, fixed
        var title: String {
            switch self {
            case .random: return "New each time"
            case .previous: return "Same as previous picture"
            case .fixed: return "Fixed"
            }
        }
    }

    var steps: Int = 8
    var cfg: Double = 1.0
    var sampler: String = "euler"
    var scheduler: String = "simple"
    /// "Manual 8-step turbo sigmas" (true) or "Use scheduler".
    var manualSigmas: Bool = true
    /// 0 = same as the input picture.
    var resolution: Int = 0
    var seedMode: SeedMode = .random
    var fixedSeed: Int = 0

    static let recommended = QwenPictureConfig()
    static let turboSigmas = "1.0, 0.978453, 0.95418, 0.926626, 0.89508, 0.845148, 0.704534, 0.414568, 0"

    var warnings: [String] {
        var out: [String] = []
        if manualSigmas && steps != 8 { out.append("The manual turbo sigmas are 8 steps; the step count is set by them.") }
        if cfg > 2 { out.append("Qwen 2.1 Turbo is made for CFG 1; higher is slower and may burn colours.") }
        return out
    }
}

/// "Chat picture settings": per character, and per chat (overriding the character).
struct ChatPictureConfig: Codable, Hashable {
    var sdxl = SDXLPictureConfig()
    var qwen = QwenPictureConfig()
}

extension ChatPictureSettings {
    /// This chat's own settings (nil = the character's).
    func config(_ conv: UUID?) -> ChatPictureConfig? {
        guard let c = conv, let d = UserDefaults.standard.data(forKey: "chatpic.config." + c.uuidString) else { return nil }
        return try? JSONDecoder().decode(ChatPictureConfig.self, from: d)
    }

    /// The character's values when this chat's settings were saved (only the values changed
    /// in the chat override the character's).
    private func baseline(_ conv: UUID?) -> ChatPictureConfig? {
        guard let c = conv, let d = UserDefaults.standard.data(forKey: "chatpic.configBase." + c.uuidString) else { return nil }
        return try? JSONDecoder().decode(ChatPictureConfig.self, from: d)
    }

    func setConfig(_ config: ChatPictureConfig?, _ conv: UUID?, baseline: ChatPictureConfig? = nil) {
        guard let c = conv else { return }
        if let cfg = config, let d = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(d, forKey: "chatpic.config." + c.uuidString)
            if let b = baseline, let bd = try? JSONEncoder().encode(b) {
                UserDefaults.standard.set(bd, forKey: "chatpic.configBase." + c.uuidString)
            }
        } else {
            UserDefaults.standard.removeObject(forKey: "chatpic.config." + c.uuidString)
            UserDefaults.standard.removeObject(forKey: "chatpic.configBase." + c.uuidString)
        }
        bump()
    }

    /// The values a chat picture uses: this chat's changes > the character's settings >
    /// Imagine settings (recommended for the model family, Imagine's hires on/off).
    func effectiveConfig(_ conv: UUID?, character: ChatCharacter?) -> ChatPictureConfig {
        resolved(conv, character: character).config
    }

    func resolved(_ conv: UUID?, character: ChatCharacter?) -> ResolvedPictureConfig {
        let level = ChatPictureSettings.characterLevel(character)
        var dict: [String: Any] = PictureConfigDiff.dict(level.config)
        var sources: [String: String] = level.sources
        if let chat = config(conv) {
            let chatDict: [String: Any] = PictureConfigDiff.dict(chat)
            let baseDict: [String: Any] = baseline(conv).map { PictureConfigDiff.dict($0) } ?? [:]
            for (group, value) in chatDict {
                guard let chatGroup = value as? [String: Any] else { continue }
                var merged: [String: Any] = (dict[group] as? [String: Any]) ?? [:]
                let baseGroup: [String: Any] = (baseDict[group] as? [String: Any]) ?? [:]
                for (k, v) in chatGroup {
                    // A value the chat changed (or every value of an old override without a baseline).
                    let changed: Bool = baseDict.isEmpty || !PictureConfigDiff.same(baseGroup[k], v)
                    if changed {
                        merged[k] = v
                        sources[group + "." + k] = "this chat"
                    }
                }
                dict[group] = merged
            }
        }
        let config: ChatPictureConfig = PictureConfigDiff.decode(dict) ?? level.config
        return ResolvedPictureConfig(config: config, sources: sources)
    }

    /// The character's own settings, else Imagine's (recommended for the server model's family,
    /// with Imagine's hires fix on / off).
    static func characterLevel(_ character: ChatCharacter?) -> (config: ChatPictureConfig, sources: [String: String]) {
        if let c = character?.pictureConfig {
            let keys: [String] = Array(((PictureConfigDiff.dict(c)["sdxl"] as? [String: Any]) ?? [:]).keys)
            var s: [String: String] = [:]
            for k in keys { s["sdxl." + k] = "character" }
            return (c, s)
        }
        var c = ChatPictureConfig()
        c.sdxl = SDXLPictureConfig.recommended(for: PCLink.shared.characterModel(character))
        if let e = character?.editDenoise { c.sdxl.editDenoise = min(0.6, max(0.3, e)) }
        let imagine: GenerationSettings = SettingsStore.savedSettings()
        let server = ServerImageSettings.current
        c.sdxl.hires = imagine.hiresFix
        c.sdxl.hiresSteps = imagine.hiresSteps
        c.sdxl.hiresDenoise = imagine.hiresStrength
        c.sdxl.hiresScale = server.hiresScale
        c.sdxl.hiresMethodValue = server.hiresMethod
        c.sdxl.useFixVAE = server.vaeFix
        var s: [String: String] = [:]
        for k in ["steps", "cfg", "sampler", "scheduler", "clipSkip", "faceWeight", "width", "height", "faceRef"] {
            s["sdxl." + k] = "recommended for the model"
        }
        for k in ["hires", "hiresSteps", "hiresDenoise", "hiresScale", "hiresPixel", "vaeFix"] { s["sdxl." + k] = "Imagine settings" }
        return (c, s)
    }
}

/// The chat picture values used and where each came from ("this chat", "character",
/// "Imagine settings", "recommended for the model").
struct ResolvedPictureConfig {
    var config: ChatPictureConfig
    var sources: [String: String]

    func source(_ key: String) -> String { sources["sdxl." + key] ?? "character" }
}

/// Field-by-field comparison of picture settings (JSON dictionaries).
enum PictureConfigDiff {
    static func dict(_ c: ChatPictureConfig) -> [String: Any] {
        guard let d = try? JSONEncoder().encode(c),
              let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return [:] }
        return obj
    }

    static func decode(_ dict: [String: Any]) -> ChatPictureConfig? {
        guard let d = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(ChatPictureConfig.self, from: d)
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let x?, let y?): return (x as AnyObject).isEqual(y as AnyObject)
        default: return false
        }
    }
}

extension ChatCharacter {
    /// The character's chat picture settings (Imagine / recommended values until changed).
    @MainActor
    var pictureConfigOrDefault: ChatPictureConfig {
        ChatPictureSettings.characterLevel(self).config
    }
}
