import Foundation

/// A model's (or LoRA's) best settings, each value with where it came from.
struct BestSettings: Codable, Equatable {
    var file: String
    var modelName: String = ""
    var baseModel: String = ""
    var steps: Int? = nil
    var cfg: Double? = nil
    var sampler: String? = nil
    var scheduler: String? = nil
    var clipSkip: Int? = nil
    var width: Int? = nil
    var height: Int? = nil
    var hiresScale: Double? = nil
    var hiresSteps: Int? = nil
    var hiresUpscaler: String? = nil
    var hiresDenoise: Double? = nil
    var positiveTags: String? = nil
    var negative: String? = nil
    var triggerWords: [String] = []
    var loraWeight: Double? = nil
    var faceWeight: Double? = nil
    /// Field → "creator's text", "creator's pictures (23)", "family default", "built-in".
    var sources: [String: String] = [:]
    var page: String = ""
    var fetchedAt: Date = Date()
    /// The exact version, found by the file's SHA256 (Civitai by-hash).
    var verified: Bool? = nil

    var family: PictureFamily? {
        let b = baseModel.lowercased()
        if b.contains("illustrious") || b.contains("noob") {
            let n = (modelName + " " + file).lowercased()
            if n.contains("realism") || n.contains("realistic") { return .illustriousRealism }
            if n.contains("waiillustrious") || n.contains("wai-nsfw") || n.contains("anime") { return .illustriousAnime }
            return .illustrious
        }
        if b.contains("pony") { return .pony }
        if b.contains("sdxl") { return .sdxlPhoto }
        return nil
    }

    /// Label / value / source rows for the sheet.
    var rows: [(String, String, String)] {
        var out: [(String, String, String)] = []
        func add(_ key: String, _ label: String, _ value: String?) {
            if let v = value, !v.isEmpty { out.append((label, v, sources[key] ?? "")) }
        }
        add("steps", "Steps", steps.map { "\($0)" })
        add("cfg", "CFG", cfg.map { String(format: "%g", $0) })
        add("sampler", "Sampler", sampler)
        add("scheduler", "Scheduler", scheduler)
        add("clipSkip", "CLIP skip", clipSkip.map { "\($0)" })
        if let w = width, let h = height {
            out.append(("Size", "\(w)×\(h)", (sources["size"] ?? "") + ((sources["size"] ?? "").contains("creator") ? " · from creator (\(w)×\(h)), adjusted to your ratio when applied" : "")))
        }
        add("hires", "Hires fix", hiresScale.map { s in
            String(format: "×%g", s) + (hiresSteps.map { " · \($0) steps" } ?? "") + (hiresDenoise.map { String(format: " · denoise %g", $0) } ?? "")
                + (hiresUpscaler.map { " · " + $0 } ?? "")
        })
        add("positive", "Quality tags", positiveTags)
        add("negative", "Negative", negative)
        add("trigger", "Trigger words", triggerWords.isEmpty ? nil : triggerWords.joined(separator: ", "))
        add("loraWeight", "LoRA weight", loraWeight.map { String(format: "%g", $0) })
        add("face", "Face reference", faceWeight.map { String(format: "weight %g", $0) })
        return out
    }

    /// Imagine's settings get these values (nothing locked afterwards).
    func apply(to s: inout GenerationSettings) {
        if let v = steps { s.steps = v }
        if let v = cfg { s.cfgScale = v }
        if let v = sampler { s.sampler = ComfyNames.appSampler(v, scheduler: scheduler ?? "normal") }
        if let v = clipSkip { s.clipSkip = v }
        if let w = width, let h = height {
            // The creator's number of pixels in YOUR orientation and ratio (multiples of 16).
            let adjusted = BestSettings.adjustedSize(width: w, height: h, toWidth: s.width, toHeight: s.height)
            s.width = adjusted.0
            s.height = adjusted.1
        }
        if let sc = hiresScale, sc > 1 {
            s.hiresFix = true
            if let st = hiresSteps { s.hiresSteps = st }
            if let d = hiresDenoise { s.hiresStrength = d }
        }
        if let n = negative, !n.isEmpty { s.negativePrompt = PromptHelper.mergeTags(s.negativePrompt, extra: PromptHelper.tags(n)) }
        s.qualityLevel = nil
        s.presetName = nil
        s.clamp()
    }

