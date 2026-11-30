import Foundation

/// "Fast" (short replies) or "Detailed" (longer replies).
enum ChatReplyMode: String, CaseIterable, Identifiable {
    case fast, detailed
    var id: String { rawValue }
    var title: String { self == .fast ? "Fast" : "Detailed" }
    var maxTokens: Int { self == .fast ? 220 : 700 }
    var rule: String {
        self == .fast
            ? "Keep replies short: 1 to 3 sentences, like real chat messages."
            : "Give fuller, more descriptive replies (a short paragraph or two) while staying natural."
    }
}

/// How the scene prompt must be written for the selected image model.
enum ChatPromptStyle {
    /// Realistic SD 1.5 / SDXL: natural sentences.
    case natural
    /// Illustrious / Pony / NoobAI: comma-separated tags.
    case tags(SDXLStyle)

    static func forModel(_ model: ImportedModel?) -> ChatPromptStyle {
        guard let m = model, m.isSDXL else { return .natural }
        switch m.sdxlStyle {
        case .pony, .illustrious, .noobai: return .tags(m.sdxlStyle)
        case .standard: return .natural
        }
    }

    var instruction: String {
        switch self {
        case .natural:
            return "Write the image prompt as natural descriptive English sentences, like a detailed photo caption."
        case .tags:
            return "Write the image prompt as comma-separated Danbooru-style tags (for example: 1girl, solo, white sundress, beach, sunset, smiling, looking at viewer, from side)."
        }
    }

    /// Quality words added to every picture for this model type.
    var qualityTags: String {
        switch self {
        case .natural:
            return "photorealistic, highly detailed, sharp focus, natural lighting, high quality photo"
        case .tags(let style):
            if style == .pony { return "score_9, score_8_up, score_7_up, source_anime" }
            return "masterpiece, best quality, very aesthetic, absurdres"
        }
    }

    var isTags: Bool {
        if case .tags = self { return true }
        return false
    }
}

enum ChatPrompts {
    static let openTag = "<image>"
    static let closeTag = "</image>"

    /// System prompt: who the character is, how long to reply, and the picture rule.
    static func system(for c: ChatCharacter, mode: ChatReplyMode, style: ChatPromptStyle) -> String {
        var lines: [String] = []
        lines.append("You are \(c.name), a \(c.age)-year-old adult. Stay in character as \(c.name) at all times and talk naturally, like a real person in a private chat. Never say you are an AI or a language model.")
        if !c.personality.isEmpty { lines.append("Personality and how you talk: \(c.personality)") }
        if !c.appearance.isEmpty { lines.append("Your appearance: \(c.appearance)") }
        lines.append(mode.rule)
        lines.append("Pictures: when the user asks for a photo, selfie or picture (or when sending one clearly fits the story), reply in character AND add one extra line at the very end, exactly in this format:")
        lines.append("\(openTag)detailed Stable Diffusion prompt here\(closeTag)")
        lines.append("The image prompt must describe the CURRENT scene from the chat: your outfit, the place, your pose and action, the lighting and the camera angle (for example \"mirror selfie\", \"close-up selfie\", \"photo from the side\"). \(style.instruction) Do not describe your face, hair or body in it (they are added automatically). Everyone shown is an adult. Never talk about the \(openTag) line itself and only add it when a picture is sent.")
        return lines.joined(separator: "\n\n")
    }

    /// Second try when the model forgot the tag.
    static func fallbackRequest(style: ChatPromptStyle) -> String {
        "Now write ONLY the image prompt for the picture you are sending, describing the current scene (outfit, place, pose, action, lighting, camera angle). \(style.instruction) Answer with exactly one line in this format: \(openTag)...\(closeTag)"
    }

    /// The text to show while streaming: everything before the picture line.
    static func visibleText(_ raw: String) -> String {
        var text = raw
        if let r = text.range(of: openTag) {
            text = String(text[..<r.lowerBound])
        } else {
            // Hide a tag that is still arriving ("<im").
            for n in stride(from: openTag.count - 1, through: 1, by: -1) {
                let prefix = String(openTag.prefix(n))
                if text.hasSuffix(prefix) {
                    text = String(text.dropLast(n))
                    break
                }
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The scene prompt inside <image>…</image> (tolerates a missing closing tag).
    static func scenePrompt(in raw: String) -> String? {
        guard let start = raw.range(of: openTag) else { return nil }
        var rest = String(raw[start.upperBound...])
        if let end = rest.range(of: closeTag) { rest = String(rest[..<end.lowerBound]) }
        let cleaned = rest.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count >= 3 ? cleaned : nil
    }

    /// The user clearly asks for a picture ("send a selfie", "show me", "send a pic"…).
    static func asksForPicture(_ text: String) -> Bool {
        let t = text.lowercased()
        let phrases = ["selfie", "send a pic", "send me a pic", "send pic", "send a photo", "send me a photo",
                       "send a picture", "send me a picture", "show me", "take a pic", "take a photo",
                       "take a picture", "pic of you", "photo of you", "picture of you", "what do you look like",
                       "let me see you", "send another", "another pic", "another photo"]
        return phrases.contains { t.contains($0) }
    }

    /// True when the text describes someone under 18: then no picture is made.
    static func mentionsMinor(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        let words = ["child", "children", "kid", "kids", "minor", "minors", "underage", "under-age", "under age",
                     "teen", "teens", "teenager", "teenage", "preteen", "pre-teen", "loli", "lolita", "shota",
                     "toddler", "infant", "schoolgirl", "schoolboy", "little girl", "little boy", "young girl",
                     "young boy", "middle school", "elementary school", "junior high", "high schooler",
                     "high school student", "aged down", "childlike", "child-like"]
        for w in words {
            let pattern = "(?<![a-z])" + NSRegularExpression.escapedPattern(for: w) + "(?![a-z])"
            if t.range(of: pattern, options: .regularExpression) != nil { return true }
        }
        // "16 years old", "15yo", "17-year-old", "age 12"
        let agePatterns = ["(?<![0-9])(1[0-7]|[1-9])\\s*(-|\\s)?(years?|yrs?)(-|\\s)?old",
                           "(?<![0-9])(1[0-7]|[1-9])\\s*(yo|y/o|y\\.o\\.)(?![a-z])",
                           "aged?\\s+(1[0-7]|[1-9])(?![0-9])"]
        for p in agePatterns where t.range(of: p, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    /// Final picture prompt: appearance + the model's scene + quality tags for the model type.
    static func finalPrompt(character c: ChatCharacter, scene: String, style: ChatPromptStyle) -> String {
        let appearance = c.appearance.trimmingCharacters(in: .whitespacesAndNewlines)
        let agePart = appearance.lowercased().contains("year") ? "" : "\(c.age)-year-old adult"
        let trigger = c.triggerWords.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if style.isTags {
            parts.append(style.qualityTags)
            if !trigger.isEmpty { parts.append(trigger) }
            if !agePart.isEmpty { parts.append("adult") }
            if !appearance.isEmpty { parts.append(appearance) }
            parts.append(scene)
            return parts.joined(separator: ", ")
        }
        var lead = [agePart, appearance].filter { !$0.isEmpty }.joined(separator: " ")
        if !trigger.isEmpty { lead = trigger + ", " + lead }
        if !lead.isEmpty { parts.append(lead) }
        parts.append(scene)
        parts.append(style.qualityTags)
        return parts.joined(separator: ". ").replacingOccurrences(of: "..", with: ".")
    }

    /// Words added to the negative prompt of chat pictures.
    static let safetyNegative: String = "child, teen, underage, minor, childlike"
}
