import Foundation

/// Hires fix: pixel space with an upscale model (best) or latent upscale (fast).
enum HiresMethod: String, Codable, CaseIterable, Hashable {
    case pixel, latent

    var title: String { self == .pixel ? "Upscale model (best)" : "Latent (fast)" }
}

/// Imagine settings for Cloud GPU / My PC SDXL models: hires fix, VAE, the default
/// negative prompt for realistic models. Nothing locked.
struct ServerImageSettings: Codable, Equatable {
    var hiresMethod: HiresMethod = .pixel
    var hiresScale: Double = 1.5
    /// SDXL fp16-fix VAE ("sdxl.vae.safetensors") instead of the model's own.
    var vaeFix: Bool = true
    /// Used when the negative prompt is empty for realistic models.
    var realisticNegative: String = ServerImageSettings.defaultRealisticNegative

    static let defaultRealisticNegative = "lowres, blurry, jpeg artifacts, pixelated, deformed, bad anatomy, bad hands, extra fingers, missing fingers, extra limbs, watermark, text, logo"

    static var current: ServerImageSettings {
        get {
            guard let d = UserDefaults.standard.data(forKey: "server.image"),
                  let s = try? JSONDecoder().decode(ServerImageSettings.self, from: d) else { return ServerImageSettings() }
            return s
        }
        set {
            if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: "server.image") }
        }
    }

    /// 4x-UltraSharp, else RealESRGAN_x4plus, from the server's upscale models.
    static func hiresUpscaler(_ l: ComfyLists) -> String? {
        func named(_ n: String) -> String? { l.upscalers.first { ($0 as NSString).lastPathComponent.lowercased() == n } }
        return named("4x-ultrasharp.pth") ?? named("realesrgan_x4plus.pth")
            ?? l.upscalers.first { $0.lowercased().contains("ultrasharp") }
            ?? l.upscalers.first { $0.lowercased().contains("x4plus") && !$0.lowercased().contains("anime") }
    }

    /// The SDXL fp16-fix VAE on the server ("sdxl.vae.safetensors").
    static func fixVAE(_ l: ComfyLists) -> String? {
        l.vaes.first { ($0 as NSString).lastPathComponent.lowercased() == "sdxl.vae.safetensors" }
            ?? l.vaes.first { let n = $0.lowercased(); return n.contains("sdxl") && n.contains("fp16") }
    }

    /// Lustify, CyberRealistic, epiCRealism, WAI-REALISM (realistic SDXL).
    static func isRealistic(_ model: String) -> Bool {
        let n = model.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
        return n.contains("lustify") || n.contains("cyberrealistic") || n.contains("epicrealism") || n.contains("realis")
    }

    /// Illustrious-based (WAI, WAI-REALISM, NoobAI…): Danbooru tags.
    static func isIllustrious(_ model: String) -> Bool {
        let n = model.lowercased()
        return n.contains("wai") || n.contains("illustrious") || n.contains("noob") || n.contains("pony")
    }
}

extension SDXLPictureConfig {
    /// Recommended chat picture values for the model: its best settings (cache / built-in),
    /// else the family's. Illustrious: the face reference is OFF (only on by hand).
    @MainActor
    static func recommended(for model: String?) -> SDXLPictureConfig {
        var c = SDXLPictureConfig()
        guard let m = model else { return c }
        let fam = PictureFamily.of(m)
        // ONE source: the family's recommended values (editable in app fix), then the model's
        // verified best settings. The "rec." labels, presets, Reset and Info all read this.
        RecommendedValues.family(fam).apply(to: &c)
        if let b = BestSettingsStore.known((m as NSString).lastPathComponent), b.verified == true { b.apply(to: &c) }
        c.faceRef = fam.faceRefDefault
        c.faceWeight = fam.faceWeight
        return c
    }

    var hiresMethodValue: HiresMethod {
        get { hiresPixel == false ? .latent : .pixel }
        set { hiresPixel = newValue == .pixel }
    }

    var useFixVAE: Bool {
        get { vaeFix ?? true }
        set { vaeFix = newValue }
    }
}