    /// Chat picture values (the character's model). The face reference is never turned on.
    func apply(to c: inout SDXLPictureConfig) {
        if let v = steps { c.steps = v }
        if let v = cfg { c.cfg = v }
        if let v = sampler { c.sampler = v }
        if let v = scheduler { c.scheduler = v }
        if let v = clipSkip { c.clipSkip = v }
        if let w = width, let h = height, w * h >= 900_000 { c.width = w; c.height = h }
        if let sc = hiresScale { c.hires = sc > 1; c.hiresScale = sc }
        if let st = hiresSteps { c.hiresSteps = st }
        if let d = hiresDenoise { c.hiresDenoise = d }
        if let f = faceWeight { c.faceWeight = f }
    }
}

/// Searches Civitai (and uses built-in values when offline / nothing is found), cached 7 days.
enum BestSettingsFinder {
    enum Outcome {
        case found(BestSettings)
        /// No exact file match: the top 3 to choose from (model version ids and names).
        case choices([(id: Int, name: String)])
        case none
        /// Checkpoints: the picked / hash-matched version (b.verified says which) and the rest.
        case verified(BestSettings, [BestChoice])
        /// No exact version: the family's defaults, the other results and why.
        case familyDefaults(BestSettings, [BestChoice], String)
    }

    /// Built-in version ids.
    static func builtInVersion(_ file: String) -> Int? {
        let n = file.lowercased()
        if n.contains("lustify") && n.contains("endgame") { return 1094291 }
        if n.hasPrefix("wai-realism-illustrious-01") { return 2514670 }
        if n.hasPrefix("ltx2-i2v-oralsuite") { return 2632394 }
        return nil
    }

    // MARK: Lookup

    static func find(file rawFile: String, lora: Bool, versionID: Int? = nil, force: Bool = false) async -> Outcome {
        let file = (rawFile as NSString).lastPathComponent
        if !force, versionID == nil, let c = await MainActor.run(body: { BestSettingsStore.cached(file) }), lora || c.verified == true {
            return lora ? .found(c) : .verified(c, [])
        }
        if !lora { return await findCheckpoint(file, versionID: versionID) }
        var vid: Int? = versionID ?? builtInVersion(file)
        if vid == nil {
            let stem = (file as NSString).deletingPathExtension
            let q = stem.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? stem
            let type = lora ? "LORA" : "Checkpoint"
            if let json = await get("https://civitai.com/api/v1/models?query=\(q)&types=\(type)&nsfw=true&limit=10") as? [String: Any],
               let items = json["items"] as? [[String: Any]] {
                for item in items {
                    for v in (item["modelVersions"] as? [[String: Any]]) ?? [] {
                        let files: [[String: Any]] = (v["files"] as? [[String: Any]]) ?? []
                        if files.contains(where: { (($0["name"] as? String) ?? "").lowercased() == file.lowercased() }) {
                            vid = (v["id"] as? NSNumber)?.intValue
                            break
                        }
                    }
                    if vid != nil { break }
                }
                if vid == nil {
                    let top: [(id: Int, name: String)] = items.prefix(3).compactMap { (item: [String: Any]) -> (id: Int, name: String)? in
                        guard let v = (item["modelVersions"] as? [[String: Any]])?.first, let id = (v["id"] as? NSNumber)?.intValue else { return nil }
                        return (id, ((item["name"] as? String) ?? "?") + " · " + ((v["name"] as? String) ?? ""))
                    }
                    if !top.isEmpty { return .choices(top) }
                }
            }
        }
        if let id = vid, var b = await read(version: id, file: file) {
            fillFamilyDefaults(&b)
            let found = b
            await MainActor.run { BestSettingsStore.save(found) }
            return .found(found)
        }
        if var fallback = builtIn(file) {
            fillFamilyDefaults(&fallback)
            return .found(fallback)
        }
        return .none
    }

