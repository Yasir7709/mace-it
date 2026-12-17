import Foundation

/// What the final chat picture prompt must follow (set by the chat, used on the server).
struct ChatPromptFacts {
    /// LOOK tags (one hairstyle) and the CURRENT outfit tags (never the default when nude).
    var look: [String] = []
    var outfit: [String] = []
    /// Pose / view / body tags the person asked for in their message.
    var requested: [String] = []
    var nude: Bool = false
    var male: Bool = false
    /// "wearing a hoodie → completely nude" (Info).
    var outfitChange: String = ""
}

/// The last pass over a chat picture prompt: removes contradicting tags, keeps one hairstyle,
/// no clothes when nude, the requested pose / view weighted, and the Illustrious tag order.
enum ChatPromptFinal {
    static func fix(_ positive: String, facts f: ChatPromptFacts, family: PictureFamily) -> (positive: String, removed: [String]) {
        let rules = RulesStore.shared
        var removed: [String] = []
        var tags: [String] = ScenePic.splitTags(positive)
        // Weighted groups "(a, b, c:1.2)" are opened for Illustrious (tags, not groups).
        if family.isIllustrious { tags = tags.flatMap { (t: String) -> [String] in expand(t) } }
        let requested: [String] = f.requested.map { CharacterLook.plain($0) }.filter { !$0.isEmpty }
        let requestedSet: Set<String> = Set(requested)
        let poseWords: [String] = rules.list("pose.poseWords")
        let viewWords: [String] = rules.list("pose.viewWords")
        let outfitPlain: Set<String> = Set(f.outfit.map { CharacterLook.plain($0) })
        // 1) Nude: no clothing or shoe words, only the always-worn accessories (and what was asked for).
        if f.nude {
            tags = tags.filter { (t: String) -> Bool in
                let p = CharacterLook.plain(t)
                let drop: Bool = CharacterLook.isClothing(t) && !outfitPlain.contains(p) && !requestedSet.contains(p)
                    || p.hasPrefix("wearing ") && !outfitPlain.contains(String(p.dropFirst(8)))
                if drop { removed.append(p) }
                return !drop
            }
        }
        // 2) One hairstyle (the first one, the look's).
        var hairSeen = false
        tags = tags.filter { (t: String) -> Bool in
            guard CharacterLook.hairstyle(of: t) != nil else { return true }
            if hairSeen { removed.append(CharacterLook.plain(t)); return false }
            hairSeen = true
            return true
        }
        // 3) The requested pose / view wins.
        if !requested.isEmpty {
            var kill: Set<String> = []
            for line in rules.text("pose.contradictions").components(separatedBy: "\n") {
                let parts = line.components(separatedBy: "=>")
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                guard requested.contains(where: { $0 == key || $0.contains(key) }) else { continue }
                for w in parts[1].components(separatedBy: ",") {
                    let v = w.trimmingCharacters(in: .whitespaces).lowercased()
                    if !v.isEmpty { kill.insert(v) }
                }
            }
            let askedPose: Bool = requested.contains { (r: String) -> Bool in poseWords.contains(r) }
            let askedView: Bool = requested.contains { (r: String) -> Bool in viewWords.contains(r) }
            tags = tags.filter { (t: String) -> Bool in
                let p = CharacterLook.plain(t)
                if requestedSet.contains(p) { return true }
                var drop: Bool = kill.contains(p)
                // A new pose removes any other pose (remembered, or from the location).
                if askedPose && poseWords.contains(p) { drop = true }
                if askedView && ["front view", "from front", "facing viewer"].contains(p) { drop = true }
                if drop { removed.append(p) }
                return !drop
            }
        }
        // 4) Weights: only on the requested pose / view; never on a pose from the location.
        let weight: Double = rules.double("pose.weight")
        tags = tags.compactMap { (t: String) -> String? in
            let p = CharacterLook.plain(t)
            if requestedSet.contains(p) { return nil }    // added once below, weighted
            if (poseWords.contains(p) || viewWords.contains(p)) && t.contains(":") { return p }
            return t
        }
        let weighted: [String] = requested.map { (r: String) -> String in
            "(" + r + ":" + trimmed(weight) + ")"
        }
        // 5) Order.
        var out: [String]
        if family.isIllustrious {
            let photo: [String] = rules.list("chat.photoWords")
            tags = tags.filter { (t: String) -> Bool in
                let p = CharacterLook.plain(t)
                if photo.contains(p) && !family.positivePrefix.contains(p) { removed.append(p); return false }
                // No sentences for Danbooru models.
                if p.split(separator: " ").count > 7 { removed.append(p); return false }
                return true
            }
            out = ordered(tags, requested: weighted, facts: f, family: family)
        } else {
            // Other families keep their order; the request goes right after the look.
            let lookPlain: Set<String> = Set(f.look.map { CharacterLook.plain($0) })
            let lastLook: Int = tags.lastIndex { (t: String) -> Bool in
                lookPlain.contains(CharacterLook.plain(t)) || t.contains(":1.2)")
            } ?? -1
            out = tags
            out.insert(contentsOf: weighted, at: min(out.count, lastLook + 1))
        }
        var seen: Set<String> = []
        out = out.filter { (t: String) -> Bool in
            let k = CharacterLook.plain(t)
            guard !k.isEmpty, !seen.contains(k) else { return false }
            seen.insert(k)
            return true
        }
        var uniqueRemoved: [String] = []
        for r in removed where !uniqueRemoved.contains(r) { uniqueRemoved.append(r) }
        return (out.joined(separator: ", "), uniqueRemoved)
    }

