import Foundation

/// Realistic (photo look, Lustify Endgame) or Anime (Danbooru tags, waiIllustriousSDXL_v170).
enum CharacterStyle: String, CaseIterable {
    case realistic, anime

    var title: String { self == .realistic ? "Realistic" : "Anime" }
}

/// Age: an exact number, picked at random (21–38… per the randomizer), or none at all.
enum CharacterAgeMode: String, CaseIterable {
    case number, auto, off

    var title: String {
        switch self {
        case .number: return "Number"
        case .auto: return "Auto"
        case .off: return "Off"
        }
    }

    var next: CharacterAgeMode {
        switch self {
        case .number: return .auto
        case .auto: return .off
        case .off: return .number
        }
    }
}

extension ChatCharacter {
    /// Existing characters: Anime when their picture model is Illustrious anime, else Realistic.
    var style: CharacterStyle {
        get {
            if let s = styleRaw, let v = CharacterStyle(rawValue: s) { return v }
            if let m = serverModel, PictureFamily.of(m) == .illustriousAnime { return .anime }
            return .realistic
        }
        set { styleRaw = newValue.rawValue }
    }

    var ageMode: CharacterAgeMode {
        get { CharacterAgeMode(rawValue: ageModeRaw ?? "") ?? .number }
        set { ageModeRaw = newValue.rawValue }
    }

    /// The age written in looks and prompts (nil with "Off" unless the Appearance names one).
    var ageForPrompts: Int? {
        guard ageMode == .off else { return age }
        let a = appearance.lowercased()
        guard let r = a.range(of: "(\\d{2})[- ]year[- ]old", options: .regularExpression) else { return nil }
        return Int(a[r].prefix(2))
    }
}

extension PCLink {
    /// The server model a character's pictures use: picked by hand, else the style's model
    /// (Realistic → Lustify Endgame, Anime → waiIllustriousSDXL_v170) when it's on the server,
    /// else the chat SDXL model.
    func characterModel(_ c: ChatCharacter?) -> String? {
        let list: [String] = lists.checkpoints
        if let m = c?.serverModel, list.isEmpty || list.contains(m) { return m }
        guard let c = c else { return chatSDXLModel }
        let want: (String) -> Bool = c.style == .anime
            ? { (f: String) -> Bool in f.lowercased().contains("waiillustrioussdxl") }
            : { (f: String) -> Bool in let n = f.lowercased(); return n.contains("lustify") && n.contains("endgame") }
        let alt: (String) -> Bool = c.style == .anime
            ? { (f: String) -> Bool in PictureFamily.of(f) == .illustriousAnime }
            : { (f: String) -> Bool in f.lowercased().contains("lustify") }
        let named: [String] = list.filter { (($0 as NSString).lastPathComponent).lowercased().contains("v170") }
        if c.style == .anime, let v = named.first(where: want) { return v }
        return list.first(where: want) ?? list.first(where: alt) ?? chatSDXLModel
    }
}