    /// Checkpoints: the exact version by the file's SHA256 (✓ Verified), else the family's
    /// defaults with the other results (Not verified; other model types disabled).
    static func findCheckpoint(_ file: String, versionID: Int?) async -> Outcome {
        var hashID: Int? = nil
        if let sha = await ServerHash.sha256(file), let v = await byHash(sha) {
            if !sameFamilyOnly || compatible(base: v.base, file: file) { hashID = v.id }
        }
        let others: [BestChoice] = await choices(file: file, verifiedID: hashID)
        if let id = versionID ?? hashID, var b = await read(version: id, file: file) {
            // Never settings from a different model type than the file.
            if sameFamilyOnly && !compatible(base: b.baseModel, file: file) {
                let d: BestSettings = await MainActor.run { familyDefaults(file) }
                return .familyDefaults(d, others, "\(b.baseModel) is a different model type — using the family defaults")
            }
            b.verified = id == hashID
            fillFamilyDefaults(&b)
            let found = b
            if found.verified == true { await MainActor.run { BestSettingsStore.save(found) } }
            return .verified(found, others)
        }
        let d: BestSettings = await MainActor.run { familyDefaults(file) }
        let label: String = PictureFamily.isNatural(file) ? "family" : "SDXL family"
        return .familyDefaults(d, others, "Exact version not found — using \(label) defaults")
    }

    /// The version's text (version + model descriptions), trained words, base model, and the
    /// creator's own sample pictures; the creator's text wins.
    static func read(version id: Int, file: String) async -> BestSettings? {
        guard let v = await get("https://civitai.com/api/v1/model-versions/\(id)") as? [String: Any] else { return nil }
        var b = BestSettings(file: file)
        b.baseModel = (v["baseModel"] as? String) ?? ""
        b.triggerWords = (v["trainedWords"] as? [String]) ?? []
        if !b.triggerWords.isEmpty { b.sources["trigger"] = "creator's text" }
        let modelID: Int? = (v["modelId"] as? NSNumber)?.intValue
        var text: String = (v["description"] as? String) ?? ""
        var creator: String? = nil
        var nsfw = "X"
        if let mid = modelID, let m = await get("https://civitai.com/api/v1/models/\(mid)") as? [String: Any] {
            b.modelName = (m["name"] as? String) ?? ""
            text += "\n" + ((m["description"] as? String) ?? "")
            creator = (m["creator"] as? [String: Any])?["username"] as? String
            if (m["nsfw"] as? Bool) == false { nsfw = "None" }
            b.page = "https://civitai.com/models/\(mid)?modelVersionId=\(id)"
        }
        let parsed = BestTextParser.parse(BestTextParser.stripHTML(text))
        var metas: [[String: Any]] = []
        if let user = creator?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let json = await get("https://civitai.com/api/v1/images?modelVersionId=\(id)&username=\(user)&withMeta=true&nsfw=\(nsfw)&limit=50") as? [String: Any] {
            metas = ((json["items"] as? [[String: Any]]) ?? []).compactMap { $0["meta"] as? [String: Any] }.filter { !$0.isEmpty }
        }
        BestCombiner.combine(text: parsed, metas: metas, into: &b)
        return b
    }

    /// Offline / nothing found.
    static func builtIn(_ file: String) -> BestSettings? {
        let n = file.lowercased()
        var b = BestSettings(file: file)
        if n.hasPrefix("waiillustrioussdxl") || n.hasPrefix("wai-realism-illustrious") {
            b.baseModel = "Illustrious"
            b.modelName = n.hasPrefix("wai-realism") ? "WAI-REALISM-Illustrious" : "WAI Illustrious SDXL"
            b.steps = 28; b.cfg = 6; b.sampler = "euler_ancestral"; b.scheduler = "normal"; b.clipSkip = 2
            b.width = 832; b.height = 1216
        } else if n.contains("lustify") {
            b.baseModel = "SDXL 1.0"
            b.modelName = "Lustify Endgame"
            b.steps = 30; b.cfg = 4; b.sampler = "dpmpp_2m_sde"; b.scheduler = "karras"; b.clipSkip = 1
            b.width = 832; b.height = 1216; b.faceWeight = 0.45
        } else {
            return nil
        }
        for k in ["steps", "cfg", "sampler", "scheduler", "clipSkip", "size", "face"] { b.sources[k] = "built-in" }
        return b
    }

