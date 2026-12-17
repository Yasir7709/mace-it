import Foundation

/// The final positive / negative templates per family (app fix › template.positive.<key>).
/// The originals are "{prompt}" and "{negative}", so an untouched template changes nothing.
enum DevPromptTemplates {
    /// The template key for a picture job.
    static func key(family: PictureFamily, turbo: TurboModel?, qwenGenerate: Bool, avatar: Bool) -> String {
        if avatar { return "avatar" }
        if let t = turbo { return t == .zImage ? "zImage" : "krea" }
        if qwenGenerate { return "qwen" }
        return family == .natural ? "qwen" : family.rawValue
    }

    /// Fills the family's templates. `facts` = chat picture facts (look, outfit, nude).
    static func apply(key: String, positive: String, negative: String, facts: ChatPromptFacts?,
                      userText: String) -> (positive: String, negative: String) {
        let rules = RulesStore.shared
        let posT: String = rules.text("template.positive." + key).trimmingCharacters(in: .whitespacesAndNewlines)
        let negT: String = rules.text("template.negative." + key).trimmingCharacters(in: .whitespacesAndNewlines)
        let posSame: Bool = posT.isEmpty || posT == "{prompt}"
        let negSame: Bool = negT.isEmpty || negT == "{negative}"
        if posSame && negSame { return (positive, negative) }
        let parts: [String: String] = self.parts(positive: positive, key: key, facts: facts, userText: userText)
        var outPos: String = positive
        var outNeg: String = negative
        if !posSame {
            var values: [String: String] = parts
            values["prompt"] = positive
            outPos = render(posT, values, tags: !natural(key))
        }
        if !negSame {
            var values: [String: String] = parts
            values["negative"] = negative
            outNeg = render(negT, values, tags: true)
        }
        return (outPos, outNeg)
    }

    static func natural(_ key: String) -> Bool {
        ["zImage", "krea", "qwen", "qwenEdit", "wan", "ltx"].contains(key)
    }

    /// {name} → value; empty parts leave no ", ," behind.
    static func render(_ template: String, _ values: [String: String], tags: Bool) -> String {
        var t: String = template
        for (k, v) in values {
            t = t.replacingOccurrences(of: "{" + k + "}", with: v)
        }
        // Unknown {words} that are part names stay empty.
        for k in partNames where !values.keys.contains(k) {
            t = t.replacingOccurrences(of: "{" + k + "}", with: "")
        }
        t = t.replacingOccurrences(of: "(\\s*,\\s*)+", with: ", ", options: .regularExpression)
        t = t.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        var trimSet = CharacterSet.whitespacesAndNewlines
        trimSet.insert(charactersIn: ",")
        return t.trimmingCharacters(in: trimSet)
    }

    static let partNames: [String] = ["quality", "character_count", "look", "outfit", "pose", "view", "expression",
                                      "location", "lighting", "style", "user_prompt", "removed_clothes_negative",
                                      "quality_negative", "prompt", "negative"]

    /// Sorts the built prompt's tags into the named parts (the same word lists the app uses).
    static func parts(positive: String, key: String, facts: ChatPromptFacts?, userText: String) -> [String: String] {
        let rules = RulesStore.shared
        var out: [String: String] = [:]
        for n in partNames { out[n] = "" }
        let nude: Bool = facts?.nude == true
        out["removed_clothes_negative"] = nude ? rules.list("chat.removedClothesNegative").joined(separator: ", ") : ""
        if natural(key) {
            out["user_prompt"] = positive
            return out
        }
        let family: PictureFamily = PictureFamily(rawValue: key) ?? .sdxlPhoto
        out["quality_negative"] = (family.negativePrefix + family.negativeAdd).joined(separator: ", ")
        let quality: [String] = family.positivePrefix
        let look: Set<String> = Set((facts?.look ?? []).map { CharacterLook.plain($0) })
        let outfit: Set<String> = Set((facts?.outfit ?? []).map { CharacterLook.plain($0) })
        let pose: [String] = rules.list("pose.poseWords")
        let view: [String] = rules.list("pose.viewWords")
        let expression: [String] = rules.list("chat.expressionWords")
        let location: [String] = rules.list("chat.locationWords")
        let lighting: [String] = rules.list("chat.lightingWords")
        let style: [String] = rules.list("chat.photoWords") + PromptHelper.realisticQuality + PromptHelper.animeQuality
        var buckets: [String: [String]] = [:]
        for tag in ScenePic.splitTags(positive) {
            let p: String = CharacterLook.plain(tag)
            let padded: String = " " + p + " "
            let name: String
            if quality.contains(p) || p.hasPrefix("score_") { name = "quality" }
            else if ChatPromptFinal.countTags.contains(p) { name = "character_count" }
            else if look.contains(p) { name = "look" }
            else if outfit.contains(p) || CharacterLook.isClothing(tag) { name = "outfit" }
            else if pose.contains(p) { name = "pose" }
            else if view.contains(p) { name = "view" }
            else if style.contains(p) { name = "style" }
            else if expression.contains(where: { (w: String) -> Bool in PromptBuilder.containsPhrase(padded, w) }) { name = "expression" }
            else if lighting.contains(where: { (w: String) -> Bool in PromptBuilder.containsPhrase(padded, w) }) { name = "lighting" }
            else if location.contains(where: { (w: String) -> Bool in PromptBuilder.containsPhrase(padded, w) }) { name = "location" }
            else { name = "user_prompt" }
            buckets[name, default: []].append(tag)
        }
        for (k, v) in buckets { out[k] = v.joined(separator: ", ") }
        return out
    }
}

// MARK: Chat model request settings (app fix › Chat)

enum DevChatOverrides {
    /// Applies the edited chat model settings to a request body. `native` = Ollama /api/chat.
    static func apply(_ body: inout [String: Any], native: Bool, ollama: Bool) {
        let rules = RulesStore.shared
        if let m = rules.override("chat.model.name") { body["model"] = m }
        var options: [String: Any] = (body["options"] as? [String: Any]) ?? [:]
        if let t = rules.override("chat.temperature").flatMap({ (s: String) -> Double? in Double(s) }) {
            if native { options["temperature"] = t } else { body["temperature"] = t }
        }
        if let p = rules.override("chat.topP").flatMap({ (s: String) -> Double? in Double(s) }) {
            if native { options["top_p"] = p } else { body["top_p"] = p }
        }
        if let n = rules.override("chat.maxReply").flatMap({ (s: String) -> Int? in Int(s) }) {
            if native { options["num_predict"] = n } else { body["max_tokens"] = n }
        }
        if let c = rules.override("chat.contextSize").flatMap({ (s: String) -> Int? in Int(s) }), native || ollama {
            options["num_ctx"] = c
        }
        if let k = rules.override("chat.keepAlive"), native || ollama {
            body["keep_alive"] = Int(k).map { (i: Int) -> Any in i } ?? k
        }
        if !options.isEmpty { body["options"] = options }
    }
}
