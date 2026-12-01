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

/// THE place that decides whether the user's latest message asks to see a picture.
/// Add more phrases here (lower-case; Arabic works as written).
enum PictureRequest {
    static let phrases: [String] = [
        // English
        "show me", "send a pic", "send me a pic", "send pic", "send a photo", "send me a photo",
        "send a picture", "send me a picture", "send a selfie", "send me a selfie", "take a selfie",
        "selfie", "send another", "another pic", "another photo", "another picture", "one more pic",
        "take a pic", "take a photo", "take a picture", "pic of you", "photo of you", "picture of you",
        "create a photo", "create a picture", "create an image", "make a photo", "make a picture",
        "make an image", "generate a photo", "generate a picture", "generate an image", "draw me",
        "i wanna see", "i want to see", "let me see", "can i see", "what do you look like",
        "what are you wearing", "your outfit", "show your", "show yourself",
        // Arabic
        "صورة", "صوره", "وريني", "ورني", "ارسلي صورة", "ارسلي صوره", "أرسلي صورة", "سيلفي", "ابي اشوف", "ابغى اشوف"
    ]

    /// True when the text clearly asks to see something.
    static func asks(_ text: String) -> Bool {
        let t = text.lowercased()
        return phrases.contains { t.contains($0) }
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

    /// System prompt: who the character is and how to talk. No picture rules here:
    /// the app adds them to a message only when the user asked for a picture.
    static func system(for c: ChatCharacter, mode: ChatReplyMode, canSeeImages: Bool = false) -> String {
        var lines: [String] = []
        lines.append("You are \(c.name), a \(c.age)-year-old adult. Stay in character as \(c.name) at all times and talk naturally, like a real person in a private chat. Never say you are an AI or a language model.")
        if !c.personality.isEmpty { lines.append("Personality and how you talk: \(c.personality)") }
        if !c.appearance.isEmpty { lines.append("Your appearance: \(c.appearance)") }
        lines.append(mode.rule)
        lines.append("Always answer in normal conversational sentences. Never write lists of tags, keywords or image prompts, and never write \(openTag) unless the message explicitly asks you to.")
        if canSeeImages {
            lines.append("You can see photos the user attaches: look at them carefully, describe them or read any text in them when asked, and react in character.")
        } else {
            lines.append("You cannot see photos or images the user attaches. If they send one, say kindly that you can't see it.")
        }
        return lines.joined(separator: "\n\n")
    }

    /// Added to the user's message when the app decided a picture will be sent.
    static func pictureInstruction(style: ChatPromptStyle) -> String {
        "\n\n[The user wants a picture now. Reply in character with a short message as you send it, then add ONE last line exactly like this: \(openTag)image prompt\(closeTag) — the image prompt describes the CURRENT scene from the chat: your outfit, the place, your pose and action, the lighting and the camera angle (for example \"mirror selfie\", \"close-up selfie\", \"photo from the side\"). \(style.instruction) Do not describe your face, hair, eyes or body (they are added automatically).]"
    }

    /// Asked once more when a picture was wanted but the tag was missing.
    static func fallbackRequest(style: ChatPromptStyle) -> String {
        "Now write ONLY the image prompt for the picture you are sending, describing the current scene (outfit, place, pose, action, lighting, camera angle). \(style.instruction) Answer with exactly one line in this format: \(openTag)...\(closeTag)"
    }

    /// Asked once when the reply was empty or looked like a prompt.
    static let plainReplyReminder: String = "[Reply again to my last message in character, as a normal chat message in full sentences. No tags, no lists, no image prompts.]"

    /// Short in-character line used when the model gave nothing usable.
    static func fallbackLine(withPicture: Bool) -> String {
        withPicture ? "here you go 😊" : "hmm, say that again? 😊"
    }

    /// The text to show while streaming: everything before the picture line.
    /// Removes any "thinking" (<think>…</think>); an unfinished <think> hides the rest.
    static func stripThinking(_ raw: String) -> String {
        var text = raw
        while let open = text.range(of: "<think>") {
            if let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                text = String(text[..<open.lowerBound])
                break
            }
        }
        // Templates with thinking off may start the reply with a bare "</think>".
        text = text.replacingOccurrences(of: "</think>", with: "")
        return text
    }