    /// Anything not found → the family defaults (hires per family; the face reference is
    /// never turned on here).
    static func fillFamilyDefaults(_ b: inout BestSettings) {
        // Z-Image / Krea / Qwen: the app's built-in values for missing steps / sampler; no hires.
        if PictureFamily.isNatural(b.file) {
            let n = b.file.lowercased()
            let krea: Bool = n.contains("krea")
            let zimg: Bool = n.contains("z_image") || n.contains("zimage") || n.contains("z-image")
            if krea || zimg {
                let t: TurboModel = krea ? .krea : .zImage
                if b.steps == nil { b.steps = t.steps; b.sources["steps"] = "built-in" }
                if b.cfg == nil { b.cfg = 1; b.sources["cfg"] = "built-in" }
                if b.sampler == nil { b.sampler = t.sampler; b.sources["sampler"] = "built-in" }
                if b.scheduler == nil { b.scheduler = t.scheduler; b.sources["scheduler"] = "built-in" }
            }
            b.hiresScale = nil; b.hiresSteps = nil; b.hiresDenoise = nil; b.hiresUpscaler = nil
            b.sources["hires"] = nil
            return
        }
        let fam: PictureFamily = b.family ?? PictureFamily.of(b.file)
        if b.hiresScale == nil { b.hiresScale = 1.5; b.sources["hires"] = "family default" }
        if b.hiresSteps == nil { b.hiresSteps = PictureFamily.hiresSteps }
        if b.hiresDenoise == nil { b.hiresDenoise = fam.hiresDenoise }
        if b.hiresUpscaler == nil { b.hiresUpscaler = fam.hiresUpscalerName }
        if b.width == nil && fam.isIllustrious { b.width = 832; b.height = 1216; b.sources["size"] = "family default" }
    }

    // MARK: HTTP

