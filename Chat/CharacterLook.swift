import Foundation

/// A character's LOOK (body, face, skin, hair, eyes, makeup, always-worn accessories) and
/// OUTFIT (clothes and shoes = the default outfit), and the one-hairstyle rule.
enum CharacterLook {
    /// Words that make a tag clothing (besides the PromptBuilder clothing kinds).
    static var outfitWords: [String] { RulesStore.shared.list("look.outfitWords") }
    /// Accessories that are always worn: they stay in LOOK, also when nude.
    static var accessoryWords: [String] { RulesStore.shared.list("look.accessoryWords") }
    /// Hairstyle tags (only one stays in LOOK).
    static var hairstyleWords: [String] { RulesStore.shared.list("look.hairstyles") }

    static func tags(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func plain(_ tag: String) -> String {
        ScenePic.plainTag(tag).lowercased()
    }

    static func isAccessory(_ tag: String) -> Bool {
        let t = " " + plain(tag) + " "
        return accessoryWords.contains { PromptBuilder.containsPhrase(t, $0) }
    }

    /// A clothing or shoe tag (accessories are not clothing).
    static func isClothing(_ tag: String) -> Bool {
        if isAccessory(tag) { return false }
        let p = plain(tag)
        if !PromptBuilder.clothingHits(PromptBuilder.tokens(p)).isEmpty { return true }
        let t = " " + p + " "
        return outfitWords.contains { PromptBuilder.containsPhrase(t, $0) }
    }

    static func hairstyle(of tag: String) -> String? {
        let t = " " + plain(tag) + " "
        // Longest first: "high ponytail" before "ponytail".
        let sorted: [String] = hairstyleWords.sorted { $0.count > $1.count }
        return sorted.first { PromptBuilder.containsPhrase(t, $0) }
    }

    /// Saved look → (LOOK, OUTFIT): clothing and shoe tags move to OUTFIT; one hairstyle.
    static func split(_ appearance: String) -> (look: String, outfit: String) {
        var look: [String] = []
        var outfit: [String] = []
        for t in tags(appearance) {
            if isClothing(t) { outfit.append(t) } else { look.append(t) }
        }
        return (oneHairstyle(look).joined(separator: ", "), outfit.joined(separator: ", "))
    }

    /// Keeps the first hairstyle tag and drops the others.
    static func oneHairstyle(_ list: [String]) -> [String] {
        var seen = false
        return list.filter { (t: String) -> Bool in
            guard hairstyle(of: t) != nil else { return true }
            if seen { return false }
            seen = true
            return true
        }
    }

    /// LOOK with the hairstyle replaced (a hairstyle the person asked for in chat).
    static func withHairstyle(_ look: [String], _ style: String?) -> [String] {
        guard let s = style, !s.isEmpty else { return oneHairstyle(look) }
        var out: [String] = look.filter { hairstyle(of: $0) == nil }
        let hairAt: Int = out.firstIndex { plain($0).contains("hair") } ?? min(1, out.count)
        out.insert(s, at: min(out.count, hairAt + 1))
        return out
    }

    /// A hairstyle the person asks for ("put your hair in a messy bun") or nil.
    static func requestedHairstyle(_ text: String) -> String? {
        let t = " " + text.lowercased() + " "
        guard t.contains("hair") || t.contains("ponytail") || t.contains("bun") || t.contains("braid")
                || t.contains("twintail") || t.contains("pigtail") else { return nil }
        let sorted: [String] = hairstyleWords.sorted { $0.count > $1.count }
        return sorted.first { PromptBuilder.containsPhrase(t, $0) }
    }
}

extension ChatCharacter {
    /// LOOK only (clothes moved to the default outfit; one hairstyle).
    var lookText: String {
        let parts = CharacterLook.split(appearance)
        return parts.look
    }

    /// The default outfit (saved, else the clothing found in an old look).
    var defaultOutfit: String {
        if let o = outfit?.trimmingCharacters(in: .whitespacesAndNewlines), !o.isEmpty { return o }
        return CharacterLook.split(appearance).outfit
    }

    /// Old characters: the look is split once into Look + Default outfit, one hairstyle.
    mutating func splitLookAndOutfit() {
        guard outfit == nil else { return }
        let parts = CharacterLook.split(appearance)
        appearance = parts.look
        outfit = parts.outfit
    }
}
