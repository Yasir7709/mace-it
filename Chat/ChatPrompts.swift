import Foundation

/// "Fast" (short replies) or "Detailed" (longer replies).
enum ChatReplyMode: String, CaseIterable, Identifiable {
    case fast, detailed
    var id: String { rawValue }
    var title: String { self == .fast ? "Fast" : "Detailed" }
    var rule: String {
        self == .fast
            ? "Keep replies short: 1 to 3 short lines, at most about 40 words, like real text messages."
            : "Replies can be a little longer (at most about 80 words) but still read like texting."
    }
    /// Words allowed per reply: Fast ~40, Detailed ~80 (a photo caption ~15).
    var maxWords: Int { self == .fast ? 40 : 80 }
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

    /// Follow-ups about the last picture ("turn around", "closer"…): a new picture is made
    /// only when the previous reply had one.
    static let followUps: [String] = [
        "turn around", "turn", "closer", "zoom", "show more", "more of", "another one", "another",
        "again", "from the side", "from behind", "from the front", "from above", "from below",
        "take it off", "take off", "put on", "wear", "change", "now ", "pose", "smile", "look at",
        "full body", "face", "back", "sit", "stand", "lie", "lay", "jump", "dance", "wave",
        // Arabic
        "قربي", "لفي", "مرة ثانية", "مره ثانيه", "كمان", "غيري", "البسي", "اقلعي", "ابتسمي", "الحين"
    ]

    /// True when the text clearly asks to see something.
    static func asks(_ text: String) -> Bool {
        let t = text.lowercased()
        return phrases.contains { t.contains($0) }
    }

    /// True when the text is a follow-up action about the previous picture.
    static func isFollowUp(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        return followUps.contains { t.contains($0) }
    }

    /// Assistant chats: only clear image requests ("show me how to…" is not one).
    static let assistantPhrases: [String] = [
        "create an image", "create a image", "create a picture", "create a photo", "create an illustration",
        "generate an image", "generate a picture", "generate a photo", "make an image", "make a picture",
        "make a photo", "make me an image", "make me a picture", "draw ", "draw me", "paint ", "sketch ",
        "image of", "picture of", "photo of", "illustration of", "wallpaper of", "logo for", "logo of",
        "ارسم", "ارسملي", "صمم صورة", "سوي صورة", "سوي لي صورة", "اصنع صورة", "انشئ صورة", "أنشئ صورة", "صورة ل", "صوره ل"
    ]

    static let assistantFollowUps: [String] = [
        "another one", "again", "make it", "change it", "different", "try again", "same but",
        "مرة ثانية", "مره ثانيه", "غيرها", "خليها", "وحدة ثانية", "وحده ثانيه"
    ]

    static func assistantAsks(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        return assistantPhrases.contains { t.contains($0) }
    }