    static func get(_ url: String) async -> Any? {
        guard let u = URL(string: url) else { return nil }
        var request = URLRequest(url: u, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("MaceItAI/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        if let key = Keychain.get(BestSettingsStore.civitaiKeyName), !key.isEmpty {
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}

/// Values read from the creator's text (single values or ranges).
struct BestTextValues {
    var steps: ClosedRange<Double>? = nil
    var cfg: ClosedRange<Double>? = nil
    var sampler: (String, String)? = nil
    var scheduler: String? = nil
    var clipSkip: Int? = nil
    var size: (Int, Int)? = nil
    var hiresScale: Double? = nil
    var hiresSteps: Int? = nil
    var hiresUpscaler: String? = nil
    var denoise: Double? = nil
    var positive: String? = nil
    var negative: String? = nil
    var loraWeight: ClosedRange<Double>? = nil
}

enum BestTextParser {
    static func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "<br ?/?>|</p>|</li>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func groups(_ text: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { (i: Int) -> String in
            guard let r = Range(m.range(at: i), in: text) else { return "" }
            return String(text[r])
        }
    }

    private static func range(_ g: [String]?) -> ClosedRange<Double>? {
        guard let g = g, let a = Double(g[0]) else { return nil }
        if g.count > 1, let b = Double(g[1]), b >= a { return a...b }
        return a...a
    }

    static func parse(_ t: String) -> BestTextValues {
        var v = BestTextValues()
        let num = "(\\d+(?:\\.\\d+)?)"
        let rangeTail = "(?:\\s*(?:-|–|~|to)\\s*" + num + ")?"
        v.steps = range(groups(t, "steps?\\s*[:=]?\\s*" + num + rangeTail))
        v.cfg = range(groups(t, "cfg(?:\\s*scale)?\\s*[:=]?\\s*" + num + rangeTail))
        if let g = groups(t, "clip\\s*skip\\s*[:=]?\\s*(\\d)") { v.clipSkip = Int(g[0]) }
        if let g = groups(t, "sampler\\s*[:=]?\\s*([A-Za-z0-9+ _\\-]{3,30})") { v.sampler = SamplerNames.map(g[0]) }
        if let g = groups(t, "(?:scheduler|schedule type)\\s*[:=]?\\s*(karras|normal|simple|exponential|sgm_uniform|beta)") {
            v.scheduler = g[0].lowercased()
        }
        if let g = groups(t, "(\\d{3,4})\\s*[x×]\\s*(\\d{3,4})"), let w = Int(g[0]), let h = Int(g[1]), w >= 512, h >= 512 { v.size = (w, h) }
        if let g = groups(t, "(?:hires|hi-res|upscale)\\w*(?:\\s*by)?\\s*[:=x×]?\\s*(1(?:\\.\\d+)?|2(?:\\.0)?)\\s*x?") { v.hiresScale = Double(g[0]) }
        if let g = groups(t, "hires\\s*steps?\\s*[:=]?\\s*(\\d+)") { v.hiresSteps = Int(g[0]) }
        if let g = groups(t, "denois\\w*(?:\\s*strength)?\\s*[:=]?\\s*(0?\\.\\d+)") { v.denoise = Double(g[0]) }
        if let g = groups(t, "(R-ESRGAN 4x\\+ Anime6B|R-ESRGAN 4x\\+|4x-UltraSharp|4x_foolhardy_Remacri|RealESRGAN_x4plus_anime_6B|RealESRGAN_x4plus)") {
            v.hiresUpscaler = SamplerNames.upscaler(g[0])
        }
        if let g = groups(t, "(?:positive|quality)\\s*(?:prompt|tags)?\\s*[:=]\\s*([^\\n]{5,300})") { v.positive = g[0].trimmingCharacters(in: .whitespaces) }
        if let g = groups(t, "negative\\s*(?:prompt)?\\s*[:=]\\s*([^\\n]{5,400})") { v.negative = g[0].trimmingCharacters(in: .whitespaces) }
        v.loraWeight = range(groups(t, "(?:weight|strength)\\s*[:=]?\\s*" + num + rangeTail))
        if let w = v.loraWeight, w.upperBound > 2 { v.loraWeight = nil }
        return v
    }
}

/// "Euler a" → euler_ancestral + normal, "DPM++ 2M Karras" → dpmpp_2m + karras…
enum SamplerNames {
    static func map(_ raw: String) -> (String, String)? {
        let n = raw.lowercased().trimmingCharacters(in: .whitespaces)
        let karras = n.contains("karras")
        if n.hasPrefix("euler a") || n.contains("euler_ancestral") || n.contains("euler ancestral") { return ("euler_ancestral", "normal") }
        if n.contains("dpm++ 2m sde") || n.contains("dpmpp_2m_sde") { return ("dpmpp_2m_sde", karras ? "karras" : "normal") }
        if n.contains("dpm++ 2m") || n.contains("dpmpp_2m") { return ("dpmpp_2m", karras ? "karras" : "normal") }
        if n.contains("dpm++ sde") || n.contains("dpmpp_sde") { return ("dpmpp_sde", karras ? "karras" : "normal") }
        if n.hasPrefix("euler") { return ("euler", "normal") }
        if n.hasPrefix("ddim") { return ("ddim", "ddim_uniform") }
        if n.hasPrefix("lcm") { return ("lcm", "sgm_uniform") }
        return nil
    }

