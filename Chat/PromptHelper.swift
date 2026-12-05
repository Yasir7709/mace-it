import Foundation

/// How the Prompt helper should style the result.
enum HelperStyle: String {
    case auto, improve, realistic, anime
}

/// A finished prompt from the Prompt helper.
struct HelperResult: Equatable {
    var positive: String
    var negative: String
    /// SizeTable id ("2:3", "9:16 Fast"…).
    var sizeID: String
    var original: String
}

/// Prompt helper: turns any text (any language, a long description, a casual request, an
/// old tag prompt) or a photo into a clean English tag prompt for the selected image model.
/// The rules are built in (editable in Settings › Chat › Prompt helper instructions); the
/// app then cleans the answer itself (English only, no negations in the positive, weights
/// ≤ 1.4, tag limit, model-specific quality tags, standard negative list).
enum PromptHelper {
    static let defaultInstructions: String = """
    You turn the user's idea (any language, including Arabic and Saudi dialect) or the attached photo into a Stable Diffusion prompt.
    Rules:
    - Write ONLY in English. Translate the meaning; never output Arabic.
    - POSITIVE: comma-separated short tags, never sentences. Order: subject and count (1girl, solo / 1boy), age, body, ethnicity, face, hair, eyes, outfit with colours attached to each item (for example red and yellow bodysuit), pose and action, camera view and framing, place and background, lighting, style. At most 60 tags, most important first. Use weights only where they really matter, like (tag:1.2), never above 1.4. Character and costume names are fine as tags.
    - NEVER put negations in POSITIVE (no, not, without, avoid). Anything unwanted goes ONLY in NEGATIVE.
    - NEGATIVE: only the extra things the user does not want, as tags.
    - SIZE: one word: portrait, landscape, square, tall or wide (what fits the scene or photo).
    For a photo: describe the subject, body, face, hair, eyes, outfit with colours, pose, camera angle and framing, place, lighting and photo style.
    Answer in exactly this format and nothing else:
    POSITIVE: ...
    NEGATIVE: ...
    SIZE: ...
    """

    static let realisticNegative: String = "worst quality, bad quality, low quality, lowres, blurry, jpeg artifacts, bad anatomy, bad hands, extra fingers, missing fingers, fused fingers, deformed face, bad eyes, cartoon, anime, 3d render, drawing, watermark, signature, text"
    static let animeNegative: String = "worst quality, bad quality, low quality, lowres, bad anatomy, bad hands, extra fingers, missing fingers, blurry, jpeg artifacts, watermark, signature, text, realistic, photo"

    /// The user asked to turn a photo into a prompt ("write a prompt for this picture").
    static func asksForPrompt(_ text: String) -> Bool {
        let t = text.lowercased()
        let words: [String] = ["prompt", "برومبت", "بروبمت", "برمبت", "بروومبت", "turn this into", "tags for this", "describe this for"]
        return words.contains { t.contains($0) }
    }

    // MARK: Model style

    struct Style {
        var realistic: Bool
        var prefix: [String]
        var suffix: [String]
        var maxTags: Int
        var negative: String
        var note: String
    }

    static func style(model: ImportedModel?, choice: HelperStyle, text: String) -> Style {
        let t = text.lowercased()
        let name = (model?.displayName ?? "").lowercased()
        let xl = model?.isSDXL == true
        let kind = model?.sdxlStyle ?? .standard
        let coreML = model?.engine == .coreML
        var realistic: Bool
        switch choice {
        case .realistic: realistic = true
        case .anime: realistic = false
        case .auto, .improve:
            if t.contains("anime") || t.contains("انمي") || t.contains("أنمي") { realistic = false }
            else if t.contains("realistic") || t.contains("photo") || t.contains("واقعي") { realistic = true }
            else if name.contains("real") || name.contains("photo") { realistic = true }
            else if xl && kind != .standard { realistic = false }
            else { realistic = !(model?.looksAnime ?? false) }
        }
        var s = Style(realistic: realistic, prefix: [], suffix: [], maxTags: 60,
                      negative: realistic ? realisticNegative : animeNegative, note: "")
        if xl && kind == .pony {
            s.prefix = ["score_9", "score_8_up", "score_7_up"] + (realistic ? ["realistic", "photorealistic"] : ["source_anime"])
            s.note = "The image model is Pony: start with score_9, score_8_up, score_7_up."
        } else if xl && (kind == .illustrious || kind == .noobai) {
            s.suffix = realistic
                ? ["photorealistic", "realistic", "raw photo", "natural skin texture", "detailed face", "sharp focus",
                   "masterpiece", "best quality", "amazing quality", "very aesthetic", "absurdres"]
                : ["anime", "masterpiece", "best quality", "amazing quality", "very aesthetic", "absurdres", "newest"]
            s.note = "The image model is Illustrious / NoobAI (\(realistic ? "realistic" : "anime"))."
        } else if xl {
            s.suffix = realistic ? ["photorealistic", "raw photo", "natural skin texture", "sharp focus", "highly detailed"]
                                 : ["anime", "masterpiece", "best quality", "highly detailed"]
            s.note = "The image model is SDXL (\(realistic ? "realistic" : "anime"))."
        } else {
            s.suffix = ["masterpiece", "best quality", "highly detailed"] + (realistic ? ["photorealistic"] : ["anime"])
            s.maxTags = 40
            s.note = "The image model is SD 1.5: keep it short (at most 40 tags)."
        }
        if coreML {
            s.maxTags = 28
            s.suffix = Array(s.suffix.prefix(3))
            s.note = "The image model only reads ~70 tokens: keep it very short."
        }
        return s
    }