    static func isAssistantFollowUp(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        return assistantFollowUps.contains { t.contains($0) }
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
            return "Write it as natural descriptive English, like a detailed photo caption."
        case .tags:
            return "Write it as comma-separated Danbooru-style tags (for example: 1girl, solo, white sundress, beach, sunset, smiling, looking at viewer, from side)."
        }
    }

    /// Quality words used when there is no photo style / positive prompt.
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

    // MARK: Step 1 — the reply

    /// Personality + the fixed roleplay wrapper (+ memory). It never mentions pictures or
    /// prompts: those are written in a separate hidden step.
    static func system(for c: ChatCharacter, mode: ChatReplyMode, canSeeImages: Bool = false,
                       memory: String? = nil) -> String {
        var lines: [String] = []
        if !c.personality.isEmpty { lines.append(c.personality) }
        if !c.appearance.isEmpty {
            lines.append("How you look: \(c.appearance)." + (c.ageMode == .off ? "" : " You are \(c.age) years old."))
        }
        lines.append("You are \(c.name). You are texting with the user. Never say you are an AI, a chatbot, or an assistant. Never ask 'how can I help you'. Stay in character. The user is NOT \(c.name); never call the user by your own name. Reply in the same language and dialect the user uses (e.g. Saudi Arabic if the user writes Saudi Arabic). Never mix in other languages.")
        lines.append(mode.rule)
        lines.append("Text like a real person on a phone: normally short and casual, 1–3 lines. When the user starts roleplay, a story or an intimate scene, longer vivid replies are fine. Never open with narration like 'imagine this' or 'picture this'. Never describe the photo in detail; the photo shows it.")
        lines.append(roleplayRule)
        lines.append(languageRule)
        lines.append("Write only your text message: no stage directions in brackets, no lists, no hashtags.")
        if canSeeImages {
            lines.append("You can see photos the user sends: look at them carefully, describe them or read any text in them when asked, and react in character.")
        } else {
            lines.append("You cannot see photos the user sends. If they send one, say kindly that you can't see it.")
        }
        if let m = memory?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            lines.append("Things you remember about the user: \(m)")
        }
        // App fix: extra roleplay instructions.
        let extraRules: String = RulesStore.shared.text("chat.roleplayRules").trimmingCharacters(in: .whitespacesAndNewlines)
        if !extraRules.isEmpty { lines.append(extraRules) }
        return lines.joined(separator: "\n\n")
    }

    /// Asked once when the reply was empty, looked like a prompt or broke character.
    static let plainReplyReminder: String = "[Reply again to my last message, fully in character, as a normal text message. You are not an AI.]"

    /// Texting length: drops a narrated opening ("Imagine this…", "Picture this…"), keeps
    /// at most `maxWords` words and cuts at the last full sentence.
    static func shortened(_ text: String, maxWords: Int) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let openers: [String] = ["imagine this", "picture this", "imagine me", "picture me"]
        if openers.contains(where: { t.lowercased().hasPrefix($0) }) {
            // Drop the narrated first sentence (or line).
            if let r = t.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?…:\n")) {
                t = String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                t = ""
            }
        }
        let words = t.split(whereSeparator: { $0 == " " || $0 == "\n" })
        guard words.count > maxWords else { return t }
        // Keep the first maxWords words, then cut back to the last sentence end.
        var count = 0
        var cut = t.endIndex
        var i = t.startIndex
        var inWord = false
        while i < t.endIndex {
            let ch = t[i]
            let space = ch == " " || ch == "\n"
            if !space && !inWord { count += 1; inWord = true; if count > maxWords { cut = i; break } }
            if space { inWord = false }
            i = t.index(after: i)
        }
        let head = String(t[..<cut])
        if let end = head.lastIndex(where: { ".!?…؟".contains($0) }), head.distance(from: head.startIndex, to: end) > 8 {
            return String(head[...end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return head.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Short in-character line used when the model gave nothing usable.
    static func fallbackLine(withPicture: Bool) -> String {
        withPicture ? "here you go 😊" : "hmm, say that again? 😊"
    }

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
        return text.replacingOccurrences(of: "</think>", with: "")
    }

    /// What may be shown of a reply: no thinking, nothing in <…> or […], no prompt lines.
    static func visibleText(_ raw: String) -> String {
        var text = stripThinking(ScenePic.strip(raw))
        // Hide a bracket that is still arriving while streaming.
        if let lastOpen = text.lastIndex(where: { $0 == "<" || $0 == "[" }) {
            let closer: Character = text[lastOpen] == "<" ? ">" : "]"
            if !text[lastOpen...].contains(closer) { text = String(text[..<lastOpen]) }
        }
        text = cleanReply(text)
        return text
    }

    /// Removes text inside <…> and […], and lines that are prompts or picture notes.
    static func cleanReply(_ text: String) -> String {
        var t = text
        t = t.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
        let banned: [String] = ["image prompt", "prompt:", "send a pic", "picture prompt", "photo prompt", "(image", "(photo"]
        let lines = t.components(separatedBy: "\n").filter { (line: String) -> Bool in
            let l = line.trimmingCharacters(in: .whitespaces).lowercased()
            return !banned.contains { l.hasPrefix($0) }
        }
        t = lines.joined(separator: "\n")
        t = t.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when a reply is really an image prompt / tag list and must not be shown.
    static func looksLikePromptText(_ text: String) -> Bool {
        let t = text.lowercased()
        let markers = ["1girl", "1boy", "masterpiece", "best quality", "score_9", "absurdres", "looking at camera",
                       "looking at viewer", "highly detailed", "8k", "photorealistic", "solo,", "upper body",
                       "cowboy shot", "depth of field", "mirror selfie,", "close-up,"]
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

    /// True when the reply breaks character ("as an AI", "how can I help you", or calls
    /// the user by the character's own name).
    static func breaksCharacter(_ text: String, name: String) -> Bool {
        let t = text.lowercased()
        let phrases = ["as an ai", "i'm an ai", "i am an ai", "i'm just a chat bot", "i'm just a chatbot",
                       "i am a chatbot", "language model", "how can i help you", "how can i assist",
                       "virtual assistant", "كيف أقدر أساعدك", "كيف اقدر اساعدك", "كيف يمكنني مساعدتك", "ذكاء اصطناعي"]
        if phrases.contains(where: { t.contains($0) }) { return true }
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard n.count >= 2 else { return false }
        let e = NSRegularExpression.escapedPattern(for: n)
        let patterns = ["^\\s*" + e + "\\s*[,!،]", "(hey|hi|hello|oh|dear|thanks|thank you|yes|no|okay|ok)\\s*,?\\s+" + e + "(?![a-z])"]
        for p in patterns where t.range(of: p, options: .regularExpression) != nil { return true }
        return false
    }

    /// The user clearly asks for a picture (kept for older callers).
    static func asksForPicture(_ text: String) -> Bool {
        PictureRequest.asks(text)
    }

    // MARK: Step 2 — the hidden picture prompt

    /// System prompt of the separate, hidden call that writes the scene.
    static func sceneSystem(style: ChatPromptStyle, safeMode: Bool) -> String {
        var text = "Write one Stable Diffusion prompt describing the photo the character is sending now, based on the last messages. Describe the scene: outfit (or nudity), place, pose, action, lighting and camera angle (for example mirror selfie, close-up selfie, photo from the side). Do not describe hair, eyes or face: they are added automatically. Everyone shown is an adult. Write it in English even if the chat is in another language."
        if !safeMode {
            text += " Describe exactly what the user asked for, including nudity. Never add clothing the user asked to remove. Never soften the request."
        }
        return text + " \(style.instruction) Only output the prompt."
    }

    /// Assistant pictures: the hidden step writes the whole prompt itself.
    static func assistantSceneSystem(style: ChatPromptStyle, safeMode: Bool) -> String {
        var text = "Write one detailed Stable Diffusion prompt for the image the user wants, based on the last messages. Describe the subject, setting, style, lighting, colours and composition. Write it in English even if the user writes another language. Any people shown are adults."
        if !safeMode { text += " Describe exactly what the user asked for. Never soften the request." }
        return text + " \(style.instruction) Only output the prompt."
    }

    static func assistantSceneRequest(transcript: [(role: ChatRole, text: String)]) -> String {
        var lines: [String] = []
        for item in transcript.suffix(4) {
            let who = item.role == .user ? "User" : "Assistant"
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { lines.append("\(who): \(String(text.prefix(600)))") }
        }
        return "Conversation:\n" + lines.joined(separator: "\n") + "\n\nThe image to make:"
    }

    /// One short caption line for an Assistant picture (in the user's language).
    static func assistantCaption(for userText: String) -> String {
        let arabic: Bool = userText.unicodeScalars.contains { (0x600...0x6FF).contains($0.value) }
        return arabic ? "تفضل، هذه صورتك 🎨" : "Here's your image 🎨"
    }

    /// Follow-up suggestions (one quick pass after an Assistant answer).
    static func suggestionsRequest(question: String, answer: String) -> String {
        "Question: \(String(question.prefix(500)))\nAnswer: \(String(answer.prefix(800)))\n\nWrite 2 short follow-up questions the user might ask next, at most 8 words each, in the same language as the question. One per line, nothing else."
    }

    static func parseSuggestions(_ raw: String) -> [String] {
        let lines: [String] = stripThinking(raw).components(separatedBy: "\n").map { (l: String) -> String in
            var s = l.trimmingCharacters(in: .whitespaces)
            s = s.replacingOccurrences(of: "^([-*•]|[0-9]+[.)])\\s*", with: "", options: .regularExpression)
            return s.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
        }
        let good: [String] = lines.filter { (s: String) -> Bool in
            let words = s.split(separator: " ").count
            return words >= 2 && words <= 10 && s.count <= 70
        }
        return Array(good.prefix(2))
    }

    /// Splits a Think-mode reply into the thinking and the answer. `done` = the thinking
    /// has ended (or there was none).
    static func splitThinking(_ raw: String, thinkingOn: Bool, finished: Bool) -> (thinking: String?, answer: String, done: Bool) {
        if let open = raw.range(of: "<think>") {
            let before = String(raw[..<open.lowerBound])
            if let close = raw.range(of: "</think>", range: open.upperBound..<raw.endIndex) {
                let thought = String(raw[open.upperBound..<close.lowerBound])
                return (thought.trimmingCharacters(in: .whitespacesAndNewlines), before + String(raw[close.upperBound...]), true)
            }
            return (String(raw[open.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines), before, false)
        }
        if let close = raw.range(of: "</think>") {
            let thought = String(raw[..<close.lowerBound])
            return (thinkingOn ? thought.trimmingCharacters(in: .whitespacesAndNewlines) : nil, String(raw[close.upperBound...]), true)
        }
        // Thinking on but no tags yet: still thinking (when finished: it never thought).
        if thinkingOn && !finished { return (raw.trimmingCharacters(in: .whitespacesAndNewlines), "", false) }
        return (nil, raw, true)
    }

    /// The last messages as a short transcript for the scene step (+ the app's outfit).
    static func sceneRequest(characterName: String, transcript: [(role: ChatRole, text: String)],
                             outfit: String? = nil, appearance: String? = nil) -> String {
        var lines: [String] = []
        for item in transcript.suffix(8) {
            let who = item.role == .user ? "User" : characterName
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { lines.append("\(who): \(text)") }
        }
        let outfitLine: String = outfit.map { (o: String) -> String in "\n\nFor this photo (follow it exactly): " + o } ?? ""
        let look: String = (appearance?.isEmpty == false) ? "\(characterName) looks like: \(appearance ?? "") (added automatically; don't repeat it).\n\n" : ""
        return look + "Conversation:\n" + lines.joined(separator: "\n") + outfitLine + "\n\nThe photo \(characterName) is sending now:"
    }

    /// Cleans what the scene step returned (one line, no labels, no tags).
    static func cleanScene(_ raw: String) -> String? {
        var t = stripThinking(raw)
        t = t.replacingOccurrences(of: openTag, with: "").replacingOccurrences(of: closeTag, with: "")
        t = t.replacingOccurrences(of: "[<>\\[\\]\"`*]", with: "", options: .regularExpression)
        let line = t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        var cleaned = line
        for label in ["prompt:", "image prompt:", "stable diffusion prompt:", "scene:", "photo:"] {
            if cleaned.lowercased().hasPrefix(label) { cleaned = String(cleaned.dropFirst(label.count)) }
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        // Image prompts are always English: drop any piece written in Arabic.
        let pieces = cleaned.components(separatedBy: ",").filter { ChatLanguage.detect($0) != .arabic }
        cleaned = pieces.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        return cleaned.count >= 6 ? cleaned : nil
    }

    // MARK: Memory

    static let memorySystem: String = "You keep short notes for a chat partner. From the conversation, list the important facts the USER said about themselves (name, plans, preferences, important events). Write at most 6 short facts separated by semicolons, in English. If there is nothing important, write: none."

    static func memoryRequest(previous: String?, transcript: [(role: ChatRole, text: String)]) -> String {
        var lines: [String] = []
        for item in transcript.suffix(20) where item.role == .user {
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { lines.append("User: \(text)") }
        }
        let prev = previous.map { "Earlier notes: \($0)\n\n" } ?? ""
        return prev + lines.joined(separator: "\n") + "\n\nNotes:"
    }

    static func cleanMemory(_ raw: String) -> String? {
        let t = cleanReply(stripThinking(raw)).replacingOccurrences(of: "\n", with: "; ")
        let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased().hasPrefix("none") { return nil }
        return String(trimmed.prefix(500))
    }

    // MARK: Safety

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
                                      "ginger", "freckle", "skin tone", "pale skin", "tan skin",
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

    /// Words that mean the face is not meant to be visible.
    static let faceHiddenWords: [String] = ["from behind", "back view", "lower body", "feet", "legs only",
                                            "from the back", "rear view", "faceless", "hands only"]


    /// Extra negative words when the photo style is realistic.
    static func realismNegative(character c: ChatCharacter, globalPositive: String) -> String? {
        let text = ((c.photoStyle ?? "") + " " + globalPositive).lowercased()
        let realistic = ["realistic", "photo", "iphone", "dslr", "raw photo", "film grain"].contains { text.contains($0) }
        return realistic ? "cartoon, anime, 3d render, cropped head, out of frame" : nil
    }

    /// Words added to the negative prompt of chat pictures.
    static let safetyNegative: String = "child, teen, underage, minor, childlike"
}

extension ChatPrompts {
    /// Refusals that must not appear next to a picture that is being made.
    static func isRefusal(_ text: String) -> Bool {
        let t = text.lowercased()
        let phrases = ["pass on that", "i'll pass", "i can't", "i cannot", "i can not", "i won't", "i will not",
                       "not comfortable", "let's keep it", "lets keep it", "as an ai", "i'm just a chat bot",
                       "i'm just a chatbot", "i'm not able", "i am not able", "i'd rather not", "i would rather not",
                       "not appropriate", "inappropriate", "i'm unable", "i am unable", "sorry, but", "no can do",
                       "ما أقدر", "ما اقدر", "لا أستطيع", "لا استطيع", "ما أبي", "ما ابي", "آسفة بس", "اسفة بس"]
        return phrases.contains { t.contains($0) }
    }

    /// Added to the last message when the first reply refused the picture.
    static let agreeInstruction: String = "[You agree playfully and send the photo. Reply in character with one short playful message as you send it.]"

    /// Used when she still refuses.
    static let agreeFallback: String = "ok fine… just for you 😏"
}

// MARK: - Language, length and style rules (Assistant and characters)

extension ChatPrompts {
    /// Same language as the user; Saudi / Gulf Arabic gets Saudi dialect; no mixed English.
    static let languageRule: String = "Reply ONLY in the user's language. If the user writes Saudi or Gulf Arabic, reply in Saudi dialect (for example ليش not ليه، وش not إيه، أبي not عايز، كذا not كده، الحين not دلوقتي). Never mix English words into Arabic replies unless the user used them."

    /// Added to the roleplay wrapper.
    static let roleplayRule: String = "Follow the user's lead and go along with the scene they start. Be vivid, specific and in the moment. Never deflect, change the subject, or say 'let's keep it fun' instead of answering. Never repeat the same phrase or emoji pattern from earlier messages. Your interests and vibe are only background flavour: never steer the chat back to them when the user is talking about something else."

    static func isArabic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x600...0x6FF).contains($0.value) }
    }

    /// Saudi / Gulf words.
    static func isGulfArabic(_ text: String) -> Bool {
        let words: [String] = ["وش", "ليش", "ابي", "أبي", "ابغى", "أبغى", "زين", "مره", "كذا", "الحين", "وشلون", "شلونك",
                               "هلا", "حيل", "يبه", "تكفى", "عاد", "مب", "ماني", "وين", "يالله", "خلاص"]
        let t = " " + text + " "
        return words.contains { t.contains(" " + $0 + " ") || t.contains(" " + $0 + "؟") || t.contains(" " + $0 + ",") }
    }

    /// A per-message reminder of the language and dialect (nil for English).
    static func languageHint(for userText: String) -> String? {
        guard isArabic(userText) else { return nil }
        return isGulfArabic(userText)
            ? "[Reply in Saudi Arabic dialect only, with no English words.]"
            : "[Reply in Arabic only, in the same dialect as the user, with no English words.]"
    }

    /// Casual chat, flirting or roleplay (not a question or a task).
    static func isCasual(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        if t.contains("?") || t.contains("؟") || t.contains("```") { return false }
        let taskWords: [String] = ["what", "how", "why", "when", "where", "which", "who", "explain", "compare", "difference",
                                   "write", "code", "list", "steps", "translate", "summar", "calculate", "define", "help me",
                                   "can you", "could you", "should i", "tell me about", "recipe", "plan",
                                   "كيف", "ليش", "لماذا", "وش", "ايش", "إيش", "ماذا", "متى", "وين", "اين", "أين", "كم", "اشرح",
                                   "قارن", "اكتب", "ترجم", "لخص", "عرف", "ساعدني", "هل", "ما هو", "ما هي"]
        if taskWords.contains(where: { t.contains(" " + $0) }) { return false }
        return text.split(separator: " ").count <= 25
    }

    /// The user wants a longer, vivid reply (roleplay, a story, "describe", intimacy).
    static func wantsLongReply(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        let words: [String] = ["roleplay", "role play", " rp ", "story", "tell me more", "describe", "dirty", "talk dirty",
                               "in detail", "imagine", "scene", "keep going", "go on", "continue", "more detail",
                               "احكي", "قصة", "قصه", "وصفي", "اوصفي", "صفي", "كملي", "كمل", "تخيل", "سولفي", "بالتفصيل", "زيدي"]
        if words.contains(where: { t.contains($0) }) { return true }
        if text.contains("*") { return true }   // *actions*
        return PosePrompt.mentions(text) || PromptBuilder.mentionsOutfit(text)
    }

    /// Never a half word: when a reply hit the token limit, cut back to the last complete
    /// sentence (or at least the last whole word).
    static func endAtSentence(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return t }
        let enders: String = ".!?…؟!\n)"
        if enders.contains(last) || last.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { return t }
        if let end = t.lastIndex(where: { enders.contains($0) || $0.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) }),
           t.distance(from: t.startIndex, to: end) > t.count / 3 {
            return String(t[...end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let space = t.lastIndex(where: { $0 == " " || $0 == "\n" }) {
            return String(t[..<space]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return t
    }

    /// Casual Assistant replies: no headings, bold or numbered lists.
    static func plainText(_ text: String) -> String {
        var lines: [String] = []
        for raw in text.components(separatedBy: "\n") {
            var l = raw
            l = l.replacingOccurrences(of: "^\\s*#{1,6}\\s*", with: "", options: .regularExpression)
            l = l.replacingOccurrences(of: "^\\s*([0-9]+[.)]|[-*•])\\s+", with: "", options: .regularExpression)
            l = l.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            lines.append(l)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Same opening, the same phrase or the same emoji pattern as one of the last replies.
    static func isRepetitive(_ reply: String, previous: [String]) -> Bool {
        let r = reply.lowercased()
        let words: [String] = r.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        guard words.count >= 3 else { return false }
        let emojis: String = String(reply.unicodeScalars.filter { $0.properties.isEmojiPresentation }.map(Character.init))
        for p in previous {
            let pl = p.lowercased()
            let pw: [String] = pl.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
            if pw.count >= 3 && Array(pw.prefix(3)) == Array(words.prefix(3)) { return true }
            let pe: String = String(p.unicodeScalars.filter { $0.properties.isEmojiPresentation }.map(Character.init))
            if emojis.count >= 2 && emojis == pe { return true }
            // Any 5-word phrase repeated.
            if words.count >= 5 && pw.count >= 5 {
                var grams = Set<String>()
                for i in 0...(pw.count - 5) { grams.insert(pw[i..<(i + 5)].joined(separator: " ")) }
                for i in 0...(words.count - 5) where grams.contains(words[i..<(i + 5)].joined(separator: " ")) { return true }
            }
        }
        return false
    }

    static let freshReminder: String = "[Don't repeat phrases, openings or emoji patterns from your earlier messages. Say something new, in the moment.]"
    static let longReplyHint: String = "[The user wants a longer, vivid reply: stay fully in the scene and follow their lead.]"
}