    static func upscaler(_ raw: String) -> String {
        let n = raw.lowercased()
        if n.contains("anime6b") || n.contains("anime_6b") { return "RealESRGAN_x4plus_anime_6B" }
        if n.contains("r-esrgan 4x+") || n.contains("realesrgan_x4plus") { return "RealESRGAN_x4plus" }
        return raw
    }
}

/// The creator's text wins; a text range uses the median of the creator's pictures inside
/// it (else the middle); otherwise the pictures' most common / median values.
enum BestCombiner {
    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    static func mostCommon(_ v: [String]) -> String? {
        var counts: [String: Int] = [:]
        for x in v { counts[x, default: 0] += 1 }
        return counts.max { $0.value < $1.value }?.key
    }

    private static func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    private static func pick(_ text: ClosedRange<Double>?, pics: [Double], count: Int) -> (Double, String)? {
        if let r = text {
            if r.lowerBound == r.upperBound { return (r.lowerBound, "creator's text") }
            let inside = pics.filter { r.contains($0) }
            if let m = median(inside) { return (m, "creator's text + pictures (\(inside.count))") }
            return ((r.lowerBound + r.upperBound) / 2, "creator's text (middle of the range)")
        }
        if let m = median(pics) { return (m, "creator's pictures (\(count))") }
        return nil
    }

    static func combine(text t: BestTextValues, metas: [[String: Any]], into b: inout BestSettings) {
        let n = metas.count
        let steps: [Double] = metas.compactMap { number($0["steps"]) }
        let cfgs: [Double] = metas.compactMap { number($0["cfgScale"]) }
        let denoises: [Double] = metas.compactMap { number($0["Denoising strength"]) }
        if let p = pick(t.steps, pics: steps, count: n) { b.steps = Int(p.0.rounded()); b.sources["steps"] = p.1 }
        if let p = pick(t.cfg, pics: cfgs, count: n) { b.cfg = (p.0 * 2).rounded() / 2; b.sources["cfg"] = p.1 }
        if let s = t.sampler {
            b.sampler = s.0; b.scheduler = s.1; b.sources["sampler"] = "creator's text"; b.sources["scheduler"] = "creator's text"
        } else if let common = mostCommon(metas.compactMap { $0["sampler"] as? String }), let s = SamplerNames.map(common) {
            b.sampler = s.0; b.scheduler = s.1; b.sources["sampler"] = "creator's pictures (\(n))"; b.sources["scheduler"] = "creator's pictures (\(n))"
        }
        if let sch = t.scheduler { b.scheduler = sch; b.sources["scheduler"] = "creator's text" }
        if let c = t.clipSkip {
            b.clipSkip = c; b.sources["clipSkip"] = "creator's text"
        } else if let common = mostCommon(metas.compactMap { number($0["Clip skip"]).map { String(Int($0)) } }), let c = Int(common) {
            b.clipSkip = c; b.sources["clipSkip"] = "creator's pictures (\(n))"
        }
        if let s = t.size {
            b.width = s.0; b.height = s.1; b.sources["size"] = "creator's text"
        } else if let common = mostCommon(metas.compactMap { $0["Size"] as? String }) {
            let parts = common.split(separator: "x").compactMap { Int($0) }
            if parts.count == 2 { b.width = parts[0]; b.height = parts[1]; b.sources["size"] = "creator's pictures (\(n))" }
        }
        if let h = t.hiresScale { b.hiresScale = h; b.sources["hires"] = "creator's text" }
        if let h = t.hiresSteps { b.hiresSteps = h }
        if let d = t.denoise ?? median(denoises) { b.hiresDenoise = d }
        if let u = t.hiresUpscaler ?? mostCommon(metas.compactMap { $0["Hires upscaler"] as? String }).map({ SamplerNames.upscaler($0) }) {
            b.hiresUpscaler = u
        }
        if let p = t.positive { b.positiveTags = p; b.sources["positive"] = "creator's text" }
        if let neg = t.negative {
            b.negative = neg; b.sources["negative"] = "creator's text"
        } else if let common = mostCommon(metas.compactMap { $0["negativePrompt"] as? String }) {
            b.negative = String(common.prefix(400)); b.sources["negative"] = "creator's pictures (\(n))"
        }
        // LoRA weight: the text, else "<lora:name:0.8>" in the creator's prompts.
        let weights: [Double] = metas.compactMap { $0["prompt"] as? String }.compactMap { (p: String) -> Double? in
            guard let re = try? NSRegularExpression(pattern: "<lora:[^:>]+:(\\d(?:\\.\\d+)?)>"),
                  let m = re.firstMatch(in: p, range: NSRange(p.startIndex..., in: p)),
                  let r = Range(m.range(at: 1), in: p) else { return nil }
            return Double(p[r])
        }
        if let p = pick(t.loraWeight, pics: weights, count: weights.count) { b.loraWeight = p.0; b.sources["loraWeight"] = p.1 }
    }
}

/// The 7-day cache per file name, the Civitai key and the auto-apply switch.
@MainActor
enum BestSettingsStore {
    static let civitaiKeyName = "civitai.apiKey"

