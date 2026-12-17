import Foundation

/// "key=value, key=value" rule text → values.
extension RulesStore {
    func values(_ id: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in text(id).components(separatedBy: CharacterSet(charactersIn: ",\n")) {
            let kv = part.components(separatedBy: "=")
            guard kv.count == 2 else { continue }
            let k = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
            let v = kv[1].trimmingCharacters(in: .whitespaces)
            if !k.isEmpty && !v.isEmpty { out[k] = v }
        }
        return out
    }
}

/// Recommended SDXL values per model family (from the rules store).
struct RecommendedValues {
    var steps: Int?
    var cfg: Double?
    var sampler: String?
    var scheduler: String?
    var clipSkip: Int?
    var hires: Bool?
    var hiresScale: Double?
    var hiresSteps: Int?
    var hiresDenoise: Double?

    static func family(_ f: PictureFamily) -> RecommendedValues {
        let key: String = f == .natural ? "sdxlPhoto" : f.rawValue
        let v: [String: String] = RulesStore.shared.values("recommended." + key)
        return RecommendedValues(steps: v["steps"].flatMap { Int($0) }, cfg: v["cfg"].flatMap { Double($0) },
                                 sampler: v["sampler"], scheduler: v["scheduler"],
                                 clipSkip: v["clipskip"].flatMap { Int($0) },
                                 hires: v["hires"].map { $0 == "1" || $0.lowercased() == "on" || $0.lowercased() == "true" },
                                 hiresScale: v["scale"].flatMap { Double($0) },
                                 hiresSteps: v["hiressteps"].flatMap { Int($0) },
                                 hiresDenoise: v["denoise"].flatMap { Double($0) })
    }

    func apply(to c: inout SDXLPictureConfig) {
        if let x = steps { c.steps = max(1, x) }
        if let x = cfg { c.cfg = x }
        if let x = sampler { c.sampler = x }
        if let x = scheduler { c.scheduler = x }
        if let x = clipSkip { c.clipSkip = x }
        if let x = hires { c.hires = x }
        if let x = hiresScale { c.hiresScale = x }
        if let x = hiresSteps { c.hiresSteps = max(1, x) }
        if let x = hiresDenoise { c.hiresDenoise = x }
    }
}

/// Fast / Default / High for a character's chat pictures (SDXL block); "Custom" after a
/// value is changed by hand.
enum SDXLPreset: String, CaseIterable, Hashable {
    case fast, standard, high, custom

    var title: String {
        switch self {
        case .fast: return "Fast"
        case .standard: return "Default"
        case .high: return "High"
        case .custom: return "Custom"
        }
    }

    /// The preset's values for this model, on top of `base` (size, face, negative… stay).
    @MainActor
    static func values(_ p: SDXLPreset, model: String?, base: SDXLPictureConfig) -> SDXLPictureConfig {
        let rec: SDXLPictureConfig = SDXLPictureConfig.recommended(for: model)
        var c = base
        c.steps = rec.steps
        c.cfg = rec.cfg
        c.sampler = rec.sampler
        c.scheduler = rec.scheduler
        c.clipSkip = rec.clipSkip
        c.hires = rec.hires
        c.hiresScale = rec.hiresScale
        c.hiresSteps = rec.hiresSteps
        c.hiresDenoise = rec.hiresDenoise
        switch p {
        case .standard, .custom:
            break
        case .fast:
            let v = RulesStore.shared.values("presets.fast")
            let mult: Double = v["steps"].flatMap { Double($0) } ?? 0.6
            c.steps = max(8, Int((Double(rec.steps) * mult).rounded()))
            if let h = v["hires"] { c.hires = h == "1" }
            if let s = v["scale"].flatMap({ Double($0) }) { c.hiresScale = s }
            c.hiresSteps = max(6, rec.hiresSteps / 2)
        case .high:
            let v = RulesStore.shared.values("presets.high")
            let mult: Double = v["steps"].flatMap { Double($0) } ?? 1.35
            c.steps = Int((Double(rec.steps) * mult).rounded())
            c.hires = v["hires"].map { $0 == "1" } ?? true
            if let s = v["scale"].flatMap({ Double($0) }) { c.hiresScale = s }
            if let s = v["hiressteps"].flatMap({ Int($0) }) { c.hiresSteps = s }
        }
        return c
    }

    /// Which preset the values match (else Custom).
    @MainActor
    static func detect(_ c: SDXLPictureConfig, model: String?) -> SDXLPreset {
        for p in [SDXLPreset.standard, .fast, .high] where same(values(p, model: model, base: c), c) { return p }
        return .custom
    }

    private static func same(_ a: SDXLPictureConfig, _ b: SDXLPictureConfig) -> Bool {
        a.steps == b.steps && abs(a.cfg - b.cfg) < 0.01 && a.sampler == b.sampler && a.scheduler == b.scheduler
            && a.clipSkip == b.clipSkip && a.hires == b.hires && (!a.hires || (abs(a.hiresScale - b.hiresScale) < 0.01
            && a.hiresSteps == b.hiresSteps && abs(a.hiresDenoise - b.hiresDenoise) < 0.01))
    }
}
