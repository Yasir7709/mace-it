import Foundation

/// "Auto quality tags" (Settings › Generation, default on): the quality words each model
/// family expects, added at the START of the prompt when missing, plus its negative words.
/// Only one family's tags, never duplicates of what was typed. iPhone and PC alike.
enum QualityTags {
    enum Family: String {
        case pony, anime, realistic
    }

    static let key = "autoQualityTags"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static let ponyPositiveBuiltIn: [String] = ["score_9", "score_8_up", "score_7_up"]
    static let ponyNegativeBuiltIn: [String] = ["score_4", "score_5", "score_6"]
    static let animePositiveBuiltIn: [String] = ["masterpiece", "best quality", "amazing quality", "very aesthetic", "absurdres"]
    static let animeNegativeBuiltIn: [String] = ["bad quality", "worst quality", "worst detail", "lowres", "sketch", "bad anatomy",
                                          "bad hands", "extra fingers", "watermark", "signature"]

    /// The family from the model's name (and its SDXL style). Realistic models first, so
    /// "WAI REALISM" isn't taken for an anime WAI model.
    static func family(name: String, style: SDXLStyle? = nil) -> Family? {
        let n = name.lowercased()
        let realistic: [String] = ["realvis", "cyberrealistic", "juggernaut", "wai realism", "wai_realism", "wai-realism",
                                   "wairealism", "realism"]
        if realistic.contains(where: { n.contains($0) }) { return .realistic }
        if n.contains("pony") || style == .pony { return .pony }
        let anime: [String] = ["illustrious", "wai-nsfw", "wai_nsfw", "wainsfw", "wai nsfw", "waiillustrious", "noob",
                               "novaanime", "nova anime", "nova_anime", "nova-anime"]
        if anime.contains(where: { n.contains($0) }) || style == .illustrious || style == .noobai { return .anime }
        return nil
    }

    private static func plain(_ tag: String) -> String {
        tag.lowercased()
            .replacingOccurrences(of: "[()\\[\\]{}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: ":[0-9.]+$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func tags(_ text: String) -> [String] {
        text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The prompt and negative with this family's tags (positive at the start, missing only).
    static func apply(positive: String, negative: String, name: String, style: SDXLStyle? = nil,
                      atEnd: Bool = false) -> (positive: String, negative: String) {
        guard enabled, let fam = family(name: name, style: style), fam != .realistic else { return (positive, negative) }
        let pos: [String] = fam == .pony ? ponyPositive : animePositive
        let neg: [String] = fam == .pony ? ponyNegative : animeNegative
        let have: Set<String> = Set(tags(positive).map { plain($0) })
        let missing: [String] = pos.filter { !have.contains($0) }
        let newPositive: String = missing.isEmpty ? positive
            : (atEnd ? positive + ", " + missing.joined(separator: ", ") : missing.joined(separator: ", ") + ", " + positive)
        let haveNeg: Set<String> = Set(tags(negative).map { plain($0) })
        let missingNeg: [String] = neg.filter { !haveNeg.contains($0) }
        let base = negative.trimmingCharacters(in: .whitespacesAndNewlines)
        let newNegative: String = missingNeg.isEmpty ? negative
            : (base.isEmpty ? "" : base + ", ") + missingNeg.joined(separator: ", ")
        return (newPositive, newNegative)
    }
}

extension QualityTags {
    /// Editable in Settings › Advanced › app fix (list.QualityTags.ponyPositive).
    static var ponyPositive: [String] { RulesStore.shared.list("list.QualityTags.ponyPositive") }
}

extension QualityTags {
    /// Editable in Settings › Advanced › app fix (list.QualityTags.ponyNegative).
    static var ponyNegative: [String] { RulesStore.shared.list("list.QualityTags.ponyNegative") }
}

extension QualityTags {
    /// Editable in Settings › Advanced › app fix (list.QualityTags.animePositive).
    static var animePositive: [String] { RulesStore.shared.list("list.QualityTags.animePositive") }
}

extension QualityTags {
    /// Editable in Settings › Advanced › app fix (list.QualityTags.animeNegative).
    static var animeNegative: [String] { RulesStore.shared.list("list.QualityTags.animeNegative") }
}