    static var autoApply: Bool {
        get { UserDefaults.standard.object(forKey: "best.autoApply") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "best.autoApply") }
    }

    private static func key(_ file: String) -> String { "best." + (file as NSString).lastPathComponent.lowercased() }

    static func cached(_ file: String) -> BestSettings? {
        guard let d = UserDefaults.standard.data(forKey: key(file)),
              let b = try? JSONDecoder().decode(BestSettings.self, from: d),
              Date().timeIntervalSince(b.fetchedAt) < 7 * 86_400 else { return nil }
        return b
    }

    static func save(_ b: BestSettings) {
        if let d = try? JSONEncoder().encode(b) { UserDefaults.standard.set(d, forKey: key(b.file)) }
    }

    /// The family from a cached lookup (base model on Civitai), any age.
    nonisolated static func familyFromCache(_ fileStem: String) -> PictureFamily? {
        for ext in ["safetensors", "ckpt"] {
            let k = "best." + (fileStem + "." + ext).lowercased()
            if let d = UserDefaults.standard.data(forKey: k), let b = try? JSONDecoder().decode(BestSettings.self, from: d) {
                return b.family
            }
        }
        return nil
    }

    /// Cached, else built-in (no network): for chat pictures and quick decisions.
    static func known(_ file: String) -> BestSettings? {
        if let c = cached(file) { return c }
        guard var b = BestSettingsFinder.builtIn((file as NSString).lastPathComponent) else { return nil }
        BestSettingsFinder.fillFamilyDefaults(&b)
        return b
    }
}

extension BestSettings {
    /// Same number of pixels as the creator's size, in the current aspect ratio and
    /// orientation, rounded to multiples of 16.
    static func adjustedSize(width w: Int, height h: Int, toWidth cw: Int, toHeight ch: Int) -> (Int, Int) {
        let area = Double(w * h)
        let ratio = Double(max(1, cw)) / Double(max(1, ch))
        let nw = Int((area * ratio).squareRoot() / 16).clamped(to: 16...256) * 16
        let nh = Int((area / ratio).squareRoot() / 16).clamped(to: 16...256) * 16
        return (nw, nh)
    }
}

private extension Int {
    func clamped(to r: ClosedRange<Int>) -> Int { Swift.min(r.upperBound, Swift.max(r.lowerBound, self)) }
}

extension BestSettingsFinder {
    /// Up to 5 matching model pages (Search again / Pick a different model page).
    static func matches(file rawFile: String, lora: Bool) async -> [(id: Int, name: String)] {
        let file = (rawFile as NSString).lastPathComponent
        let stem = (file as NSString).deletingPathExtension
        let q = stem.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? stem
        guard let json = await get("https://civitai.com/api/v1/models?query=\(q)&types=\(lora ? "LORA" : "Checkpoint")&nsfw=true&limit=5") as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return [] }
        var out: [(id: Int, name: String)] = []
        for item in items.prefix(5) {
            for v in ((item["modelVersions"] as? [[String: Any]]) ?? []).prefix(2) {
                guard let id = (v["id"] as? NSNumber)?.intValue else { continue }
                out.append((id, ((item["name"] as? String) ?? "?") + " · " + ((v["name"] as? String) ?? "")))
            }
        }
        return Array(out.prefix(5))
    }
}
