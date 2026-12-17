import Foundation

/// One Civitai result in "Find best settings": verified (exact SHA256 match) or not, with its
/// model type; other model types are shown disabled.
struct BestChoice: Identifiable, Hashable {
    let id: Int
    let name: String
    let baseModel: String
    var verified: Bool
    var compatible: Bool
}

/// The model file's SHA256 from the server (computed there once per file, cached here).
@MainActor
enum ServerHash {
    private static func key(_ server: String, _ file: String) -> String { "sha256." + server + "|" + file.lowercased() }

    /// GET {comfy}/mace/hash?folder=checkpoints&file=<name> → {"sha256": "..."} (the Mace
    /// add-on; 404 = not installed → nil).
    static func sha256(_ file: String) async -> String? {
        let pc = PCLink.shared
        guard pc.isActive, let client = pc.client else { return nil }
        let k = key(pc.activeKey, file)
        if let cached = UserDefaults.standard.string(forKey: k), cached.count == 64 { return cached }
        let full: String = pc.lists.checkpoints.first { ($0 as NSString).lastPathComponent.lowercased() == file.lowercased() } ?? file
        let q: String = full.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? full
        guard let any = try? await client.json("/mace/hash?folder=checkpoints&file=" + q, timeout: 180) else { return nil }
        let sha: String? = ((any as? [String: Any])?["sha256"] as? String)?.lowercased()
        guard let s = sha, s.count == 64 else { return nil }
        UserDefaults.standard.set(s, forKey: k)
        return s
    }
}

extension BestSettingsFinder {
    /// Civitai /api/v1/model-versions/by-hash/<sha256> → the exact version.
    static func byHash(_ sha: String) async -> (id: Int, name: String, base: String)? {
        guard let v = await get("https://civitai.com/api/v1/model-versions/by-hash/" + sha) as? [String: Any],
              let id = (v["id"] as? NSNumber)?.intValue else { return nil }
        let model: String = ((v["model"] as? [String: Any])?["name"] as? String) ?? ""
        return (id, model + " · " + ((v["name"] as? String) ?? ""), (v["baseModel"] as? String) ?? "")
    }

    /// SDXL-type bases (SDXL, Illustrious, Pony, NoobAI).
    static func isSDXLBase(_ base: String) -> Bool {
        let b = base.lowercased()
        return b.contains("sdxl") || b.contains("illustrious") || b.contains("pony") || b.contains("noob")
    }

    /// A result's model type fits the file (never Krea / Flux / Qwen settings on an SDXL file).
    static func compatible(base: String, file: String) -> Bool {
        guard !base.isEmpty else { return true }
        let natural: Bool = PictureFamily.isNatural(file)
        return natural ? !isSDXLBase(base) : isSDXLBase(base)
    }

    static var sameFamilyOnly: Bool { RulesStore.shared.values("bestsettings.rules")["samefamilyonly"] != "0" }
    static var verifiedOnly: Bool { RulesStore.shared.values("bestsettings.rules")["verifiedonly"] != "0" }

    /// The family's recommended values (no exact version found).
    @MainActor
    static func familyDefaults(_ file: String) -> BestSettings {
        let fam: PictureFamily = PictureFamily.of(file)
        let c: SDXLPictureConfig = SDXLPictureConfig.recommended(for: file)
        var b = BestSettings(file: file)
        b.modelName = fam.title + " family defaults"
        b.steps = c.steps; b.cfg = c.cfg; b.sampler = c.sampler; b.scheduler = c.scheduler; b.clipSkip = c.clipSkip
        if c.hires { b.hiresScale = c.hiresScale; b.hiresSteps = c.hiresSteps; b.hiresDenoise = c.hiresDenoise }
        b.hiresUpscaler = fam.hiresUpscalerName
        for k in ["steps", "cfg", "sampler", "scheduler", "clipSkip", "hires"] { b.sources[k] = "family default" }
        b.verified = false
        fillFamilyDefaults(&b)
        return b
    }

    /// Up to 5 results with their model type; the hash-verified one first.
    static func choices(file rawFile: String, verifiedID: Int?) async -> [BestChoice] {
        let file = (rawFile as NSString).lastPathComponent
        let stem = (file as NSString).deletingPathExtension
        let q = stem.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? stem
        guard let json = await get("https://civitai.com/api/v1/models?query=\(q)&types=Checkpoint&nsfw=true&limit=5") as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return [] }
        var out: [BestChoice] = []
        for item in items.prefix(5) {
            for v in ((item["modelVersions"] as? [[String: Any]]) ?? []).prefix(2) {
                guard let id = (v["id"] as? NSNumber)?.intValue else { continue }
                let base: String = (v["baseModel"] as? String) ?? ""
                out.append(BestChoice(id: id, name: ((item["name"] as? String) ?? "?") + " · " + ((v["name"] as? String) ?? ""),
                                      baseModel: base, verified: id == verifiedID, compatible: compatible(base: base, file: file)))
            }
        }
        out.sort { (a: BestChoice, b: BestChoice) -> Bool in
            if a.verified != b.verified { return a.verified }
            return a.compatible && !b.compatible
        }
        return Array(out.prefix(5))
    }
}
