import Foundation

/// The picture model's family: decides face reference, hires upscaler / denoise, the quality
/// words and the minimum size. Built-in name rules, or the base model the Best settings
/// finder found on Civitai.
enum PictureFamily: String, Codable {
    case illustriousAnime, illustriousRealism, illustrious, pony, sdxlPhoto
    /// Z-Image Turbo, Krea 2 Turbo, Qwen Image: no tags, quality or style words, no hires.
    case natural

    var title: String {
        switch self {
        case .illustriousAnime: return "Illustrious anime"
        case .illustriousRealism: return "Illustrious realism"
        case .illustrious: return "Illustrious"
        case .pony: return "Pony"
        case .sdxlPhoto: return "SDXL photo"
        case .natural: return "Natural language"
        }
    }

    var isIllustrious: Bool { self == .illustriousAnime || self == .illustriousRealism || self == .illustrious }

    static func of(_ model: String) -> PictureFamily {
        if PictureFamily.isNatural(model) { return .natural }
        let file = ((model as NSString).lastPathComponent as NSString).deletingPathExtension
        if let cached = BestSettingsStore.familyFromCache(file) { return cached }
        let n = file.lowercased().replacingOccurrences(of: "_", with: "-")
        if n.contains("lustify") { return .sdxlPhoto }
        if n.hasPrefix("waiillustrioussdxl") || n.contains("waiillustrioussdxl") || n.contains("wai-nsfw") || n.contains("wainsfw") {
            return .illustriousAnime
        }
        let illus: Bool = n.contains("illustrious") || n.contains("noob") || n.contains("wai")
        if illus && (n.contains("realism") || n.contains("realistic") || n.contains("real")) { return .illustriousRealism }
        if illus { return .illustrious }
        if n.contains("pony") { return .pony }
        return .sdxlPhoto
    }

    // MARK: Face reference

    /// Illustrious: off unless turned on by hand. SDXL photo: on at 0.45.
    var faceRefDefault: Bool { !isIllustrious }
    var faceWeight: Double { isIllustrious ? 0.35 : 0.45 }
    /// End at this share of the steps (Illustrious 60 %).
    var faceEnd: Double { isIllustrious ? 0.6 : 1.0 }
    var faceWeightType: String { isIllustrious ? "ease in-out" : "standard" }

    // MARK: Hires fix (×1.5, 20 steps)

    var hiresUpscalerName: String {
        switch self {
        case .illustriousAnime: return "RealESRGAN_x4plus_anime_6B"
        case .illustriousRealism, .illustrious, .pony: return "RealESRGAN_x4plus"
        case .sdxlPhoto, .natural: return "4x-UltraSharp"
        }
    }
    var hiresDenoise: Double { self == .sdxlPhoto ? 0.35 : 0.4 }
    static let hiresSteps = 20

    /// The family's upscaler on the server; missing → RealESRGAN_x4plus (with a note).
    func upscaler(_ l: ComfyLists) -> (file: String?, note: String?) {
        let want = hiresUpscalerName.lowercased()
        if let f = l.upscalers.first(where: { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased() == want }) {
            return (f, nil)
        }
        let fallback: String? = l.upscalers.first { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased() == "realesrgan_x4plus" }
        return (fallback ?? ServerImageSettings.hiresUpscaler(l),
                "\(hiresUpscalerName) isn't on the Cloud GPU, used \(fallback.map { ((($0 as NSString).lastPathComponent) as NSString).deletingPathExtension } ?? "another upscaler")")
    }

    // MARK: Prompt words

    var positivePrefix: [String] {
        switch self {
        case .illustriousAnime, .illustrious: return ["masterpiece", "best quality", "amazing quality"]
        case .illustriousRealism: return ["masterpiece", "best quality", "amazing quality", "photorealistic", "realistic"]
        case .pony: return ["score_9", "score_8_up", "score_7_up"]
        case .sdxlPhoto, .natural: return []
        }
    }

    var negativePrefix: [String] {
        isIllustrious ? ["bad quality", "worst quality", "worst detail", "sketch", "censor"] : []
    }

    var negativeAdd: [String] { self == .illustriousRealism ? ["anime", "cartoon", "illustration", "painting"] : [] }

    /// The Lustify realism words that make Illustrious pictures look painted.
    static let photoWords: [String] = ["iphone photo", "realistic iphone photo", "film grain", "slight film grain",
                                       "natural skin texture", "raw photo", "dslr"]

    /// The family's words: positive starts with its quality words, the negative keeps every
    /// word already there and only adds. Anime never gets "anime, cartoon" in its negative;
    /// Illustrious never gets the photo words.
    func adjust(positive: String, negative: String) -> (positive: String, negative: String) {
        var pos: [String] = ScenePic.splitTags(positive)
        if isIllustrious {
            pos = pos.filter { (t: String) -> Bool in !PictureFamily.photoWords.contains(ScenePic.plainTag(t)) }
        }
        let have = Set(pos.map { ScenePic.plainTag($0) })
        let addFront: [String] = positivePrefix.filter { !have.contains($0) }
        var neg: [String] = ScenePic.splitTags(negative)
        if self == .illustriousAnime || self == .illustrious {
            neg = neg.filter { (t: String) -> Bool in let p = ScenePic.plainTag(t); return p != "anime" && p != "cartoon" }
        }
        let haveNeg = Set(neg.map { ScenePic.plainTag($0) })
        let negFront: [String] = negativePrefix.filter { !haveNeg.contains($0) }
        let negBack: [String] = negativeAdd.filter { !haveNeg.contains($0) }
        return ((addFront + pos).joined(separator: ", "), (negFront + neg + negBack).joined(separator: ", "))
    }

    /// Illustrious never generates below ~1 MP before hires (832×1216, 896×1152, 1024×1024…).
    func minimumSize(width: Int, height: Int) -> (Int, Int) {
        guard isIllustrious, width * height < 950_000 else { return (width, height) }
        let ratio = Double(max(1, width)) / Double(max(1, height))
        let full: [SizeChoice] = SizeTable.full(sdxl: true)
        let best: SizeChoice? = full.min { (a: SizeChoice, b: SizeChoice) -> Bool in
            abs(log(Double(a.width) / Double(a.height) / ratio)) < abs(log(Double(b.width) / Double(b.height) / ratio))
        }
        return best.map { ($0.width, $0.height) } ?? (832, 1216)
    }
}

extension SDXLPictureConfig {
    func faceEndValue(_ f: PictureFamily) -> Double { faceEnd ?? f.faceEnd }
    func faceTypeValue(_ f: PictureFamily) -> String { faceType ?? f.faceWeightType }
}

extension PictureFamily {
    /// Z-Image Turbo, Krea 2 Turbo, Qwen Image (natural-language models).
    static func isNatural(_ model: String) -> Bool {
        if model == PCLink.qwenModelID || TurboModel(rawValue: model) != nil { return true }
        let n = ((model as NSString).lastPathComponent).lowercased()
        return n.contains("z_image") || n.contains("zimage") || n.contains("z-image") || n.contains("krea") || n.contains("qwen")
    }

    /// Hires / upscalers are only for SDXL families.
    var usesHires: Bool { self != .natural }
}

/// The SDXL weight syntax "(words:1.2)" removed, nothing added (natural-language models).
enum PromptWeights {
    static func strip(_ text: String) -> String {
        text.replacingOccurrences(of: ":\\s*[0-9.]+\\s*\\)", with: ")", options: .regularExpression)
            .replacingOccurrences(of: "[()\\[\\]{}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
