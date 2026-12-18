import Foundation

/// The short "!" card of a LoRA: what it does, how to use it, which models it works with.
struct LoRAInfo: Codable, Equatable {
    var does: String
    var trigger: String?
    var strength: String?
    var worksWith: String
    /// "Civitai: <page name>" or "From the file name".
    var source: String
}

/// Civitai page (summarized in plain words) when found, otherwise the file name. Cached per file.
@MainActor
final class LoRAInfoStore: ObservableObject {
    static let shared = LoRAInfoStore()
    @Published private(set) var cache: [String: LoRAInfo] = [:]
    @Published private(set) var loading: Set<String> = []
    private let key = "lora.info.cache"

    private init() {
        if let d = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([String: LoRAInfo].self, from: d) {
            cache = saved
        }
    }

    func info(_ file: String) -> LoRAInfo? { cache[LoRAInfoStore.cacheKey(file)] }

    static func cacheKey(_ file: String) -> String { ((file as NSString).lastPathComponent).lowercased() }

    /// Looks the LoRA up once (Civitai by name); the file name fills in what's missing.
    func load(file: String, fallbackWorksWith: String, knownTrigger: String?, knownStrength: Double?) {
        let k = LoRAInfoStore.cacheKey(file)
        guard cache[k] == nil, !loading.contains(k) else { return }
        loading.insert(k)
        Task { @MainActor in
            var info: LoRAInfo = LoRAInfoStore.fromFileName(file, worksWith: fallbackWorksWith, trigger: knownTrigger,
                                                            strength: knownStrength)
            if let web = await LoRAInfoStore.fromCivitai(file) {
                info.does = web.does.isEmpty ? info.does : web.does
                info.trigger = web.trigger ?? info.trigger
                info.strength = web.strength ?? info.strength
                info.worksWith = web.worksWith.isEmpty ? info.worksWith : web.worksWith
                info.source = web.source
            }
            cache[k] = info
            loading.remove(k)
            if let d = try? JSONEncoder().encode(cache) { UserDefaults.standard.set(d, forKey: key) }
        }
    }

    /// Look the LoRA up again (the cached card is replaced).
    func refresh(file: String, fallbackWorksWith: String, knownTrigger: String?, knownStrength: Double?) {
        cache[LoRAInfoStore.cacheKey(file)] = nil
        load(file: file, fallbackWorksWith: fallbackWorksWith, knownTrigger: knownTrigger, knownStrength: knownStrength)
    }

    // MARK: Sources

    static func humanName(_ file: String) -> String {
        var stem = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        for cut in ["_v", "-v", " v"] {
            if let r = stem.range(of: cut, options: .backwards), stem[r.upperBound...].first?.isNumber == true {
                stem = String(stem[..<r.lowerBound])
            }
        }
        return stem.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    static func fromFileName(_ file: String, worksWith: String, trigger: String?, strength: Double?) -> LoRAInfo {
        let name: String = humanName(file)
        return LoRAInfo(does: "Adds the “\(name)” look or effect to the picture.", trigger: trigger,
                        strength: strength.map { String(format: "%.2f", $0) }, worksWith: worksWith,
                        source: "From the file name (no Civitai page found)")
    }

    /// Civitai search by the file's name (LoRA type): description, trigger words, base model.
    static func fromCivitai(_ file: String) async -> LoRAInfo? {
        let stem = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        let q = humanName(stem).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? stem
        guard let json = await BestSettingsFinder.get("https://civitai.com/api/v1/models?query=\(q)&types=LORA&nsfw=true&limit=3") as? [String: Any],
              let items = json["items"] as? [[String: Any]], let item = items.first else { return nil }
        let version: [String: Any] = ((item["modelVersions"] as? [[String: Any]]) ?? []).first ?? [:]
        let html: String = ((item["description"] as? String) ?? "") + " " + ((version["description"] as? String) ?? "")
        let text: String = plain(html)
        let trigger: String? = ((version["trainedWords"] as? [String]) ?? []).filter { !$0.isEmpty }.prefix(3).joined(separator: ", ")
        let base: String = (version["baseModel"] as? String) ?? ""
        return LoRAInfo(does: firstSentence(text), trigger: (trigger ?? "").isEmpty ? nil : trigger,
                        strength: strengthHint(text), worksWith: base,
                        source: "Civitai: " + ((item["name"] as? String) ?? "page"))
    }

    /// HTML → plain text.
    static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One short sentence (at most ~160 characters).
    static func firstSentence(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var s: String = text
        if let r = text.range(of: "[.!?](\\s|$)", options: .regularExpression) { s = String(text[..<r.upperBound]) }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.count > 160 { s = String(s.prefix(157)) + "…" }
        return s
    }

    /// "strength 0.6-0.8" / "weight: 0.7" in the creator's text.
    static func strengthHint(_ text: String) -> String? {
        let pattern = "(?i)(strength|weight)[^0-9]{0,12}([0-2](?:\\.[0-9]+)?(?:\\s*[-–~]\\s*[0-2](?:\\.[0-9]+)?)?)"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), m.numberOfRanges > 2,
              let r = Range(m.range(at: 2), in: text) else { return nil }
        return String(text[r])
    }
}