    static func visibleText(_ raw: String) -> String {
        var text = stripThinking(raw)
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
        // A stray closing tag (or a tag the model wrote without the opening one).
        text = text.replacingOccurrences(of: closeTag, with: "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The scene prompt inside <image>…</image> (tolerates a missing closing tag).
    static func scenePrompt(in rawText: String) -> String? {
        let raw = stripThinking(rawText)
        guard let start = raw.range(of: openTag) else { return nil }
        var rest = String(raw[start.upperBound...])
        if let end = rest.range(of: closeTag) { rest = String(rest[..<end.lowerBound]) }
        let cleaned = rest.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count >= 3 ? cleaned : nil
    }

    /// True when a reply is really an image prompt / tag list and must not be shown.
    static func looksLikePromptText(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.contains(openTag) || t.contains(closeTag) { return true }
        let markers = ["1girl", "1boy", "masterpiece", "best quality", "score_9", "absurdres", "looking at camera",
                       "looking at viewer", "highly detailed", "8k", "photorealistic", "solo,", "upper body",
                       "cowboy shot", "depth of field"]
        let markerCount = markers.filter { t.contains($0) }.count
        let commas = t.filter { $0 == "," }.count
        let words = t.split(whereSeparator: { $0 == " " || $0 == "\n" }).count
        let sentenceEnds = t.filter { $0 == "." || $0 == "!" || $0 == "?" }.count
        if markerCount >= 2 { return true }
        if markerCount >= 1 && commas >= 3 { return true }
        // Mostly short comma-separated pieces and almost no sentences.
        if commas >= 5 && sentenceEnds <= 1 && words <= commas * 4 { return true }
        return false
    }

    /// The user clearly asks for a picture (kept for older callers).
    static func asksForPicture(_ text: String) -> Bool {
        PictureRequest.asks(text)
    }

    /// True when the text describes someone under 18: then no picture is made.
    static func mentionsMinor(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        let words = ["child", "children", "kid", "kids", "minor", "minors", "underage", "under-age", "under age",
                     "teen", "teens", "teenager", "teenage", "preteen", "pre-teen", "loli", "lolita", "shota",
                     "toddler", "infant", "schoolgirl", "schoolboy", "little girl", "little boy", "young girl",
                     "young boy", "middle school", "elementary school", "junior high", "high schooler",
                     "high school student", "aged down", "childlike", "child-like",
                     "طفل", "طفلة", "قاصر", "قاصرة"]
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

    /// Words that would change the character's fixed look (removed from the scene).
    static let lookWords: [String] = ["hair", "eyes", "eye color", "blonde", "blond", "brunette", "redhead",
                                      "ginger", "freckle", "face", "skin tone", "pale skin", "tan skin",
                                      "dark skin", "lips", "makeup", "bangs", "ponytail", "braid"]

    /// Removes the pieces of the scene that describe hair, eyes or face.
    static func sanitizeScene(_ scene: String) -> String {
        let pieces = scene.components(separatedBy: CharacterSet(charactersIn: ",.;"))
        let kept = pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { (piece: String) -> Bool in
                guard !piece.isEmpty else { return false }
                let p = piece.lowercased()
                return !lookWords.contains { p.contains($0) }
            }
        let joined = kept.joined(separator: ", ")
        return joined.isEmpty ? scene : joined
    }

    /// Final picture prompt: (APPEARANCE:1.2) first, then the scene, then quality words.
    static func finalPrompt(character c: ChatCharacter, scene: String, style: ChatPromptStyle) -> String {
        let appearance = c.appearance.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        let agePart = appearance.lowercased().contains("year") ? "" : "\(c.age)-year-old adult"
        let look = [agePart, appearance].filter { !$0.isEmpty }.joined(separator: ", ")
        let trigger = c.triggerWords.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanScene = sanitizeScene(scene)
        var parts: [String] = []
        if !look.isEmpty { parts.append("(\(look):1.2)") }
        if !trigger.isEmpty { parts.append(trigger) }
        parts.append(cleanScene)
        parts.append(style.qualityTags)
        return parts.joined(separator: ", ")
    }

    /// Words added to the negative prompt of chat pictures.
    static let safetyNegative: String = "child, teen, underage, minor, childlike"
}
