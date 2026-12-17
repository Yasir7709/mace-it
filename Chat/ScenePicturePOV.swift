import Foundation

/// Acts with the user (oral, handjob, sex, touching him): the picture shows him from his
/// point of view, with a camera that fits the act, and no framing that conflicts with it.
extension ScenePic {
    private static let userActWords: [String] = [
        "fellatio", "blowjob", "oral", "deepthroat", "handjob", "titjob", "paizuri", "footjob", "sex", "vaginal", "anal",
        "penetration", "missionary", "doggystyle", "doggy style", "cowgirl", "reverse cowgirl", "riding", "straddling",
        "penis", "cock", "dick", "touching him", "his penis", "your penis", "sucking", "licking penis", "cum", "cumshot",
        "mating press", "spooning", "grinding"]
    static let conflictingFramingBuiltIn: [String] = ["cowboy shot", "front view", "face view", "portrait", "selfie",
                                                       "upper body", "face focus", "from front"]

    static func involvesUser(_ text: String) -> Bool {
        let l = " " + text.lowercased() + " "
        return userActWords.contains { l.contains(" " + $0) }
    }

    /// pov, 1boy, male pov + the body part + a fitting camera; conflicting framing removed.
    static func withUserAct(_ tags: String) -> String {
        let l = tags.lowercased()
        var list: [String] = splitTags(tags).filter { (t: String) -> Bool in
            let x = t.lowercased()
            return !conflictingFraming.contains { x.contains($0) }
        }
        var add: [String] = ["pov", "1boy", "male pov"]
        if !l.contains("penis") && !l.contains("cock") && !l.contains("dick") { add.append("penis") }
        let oral: Bool = ["fellatio", "blowjob", "oral", "deepthroat", "handjob", "titjob", "paizuri", "kneeling"].contains { l.contains($0) }
        let behind: Bool = ["doggystyle", "doggy style", "from behind", "all fours", "bent over"].contains { l.contains($0) }
        let lying: Bool = ["missionary", "on back", "lying", "mating press"].contains { l.contains($0) }
        if oral {
            add += ["from above", "looking up at viewer"]
        } else if behind {
            add += ["from behind"]
        } else if lying {
            add += ["from above", "on back"]
        }
        list = add + list
        return dedupeTags(list.joined(separator: ", "))
    }

    /// The character's name or a nickname is never a picture tag ("gabi" for Gabriela).
    static func withoutName(_ tags: String, name: String) -> String {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard n.count >= 3 else { return tags }
        let first: String = n.split(separator: " ").first.map(String.init) ?? n
        let stem = String(first.prefix(3))
        let kept: [String] = splitTags(tags).filter { (t: String) -> Bool in
            let x = t.lowercased().trimmingCharacters(in: .whitespaces)
            if x == n || x == first { return false }
            let oneWord: Bool = !x.contains(" ") && x.allSatisfy { $0.isLetter }
            if oneWord && x.count <= first.count + 2 && x.hasPrefix(stem) && !isOutfitTag(x) && !isNudity(x) { return false }
            return true
        }
        return kept.joined(separator: ", ")
    }
}

extension ScenePic {
    /// Editable in Settings › Advanced › app fix (list.ScenePic.conflictingFraming).
    static var conflictingFraming: [String] { RulesStore.shared.list("list.ScenePic.conflictingFraming") }
}