    private static func trimmed(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.1f", v) : String(format: "%g", v)
    }

    /// "(a, b, c:1.2)" → ["a", "b", "c"]; anything else stays.
    static func expand(_ tag: String) -> [String] {
        let t = tag.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("("), t.hasSuffix(")"), t.contains(",") else { return [tag] }
        let inner = PromptWeights.strip(t)
        return CharacterLook.tags(inner)
    }

    enum Group: String {
        case quality, count, look, outfit, request, other, expression, location, lighting
    }

    static let countTags: [String] = ["1girl", "1boy", "solo", "2girls", "2boys", "1other", "multiple girls", "hetero", "couple", "solo focus"]

    /// quality → 1girl / solo → LOOK → outfit → requested pose / view / body → expression →
    /// location → lighting (Danbooru tags).
    static func ordered(_ tags: [String], requested: [String], facts f: ChatPromptFacts, family: PictureFamily) -> [String] {
        let rules = RulesStore.shared
        let quality: [String] = family.positivePrefix
        let lookPlain: Set<String> = Set(f.look.map { CharacterLook.plain($0) })
        let outfitPlain: Set<String> = Set(f.outfit.map { CharacterLook.plain($0) })
        let nudeWords: [String] = rules.list("chat.nudeTags") + ["nude", "completely nude", "naked", "topless", "bottomless", "shirtless"]
        let expression: [String] = rules.list("chat.expressionWords")
        let location: [String] = rules.list("chat.locationWords")
        let lighting: [String] = rules.list("chat.lightingWords")
        var buckets: [Group: [String]] = [:]
        func group(_ t: String) -> Group {
            let p = CharacterLook.plain(t)
            let padded = " " + p + " "
            if quality.contains(p) || p.hasPrefix("score_") { return .quality }
            if countTags.contains(p) { return .count }
            if lookPlain.contains(p) { return .look }
            if outfitPlain.contains(p) || nudeWords.contains(p) || CharacterLook.isClothing(t) { return .outfit }
            if expression.contains(where: { PromptBuilder.containsPhrase(padded, $0) }) { return .expression }
            if lighting.contains(where: { PromptBuilder.containsPhrase(padded, $0) }) { return .lighting }
            if location.contains(where: { PromptBuilder.containsPhrase(padded, $0) }) { return .location }
            return .other
        }
        for t in tags { buckets[group(t), default: []].append(t) }
        buckets[.request] = requested
        if (buckets[.count] ?? []).isEmpty { buckets[.count] = f.male ? ["1boy", "solo"] : ["1girl", "solo"] }
        var order: [Group] = rules.list("chat.tagOrder").compactMap { Group(rawValue: $0) }
        if order.isEmpty { order = [.quality, .count, .look, .outfit, .request, .expression, .location, .lighting] }
        if let r = order.firstIndex(of: .request) { order.insert(.other, at: r + 1) } else { order.append(.other) }
        for g in [Group.quality, .count, .look, .outfit, .request, .expression, .location, .lighting] where !order.contains(g) {
            order.append(g)
        }
        return order.flatMap { buckets[$0] ?? [] }
    }

    /// Pose / view / body tags the person's message asks for.
    static func requestedTags(_ said: String) -> [String] {
        guard !said.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let p: PoseState = PosePrompt.apply(message: said, to: PoseState())
        var out: [String] = [p.view, p.pose, p.focus].compactMap { $0 }
        let t = " " + said.lowercased() + " "
        for w in RulesStore.shared.list("pose.viewWords") + RulesStore.shared.list("pose.poseWords")
        where PromptBuilder.containsPhrase(t, w) && !out.contains(w) {
            // "legs spread" and "spread legs" are the same request.
            if w == "legs spread" && out.contains("spread legs") { continue }
            if out.contains(where: { (o: String) -> Bool in o.contains(w) || w.contains(o) }) { continue }
            out.append(w)
        }
        return out
    }
}