    /// The system prompt: the (editable) instructions + the model's style.
    static func systemPrompt(instructions: String, style: Style) -> String {
        var text = instructions
        if !style.note.isEmpty { text += "\n\n" + style.note }
        text += "\n\nStyle: \(style.realistic ? "realistic photo" : "anime / illustration")."
        return text
    }

    // MARK: Cleaning the answer

    static func parse(_ raw: String, original: String, style: Style, sdxl: Bool) -> HelperResult {
        let text = ChatPrompts.stripThinking(raw)
        var positive = "", negative = "", size = ""
        for line in text.components(separatedBy: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            let lower = l.lowercased()
            if lower.hasPrefix("positive:") { positive = String(l.dropFirst("positive:".count)) }
            else if lower.hasPrefix("negative:") { negative = String(l.dropFirst("negative:".count)) }
            else if lower.hasPrefix("size:") { size = String(l.dropFirst("size:".count)) }
            else if positive.isEmpty && negative.isEmpty && !l.isEmpty && !lower.hasPrefix("```") { positive += l + ", " }
        }
        let cleaned = cleanPositive(positive, style: style)
        var extraNegatives: [String] = cleaned.moved
        extraNegatives.append(contentsOf: tags(negative).filter { !hasArabic($0) })
        let negativeList = mergeTags(style.negative, extra: extraNegatives)
        return HelperResult(positive: cleaned.text, negative: negativeList,
                            sizeID: sizeID(size.lowercased() + " " + original.lowercased(), sdxl: sdxl), original: original)
    }

    static func tags(_ text: String) -> [String] {
        text.components(separatedBy: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .;\"'`")) }
            .filter { !$0.isEmpty }
    }

    static func hasArabic(_ s: String) -> Bool { ChatLanguage.detect(s) == .arabic }

    /// Positive tags: English only, no negations (they move to the negative), weights ≤ 1.4,
    /// no duplicates, the model's prefix / quality tags, at most `maxTags`.
    static func cleanPositive(_ text: String, style: Style) -> (text: String, moved: [String]) {
        var out: [String] = []
        var moved: [String] = []
        var seen = Set<String>()
        let negation = "(?i)^(no|not|without|avoid|avoiding|never|don't|dont|strictly avoiding)\\b\\s*"
        for raw in tags(text) {
            var tag = raw
            if tag.range(of: negation, options: .regularExpression) != nil {
                let rest = tag.replacingOccurrences(of: negation, with: "", options: .regularExpression)
                if !rest.isEmpty { moved.append(rest) }
                continue
            }
            if hasArabic(tag) { continue }
            // Sentences become short tags (first 6 words).
            let words = tag.split(separator: " ")
            if words.count > 6 { tag = words.prefix(6).joined(separator: " ") }
            tag = clampWeight(tag)
            let key = tag.lowercased()
            if seen.contains(key) { continue }
            seen.insert(key)
            out.append(tag)
        }
        var final: [String] = []
        for p in style.prefix where !seen.contains(p.lowercased()) { final.append(p) }
        let room = max(10, style.maxTags - final.count - style.suffix.count)
        final.append(contentsOf: out.prefix(room))
        let have = Set(final.map { $0.lowercased() })
        for s in style.suffix where !have.contains(s.lowercased()) { final.append(s) }
        return (final.joined(separator: ", "), moved)
    }

    /// "(tag:1.8)" → "(tag:1.4)".
    static func clampWeight(_ tag: String) -> String {
        guard let r = tag.range(of: ":([0-9]+(\\.[0-9]+)?)\\)", options: .regularExpression) else { return tag }
        let number = tag[r].dropFirst().dropLast()
        guard let v = Double(number), v > 1.4 else { return tag }
        return tag.replacingCharacters(in: r, with: ":1.4)")
    }

    static func mergeTags(_ base: String, extra: [String]) -> String {
        var list = tags(base)
        var seen = Set(list.map { $0.lowercased() })
        for e in extra where !seen.contains(e.lowercased()) {
            seen.insert(e.lowercased())
            list.append(e)
        }
        return list.joined(separator: ", ")
    }

    /// portrait → 2:3, tall → 9:16, landscape → 3:2, wide → 16:9, square → 1:1 (THE size table).
    static func sizeID(_ text: String, sdxl: Bool) -> String {
        let ratio: AspectRatio
        if text.contains("tall") || text.contains("9:16") || text.contains("phone") { ratio = .tall9x16 }
        else if text.contains("wide") || text.contains("16:9") || text.contains("panorama") { ratio = .wide16x9 }
        else if text.contains("landscape") || text.contains("3:2") || text.contains("horizontal") { ratio = .landscape3x2 }
        else if text.contains("square") || text.contains("1:1") { ratio = .square }
        else { ratio = .portrait2x3 }
        return SizeTable.choice(id: ratio.rawValue, sdxl: sdxl).id
    }

    /// The Assistant's photo → prompt reply: two code blocks and the size.
    static func chatReply(_ r: HelperResult, sdxl: Bool) -> String {
        let size = SizeTable.choice(id: r.sizeID, sdxl: sdxl)
        return "**Positive**\n```\n\(r.positive)\n```\n**Negative**\n```\n\(r.negative)\n```\nSize: \(size.detail)"
    }
}
