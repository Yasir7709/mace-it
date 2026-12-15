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

    func setConfig(_ config: ChatPictureConfig?, _ conv: UUID?) {
        guard let c = conv else { return }
        if let cfg = config, let d = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(d, forKey: "chatpic.config." + c.uuidString)
        } else {
            UserDefaults.standard.removeObject(forKey: "chatpic.config." + c.uuidString)
        }
        bump()
    }

    /// The values a chat picture uses: the chat's, else the character's, else the defaults.
    func effectiveConfig(_ conv: UUID?, character: ChatCharacter?) -> ChatPictureConfig {
        config(conv) ?? character?.pictureConfigOrDefault ?? ChatPictureConfig()
    }
}

extension ChatCharacter {
    /// The character's chat picture settings. Characters that never changed them get the new
    /// defaults; an edit / remix strength set before is kept.
    var pictureConfigOrDefault: ChatPictureConfig {
        if let c = pictureConfig { return c }
        var c = ChatPictureConfig()
        if let e = editDenoise { c.sdxl.editDenoise = min(0.6, max(0.3, e)) }
        if let r = remixDenoise, abs(r - 0.6) > 0.001 { c.sdxl.remixDenoise = min(0.9, max(0.5, r)) }
        return c
    }
}
