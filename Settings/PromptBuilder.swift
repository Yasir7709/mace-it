import Foundation

// THE one place that builds the final positive and negative prompt for every picture
// (Imagine, Remix, Edit, Extend, chat pictures, regenerate, avatars). It never depends on
// which chat model or image model is selected: SD 1.5, SDXL, Core ML, MLX, Pony /
// Illustrious / NoobAI, any LoRA and any chat model all get the same handling.
//
// Clothing and nudity are decided by the app from what the person wrote (English and
// Arabic), never by the chat model. Characters are always adults (18+); the anti-minor
// checks and negative words elsewhere are never removed.

/// The body areas clothing covers.
enum BodyArea: String, Codable, Hashable {
    case top, bottom
}

/// One kind of clothing (all its words share a group, e.g. "bra", "bralette", "sports bra").
struct ClothingKind {
    let group: String
    let words: [String]
    let covers: Set<BodyArea>
    let underwear: Bool
}

/// What she is wearing right now in one chat. Worked out again from the chat's messages
/// every time (so edits, deletes and regenerates always stay right).
struct OutfitState: Codable, Hashable {
    /// Outfit phrases, e.g. "black lace bra", "denim shorts".
    var pieces: [String] = []
    var topless: Bool = false
    var bottomless: Bool = false
    /// Clothing groups the person asked to remove (never added back by the chat model).
    var removed: [String] = []

    var nude: Bool { topless && bottomless }
    var isEmpty: Bool { pieces.isEmpty && !topless && !bottomless && removed.isEmpty }

    /// Short description, e.g. "completely nude" or "topless, wearing denim shorts".
    var summary: String {
        var parts: [String] = []
        if nude { parts.append("completely nude") }
        else if topless { parts.append("topless") }
        else if bottomless { parts.append("bottomless") }
        if !pieces.isEmpty { parts.append("wearing " + pieces.joined(separator: ", ")) }
        return parts.isEmpty ? "not set yet (taken from the first picture)" : parts.joined(separator: ", ")
    }
}

/// How much nudity a picture asks for.
enum NudityLevel: Int, Comparable {
    case none = 0, topless, bottomless, nude

    static func < (a: NudityLevel, b: NudityLevel) -> Bool { a.rawValue < b.rawValue }

    static func from(_ o: OutfitState) -> NudityLevel {
        if o.nude { return .nude }
        if o.topless { return .topless }
        if o.bottomless { return .bottomless }
        return .none
    }
}

/// Positive + negative prompt (what the image model really gets).
struct BuiltPrompt: Hashable {
    var positive: String
    var negative: String
    /// The outfit used (chat pictures).
    var outfit: OutfitState? = nil
    /// The pose / camera used (chat pictures).
    var pose: PoseState? = nil

    /// "Outfit: … · Pose: … · View: …" for the Info sheet.
    var notes: String? {
        var parts: [String] = []
        if let o = outfit { parts.append("Outfit: " + o.summary) }
        if let p = pose { parts.append(p.summary) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

enum PromptBuilder {

    // MARK: Clothing words

    static let kinds: [ClothingKind] = [
        ClothingKind(group: "bra", words: ["sports bra", "bikini top", "bralette", "bra"], covers: [.top], underwear: true),
        ClothingKind(group: "panties", words: ["boxer briefs", "boxers", "bikini bottoms", "bikini bottom", "g-string", "panties", "panty",
                                               "thong", "knickers", "briefs"], covers: [.bottom], underwear: true),
        ClothingKind(group: "underwear", words: ["underwear", "undies"], covers: [.top, .bottom], underwear: true),
        ClothingKind(group: "lingerie", words: ["lingerie", "bodysuit", "babydoll", "teddy"], covers: [.top, .bottom], underwear: true),
        ClothingKind(group: "top", words: ["crop top", "tank top", "tube top", "t-shirt", "tshirt", "shirt", "blouse",
                                           "sweater", "hoodie", "cardigan", "camisole", "corset", "jersey", "top"],
                     covers: [.top], underwear: false),
        ClothingKind(group: "jacket", words: ["jacket", "coat", "blazer", "vest"], covers: [.top], underwear: false),
        ClothingKind(group: "shorts", words: ["swim trunks", "board shorts", "trunks", "shorts"], covers: [.bottom], underwear: false),
        ClothingKind(group: "pants", words: ["sweatpants", "yoga pants", "leggings", "trousers", "joggers", "jeans", "pants"],
                     covers: [.bottom], underwear: false),
        ClothingKind(group: "skirt", words: ["miniskirt", "skirt"], covers: [.bottom], underwear: false),
        ClothingKind(group: "dress", words: ["sundress", "nightgown", "nightie", "gown", "dress"], covers: [.top, .bottom], underwear: false),
        ClothingKind(group: "swimsuit", words: ["swimsuit", "one-piece", "bikini"], covers: [.top, .bottom], underwear: false),
        ClothingKind(group: "robe", words: ["bathrobe", "kimono", "robe", "towel"], covers: [.top, .bottom], underwear: false),
        ClothingKind(group: "pajamas", words: ["pajamas", "pyjamas", "onesie", "jumpsuit", "romper", "uniform"],
                     covers: [.top, .bottom], underwear: false),
        ClothingKind(group: "clothes", words: ["clothes", "clothing", "outfit", "tuxedo", "suit"], covers: [.top, .bottom], underwear: false),
        ClothingKind(group: "legwear", words: ["stockings", "tights", "pantyhose", "socks"], covers: [], underwear: false),
        ClothingKind(group: "shoes", words: ["high heels", "heels", "shoes", "boots", "sneakers"], covers: [], underwear: false)
    ]

    /// Arabic clothing words → group (matched inside words, so "شورتك" works).
    static let arabicKinds: [(word: String, group: String)] = [
        ("ملابس داخلية", "underwear"), ("ملابسك الداخلية", "underwear"), ("الداخلية", "underwear"),
        ("ستيان", "bra"), ("سوتيان", "bra"), ("صدرية", "bra"), ("حمالة", "bra"),
        ("كلوت", "panties"), ("سروال", "panties"), ("لباسك", "panties"),
        ("شورت", "shorts"), ("بنطلون", "pants"), ("بنطال", "pants"), ("جينز", "pants"),
        ("تنورة", "skirt"), ("تنوره", "skirt"), ("فستان", "dress"),
        ("تيشيرت", "top"), ("تيشرت", "top"), ("قميص", "top"), ("بلوزة", "top"), ("بلوزه", "top"),
        ("مايوه", "swimsuit"), ("بكيني", "swimsuit"), ("روب", "robe"), ("منشفة", "robe"), ("فوطة", "robe"),
        ("ملابس", "clothes"), ("هدوم", "clothes"), ("ثياب", "clothes")
    ]

    static func kind(_ group: String) -> ClothingKind? { kinds.first { $0.group == group } }

    // MARK: Phrases the person writes

    static let nudePhrasesBuiltIn: [String] = [
        "nude", "nudes", "naked", "nothing on", "no clothes", "without clothes", "without any clothes",
        "without clothing", "no clothing", "undress", "undressed", "strip", "stripping", "birthday suit",
        "take everything off", "take it all off", "take off everything", "take off all your clothes",
        "remove everything", "remove all your clothes", "take off your clothes", "remove your clothes",
        "everything off", "all off", "show me everything", "show me your body", "show me your whole body",
        "show me your naked body", "show me all of you", "fully exposed",
        "عارية", "عاريه", "عريانة", "عريانه", "عاري", "بدون ملابس", "بدون هدوم", "بلا ملابس", "بلا هدوم",
        "من غير ملابس", "من غير هدوم", "شيلي ملابسك", "شيلي هدومك", "شيلي كل", "اخلعي ملابسك", "اخلعي كل",
        "فصخي", "فسخي", "جسمك كله", "تعري"
    ]

    static let toplessPhrasesBuiltIn: [String] = [
        "topless", "braless", "shirtless", "no shirt", "bare chested", "bare breasts", "bare chest", "bare boobs", "bare tits", "tits out", "boobs out",
        "flash me", "flash your", "exposed breasts"
    ]

    static let bottomlessPhrasesBuiltIn: [String] = ["bottomless", "pantiless"]

    /// Body words that mean topless / bottomless only when the person asks to see them
    /// ("show me your tits"), so "you have nice boobs" doesn't change the outfit.
    static let toplessBodyWords: [String] = [
        "tits", "titties", "boobs", "boobies", "breasts", "breast", "nipples", "nipple", "nips",
        "صدرك", "بزازك", "بزازج", "بزاز", "نهودك", "نهود", "ثديك", "حلماتك"
    ]
    static let bottomlessBodyWords: [String] = ["pussy", "vagina", "dick", "cock", "penis", "كسك", "زبك"]
    static let seeWords: [String] = [
        "show", "see", "flash", "out", "bare", "look at", "pic", "photo", "picture", "selfie", "send", "naked",
        "exposed", "let me", "وريني", "ورني", "اشوف", "شوف", "طلعي", "صور", "ارسلي", "أرسلي", "سيلفي"
    ]

    /// Words in a finished prompt that clearly ask for nudity (Imagine prompts).
    static let promptToplessWords: [String] = ["nipples", "nipple", "areola", "areolae", "bare breasts", "exposed breasts"]
    static let promptBottomlessWords: [String] = ["pussy", "vagina", "pubic hair"]

    /// Words before or after a clothing word that mean "take it off".
    static let removeWords: Set<String> = [
        "remove", "removes", "removing", "removed", "lose", "ditch", "drop", "without", "no", "unhook", "unclip",
        "unbutton", "unzip", "strip", "undo", "rid", "off", "minus", "sans"
    ]

    /// Words before a clothing word that mean "wear it".
    static let wearWords: Set<String> = [
        "put", "wear", "wearing", "wears", "dressed", "change", "changed", "into", "try", "keep", "in", "with", "on"
    ]

    static let arabicRemoveBuiltIn: [String] = ["شيلي", "شيل", "اخلعي", "إخلعي", "اخلع", "اقلعي", "انزعي", "نزلي", "فصخي", "فسخي",
                                          "بدون", "بلا", "من غير", "طلعي"]
    static let arabicWearBuiltIn: [String] = ["البسي", "إلبسي", "لبسي", "لابسة", "لابسه"]

    /// Words in a scene that hide or soften nudity (removed when nudity was asked for).
    static let coverWordsBuiltIn: [String] = [
        "covered", "covering", "covers", "censored", "censor", "modest", "clothed", "fully dressed", "dressed",
        "hands over", "arm over", "arms over", "hiding her", "implied nudity", "tasteful", "strategically", "sfw",
        "safe for work", "wrapped in"
    ]

    /// Negative words that block nudity (removed when nudity is asked for and Safe mode is off).
    static let nudityBlockers: Set<String> = [
        "nsfw", "nude", "nudes", "naked", "nudity", "nipples", "nipple", "areola", "areolae", "breasts", "breast",
        "topless", "bottomless", "explicit", "nude body", "exposed"
    ]

    // MARK: Reading what the person wrote

    /// Lower-cased words (hyphens and apostrophes kept).
    static func tokens(_ text: String) -> [String] {
        let lowered = text.lowercased()
        var out: [String] = []
        var current = ""
        for ch in lowered {
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "'" || ch == "’" {
                current.append(ch == "’" ? "'" : ch)
            } else if !current.isEmpty {
                out.append(current)
                current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// True when a phrase appears as whole words (English) or anywhere (Arabic).
    static func containsPhrase(_ text: String, _ phrase: String) -> Bool {
        let isLatin: Bool = phrase.unicodeScalars.allSatisfy { $0.isASCII }
        if !isLatin { return text.contains(phrase) }
        let pattern = "(?<![a-z])" + NSRegularExpression.escapedPattern(for: phrase) + "(?![a-z])"
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// One clothing word found in a list of words: where it is and which group.
    struct ClothingHit {
        let start: Int
        let end: Int
        let group: String
    }

    /// Finds clothing words (longest first: "sports bra" before "bra"; "top of" is not clothing).
    static func clothingHits(_ words: [String]) -> [ClothingHit] {
        var hits: [ClothingHit] = []
        var used = [Bool](repeating: false, count: words.count)
        var candidates: [(words: [String], group: String)] = []
        for k in kinds { for w in k.words { candidates.append((words: w.split(separator: " ").map(String.init), group: k.group)) } }
        candidates.sort { $0.words.count > $1.words.count }
        for c in candidates {
            let n = c.words.count
            guard n > 0, words.count >= n else { continue }
            for i in 0...(words.count - n) where !used[i] {
                var match = true
                for j in 0..<n {
                    let w = words[i + j]
                    let target = c.words[j]
                    let last = j == n - 1
                    let ok = w == target || (last && (w == target + "s" || w == target + "es"))
                    if !ok || used[i + j] { match = false; break }
                }
                guard match else { continue }
                // "on top of the bed" is a place, not clothing.
                if c.group == "top" && c.words == ["top"] {
                    let next = i + 1 < words.count ? words[i + 1] : ""
                    let prev = i > 0 ? words[i - 1] : ""
                    if next == "of" || prev == "on" || prev == "rooftop" { continue }
                }
                for j in 0..<n { used[i + j] = true }
                hits.append(ClothingHit(start: i, end: i + n - 1, group: c.group))
            }
        }
        return hits.sorted { $0.start < $1.start }
    }

    /// Changes the outfit from one message the person wrote.
    static func apply(message: String, to state: OutfitState) -> OutfitState {
        var o = state
        let lowered = message.lowercased()
        // Sentences (and "but …" parts) are read in order.
        let sentences: [String] = lowered
            .replacingOccurrences(of: " but ", with: ". ")
            .replacingOccurrences(of: " لكن ", with: ". ")
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n؟"))
        for sentence in sentences {
            let s = " " + sentence.trimmingCharacters(in: .whitespaces) + " "
            guard s.trimmingCharacters(in: .whitespaces).isEmpty == false else { continue }
            if nudePhrases.contains(where: { containsPhrase(s, $0) }) {
                o = makeNude(o)
            } else {
                let wantsToSee: Bool = seeWords.contains { containsPhrase(s, $0) }
                if toplessPhrases.contains(where: { containsPhrase(s, $0) })
                    || (wantsToSee && toplessBodyWords.contains(where: { containsPhrase(s, $0) })) {
                    o = uncover(.top, in: o)
                }
                if bottomlessPhrases.contains(where: { containsPhrase(s, $0) })
                    || (wantsToSee && bottomlessBodyWords.contains(where: { containsPhrase(s, $0) })) {
                    o = uncover(.bottom, in: o)
                }
            }
            o = applyClothing(sentence: s, to: o)
            o = applyArabicClothing(sentence: s, to: o)
        }
        return o
    }

    static func makeNude(_ state: OutfitState) -> OutfitState {
        var o = state
        o.pieces = o.pieces.filter { (p: String) -> Bool in
            guard let g = groupOf(phrase: p), let k = kind(g) else { return RulesStore.shared.double("outfit.rules") < 0.5 }
            return k.covers.isEmpty && RulesStore.shared.double("outfit.rules") < 0.5
        }
        o.topless = true
        o.bottomless = true
        return o
    }

    static func uncover(_ area: BodyArea, in state: OutfitState) -> OutfitState {
        var o = state
        o.pieces = o.pieces.filter { (p: String) -> Bool in
            guard let g = groupOf(phrase: p), let k = kind(g) else { return true }
            return !k.covers.contains(area)
        }
        if area == .top { o.topless = true } else { o.bottomless = true }
        return o
    }

    /// The clothing group of an outfit phrase ("black lace bra" → "bra").
    static func groupOf(phrase: String) -> String? {
        clothingHits(tokens(phrase)).last?.group
    }

    private static func applyClothing(sentence: String, to state: OutfitState) -> OutfitState {
        var o = state
        let words = tokens(sentence)
        let hits = clothingHits(words)
        for hit in hits {
            // "bra off", "take your bra off" → off right after the word.
            let after = words[(hit.end + 1)..<min(words.count, hit.end + 4)]
            var remove = after.contains("off")
            var wear = false
            var only = false
            if !remove {
                var i = hit.start - 1
                while i >= 0 {
                    let w = words[i]
                    if w == "only" || w == "just" { only = true }
                    // "strip down to your panties": she keeps only those.
                    if w == "to" && i > 0 && words[i - 1] == "down" { wear = true; only = true; break }
                    if removeWords.contains(w) { remove = true; break }
                    if wearWords.contains(w) {
                        // "not wearing", "don't wear" mean remove.
                        let before = i > 0 ? words[i - 1] : ""
                        if ["not", "don't", "dont", "never", "no"].contains(before) { remove = true } else { wear = true }
                        break
                    }
                    if w == "out" && i + 1 < words.count && words[i + 1] == "of" { remove = true; break }
                    i -= 1
                }
            }
            if remove {
                o = removeGroup(hit.group, from: o)
            } else if wear {
                let phrase = phraseText(words: words, hit: hit)
                o = wearGroup(hit.group, phrase: phrase, only: only, in: o)
            }
        }
        return o
    }

    private static func applyArabicClothing(sentence: String, to state: OutfitState) -> OutfitState {
        var o = state
        var text = sentence
        for item in arabicKinds where text.contains(item.word) {
            guard let range = text.range(of: item.word) else { continue }
            let before = String(text[..<range.lowerBound])
            let removeAt: Int = arabicRemove.compactMap { (w: String) -> Int? in
                guard let r = before.range(of: w, options: .backwards) else { return nil }
                return before.distance(from: before.startIndex, to: r.lowerBound)
            }.max() ?? -1
            let wearAt: Int = arabicWear.compactMap { (w: String) -> Int? in
                guard let r = before.range(of: w, options: .backwards) else { return nil }
                return before.distance(from: before.startIndex, to: r.lowerBound)
            }.max() ?? -1
            if removeAt > wearAt {
                o = item.group == "clothes" ? makeNude(o) : removeGroup(item.group, from: o)
            } else if wearAt >= 0 {
                o = wearGroup(item.group, phrase: item.group, only: false, in: o)
            }
            // Longer words were checked first; blank this one so "ملابس" isn't read twice.
            text.replaceSubrange(range, with: String(repeating: " ", count: item.word.count))
        }
        return o
    }

    /// "take off your shorts": removes that clothing and remembers it was removed.
    static func removeGroup(_ group: String, from state: OutfitState) -> OutfitState {
        if group == "clothes" { return makeNude(state) }
        var o = state
        let hadPieces = !o.pieces.isEmpty
        guard let k = kind(group) else { return o }
        o.pieces = o.pieces.filter { (p: String) -> Bool in
            guard let g = groupOf(phrase: p), let pk = kind(g) else { return true }
            if group == "underwear" { return !pk.underwear }
            return g != group
        }
        let groups: [String] = group == "underwear" ? ["bra", "panties", "underwear", "lingerie"] : [group]
        for g in groups where !o.removed.contains(g) { o.removed.append(g) }
        // The area shows when nothing else covers it (underwear always counts).
        for area in k.covers {
            let covered = o.pieces.contains { (p: String) -> Bool in
                guard let g = groupOf(phrase: p), let pk = kind(g) else { return false }
                return pk.covers.contains(area)
            }
            if !covered && (hadPieces || k.underwear) {
                if area == .top { o.topless = true } else { o.bottomless = true }
            }
        }
        return o
    }

    /// "put on a red dress": that clothing is worn again (and the area is covered).
    static func wearGroup(_ group: String, phrase: String, only: Bool, in state: OutfitState) -> OutfitState {
        var o = state
        guard let k = kind(group) else { return o }
        if group == "clothes" {
            o.topless = false
            o.bottomless = false
            o.removed.removeAll()
            return o
        }
        o.removed.removeAll { $0 == group || (k.underwear && $0 == "underwear") }
        if only {
            o.pieces = []
            o.topless = !k.covers.contains(.top)
            o.bottomless = !k.covers.contains(.bottom)
        } else {
            // A new piece replaces what covered the same area.
            o.pieces = o.pieces.filter { (p: String) -> Bool in
                guard let g = groupOf(phrase: p), let pk = kind(g) else { return true }
                if pk.covers.isEmpty || k.covers.isEmpty { return g != group }
                return pk.covers.isDisjoint(with: k.covers) || pk.underwear != k.underwear
            }
            if k.covers.contains(.top) { o.topless = false }
            if k.covers.contains(.bottom) { o.bottomless = false }
        }
        if !o.pieces.contains(phrase) { o.pieces.append(phrase) }
        return o
    }

    /// A clothing word with up to two describing words before it ("black lace bra").
    static func phraseText(words: [String], hit: ClothingHit) -> String {
        var start = hit.start
        var count = 0
        while start - 1 >= 0 && count < 2 && !phraseStops.contains(words[start - 1]) {
            start -= 1
            count += 1
        }
        return words[start...hit.end].joined(separator: " ")
    }

    static let phraseStops: Set<String> = [
        "a", "an", "the", "her", "his", "my", "your", "their", "some", "in", "on", "at", "with", "wearing", "wears",
        "wear", "and", "or", "is", "she", "she's", "of", "only", "just", "no", "without", "while", "dressed", "into",
        "to", "from", "for", "by", "put", "take", "off", "remove", "keep", "also", "plus", "but", "then", "now",
        "me", "you", "show", "send", "pic", "photo", "picture", "selfie", "lose", "drop", "change"
    ]

    // MARK: Scenes the chat model writes

    /// Splits a scene into its clothing phrases and the rest (place, pose, light…).
    static func splitScene(_ scene: String) -> (clothing: [String], rest: [String]) {
        var clothing: [String] = []
        var rest: [String] = []
        let pieces = scene.components(separatedBy: CharacterSet(charactersIn: ",;."))
        for raw in pieces {
            let piece = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            let words = tokens(piece)
            let hits = clothingHits(words)
            if hits.isEmpty { rest.append(piece); continue }
            var drop = [Bool](repeating: false, count: words.count)
            for hit in hits {
                let phrase = phraseText(words: words, hit: hit)
                clothing.append(phrase)
                let phraseStart = hit.end - (phrase.split(separator: " ").count - 1)
                var s = phraseStart
                // Also drop "wearing a", "in her", "with", "and" just before it, and "on" after it.
                while s - 1 >= 0 && connectorWords.contains(words[s - 1]) { s -= 1 }
                for i in s...hit.end { drop[i] = true }
                if hit.end + 1 < words.count && ["on", "only"].contains(words[hit.end + 1]) { drop[hit.end + 1] = true }
            }
            var leftover: [String] = []
            for (i, w) in words.enumerated() where !drop[i] { leftover.append(w) }
            while let last = leftover.last, connectorWords.contains(last) || last == "and" { leftover.removeLast() }
            let meaningful = leftover.filter { !phraseStops.contains($0) && !connectorWords.contains($0) }
            if !meaningful.isEmpty { rest.append(leftover.joined(separator: " ")) }
        }
        return (clothing, rest)
    }

    static let connectorWords: Set<String> = [
        "wearing", "wears", "wear", "in", "with", "and", "a", "an", "her", "the", "some", "dressed", "just", "only",
        "she", "is", "she's", "has", "on", "black-and-white", "plus"
    ]

    /// The outfit after a picture's scene: the scene's clothes are used only while the
    /// app doesn't know the outfit yet, and never clothes the person removed.
    static func adopt(scene: String, into state: OutfitState) -> OutfitState {
        var o = state
        guard o.pieces.isEmpty, !o.nude else { return o }
        for phrase in splitScene(scene).clothing {
            guard let g = groupOf(phrase: phrase), let k = kind(g) else { continue }
            if o.removed.contains(g) || (k.underwear && o.removed.contains("underwear")) { continue }
            if o.topless && k.covers.contains(.top) { continue }
            if o.bottomless && k.covers.contains(.bottom) { continue }
            if !o.pieces.contains(phrase) { o.pieces.append(phrase) }
        }
        return o
    }

    /// Replays a whole chat: every message the person wrote and every picture's scene.
    static func outfit(replaying entries: [ChatEntry], start: OutfitState = OutfitState()) -> OutfitState {
        var o = start
        for e in entries {
            switch e.role {
            case .user:
                o = apply(message: e.text, to: o)
            case .assistant:
                if let scene = e.scenePrompt { o = adopt(scene: scene, into: o) }
            }
        }
        // Nothing about clothes in the person's last 3 messages (e.g. "tits", "let me see"):
        // her last reply fills in ("still in my bra"). Their words always win.
        let recent: [ChatEntry] = Array(entries.filter { $0.role == .user }.suffix(3))
        let userSaidClothes: Bool = recent.contains { (e: ChatEntry) -> Bool in mentionsOutfit(e.text) }
        if !userSaidClothes, let her = PosePrompt.herLastReply(entries) {
            o = apply(message: her, to: o)
        }
        return o
    }

    /// True when the text says anything about clothes or nudity.
    static func mentionsOutfit(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        let all: [String] = nudePhrases + toplessPhrases + bottomlessPhrases
        if all.contains(where: { containsPhrase(t, $0) }) { return true }
        if !clothingHits(tokens(text)).isEmpty { return true }
        return arabicKinds.contains { t.contains($0.word) }
    }

    // MARK: Building prompts

    /// Words added to the positive prompt for the nudity asked for.
    static func nudityTags(_ level: NudityLevel, male: Bool = false) -> String? {
        if male {
            switch level {
            case .none: return nil
            case .topless: return "shirtless, bare chest"
            case .bottomless: return "bottomless"
            case .nude: return "nude, completely naked, bare chest"
            }
        }
        switch level {
        case .none: return nil
        case .topless: return "topless, bare breasts, nipples"
        case .bottomless: return "bottomless, no panties"
        case .nude: return "nude, completely naked, bare breasts, nipples"
        }
    }

    /// Clothing words added to the negative prompt for the nudity asked for.
    static func clothingNegatives(_ level: NudityLevel, male: Bool = false) -> [String] {
        if male {
            switch level {
            case .none: return []
            case .topless: return ["shirt", "t-shirt", "tank top", "covered chest"]
            case .bottomless: return ["underwear", "boxers", "briefs", "shorts", "pants", "censored"]
            case .nude: return ["clothes", "clothing", "dressed", "shirt", "pants", "shorts", "underwear", "boxers", "briefs",
                                "swim trunks", "covered", "censored"]
            }
        }
        switch level {
        case .none: return []
        case .topless: return ["bra", "shirt", "top", "covered breasts", "censored"]
        case .bottomless: return ["panties", "underwear", "shorts", "pants", "skirt", "censored"]
        case .nude: return ["clothes", "clothing", "dressed", "bra", "panties", "underwear", "shorts", "pants", "shirt",
                            "top", "skirt", "swimsuit", "bikini", "lingerie", "covered", "censored"]
        }
    }

    /// How much nudity a finished positive prompt asks for (used for Imagine prompts too).
    static func nudity(inPrompt text: String) -> NudityLevel {
        var o = apply(message: text, to: OutfitState())
        let t = " " + text.lowercased() + " "
        if promptToplessWords.contains(where: { containsPhrase(t, $0) }) { o.topless = true }
        if promptBottomlessWords.contains(where: { containsPhrase(t, $0) }) { o.bottomless = true }
        return NudityLevel.from(o)
    }

    /// The final chat picture prompt: (APPEARANCE:1.2), trigger words, nudity words, the
    /// outfit (from the app's outfit state), the scene without clothing, "face visible",
    /// then the photo style. Same for every model.
    static func chatPicture(character c: ChatCharacter, scene: String, outfit state: OutfitState,
                            pose: PoseState = PoseState(),
                            style: ChatPromptStyle, settings: GenerationSettings, leading: [String] = [],
                            hairstyle: String? = nil) -> BuiltPrompt {
        let safe = settings.safeMode
        var o: OutfitState = adopt(scene: scene, into: state)
        // Dressed again (or never undressed) with nothing named: the default outfit, minus the
        // pieces taken off. The outfit state replaces the default, it never adds to it.
        if o.pieces.isEmpty && !o.topless && !o.bottomless {
            o.pieces = defaultPieces(c, removed: o.removed)
        }
        // "Take off your shirt / top" before the outfit was known: nothing else covers the
        // top any more, so it's topless (shirtless for men).
        let topRemoved: Bool = o.removed.contains { (g: String) -> Bool in kind(g)?.covers.contains(.top) == true }
        let topCovered: Bool = o.pieces.contains { (p: String) -> Bool in
            guard let g = groupOf(phrase: p), let k = kind(g) else { return false }
            return k.covers.contains(.top)
        }
        if topRemoved && !topCovered { o.topless = true }
        let level: NudityLevel = safe ? .none : NudityLevel.from(o)
        // LOOK only (body, face, hair, eyes, makeup, accessories), with exactly one hairstyle.
        let lookTags: [String] = CharacterLook.withHairstyle(CharacterLook.tags(c.lookText), hairstyle)
        let appearance = lookTags.joined(separator: ", ")
            .replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        let trigger = c.triggerWords.trimmingCharacters(in: .whitespacesAndNewlines)
        var rest: [String] = splitScene(ChatPrompts.sanitizeScene(scene)).rest
        if level != .none {
            rest = rest.filter { (piece: String) -> Bool in
                let p = " " + piece.lowercased() + " "
                return !coverWords.contains { containsPhrase(p, $0) }
            }
        }
        rest = PosePrompt.clean(rest: rest, pose: pose)
        // Men: "chest focus" instead of "breast focus", and "man, male" in the prompt.
        let male: Bool = c.isMale
        var pose = pose
        if male && pose.focus == "breast focus" { pose.focus = "chest focus" }
        var parts: [String] = []
        // A pose or focus asked for: normal appearance weight, so the face doesn't take over.
        if !appearance.isEmpty { parts.append(pose.hasPoseOrFocus ? appearance : "(\(appearance):1.2)") }
        if male && !containsPhrase(" " + appearance.lowercased() + " ", "man") { parts.append("man, male") }
        // Chat <pic> "new": act and position, then camera / POV tags, right after the appearance.
        parts.append(contentsOf: leading.filter { (t: String) -> Bool in !safe || !ScenePic.isExplicit(t) })
        parts.append(contentsOf: pose.weightedTags)
        if !trigger.isEmpty { parts.append(trigger) }
        if let tags = nudityTags(level, male: male) { parts.append(tags) }
        let pieces: [String] = o.pieces.filter { (p: String) -> Bool in
            guard !safe, let g = groupOf(phrase: p), let k = kind(g) else { return true }
            if o.topless && k.covers.contains(.top) { return false }
            if o.bottomless && k.covers.contains(.bottom) { return false }
            return true
        }
        if !pieces.isEmpty { parts.append("wearing " + pieces.joined(separator: ", ")) }
        parts.append(contentsOf: rest)
        let lowerScene = scene.lowercased()
        if !pose.hidesFace && !ChatPrompts.faceHiddenWords.contains(where: { lowerScene.contains($0) }) {
            parts.append("face visible")
        }
        let photoStyle = (c.photoStyle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let positive = settings.positivePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !photoStyle.isEmpty {
            parts.append(photoStyle)
        } else if !positive.isEmpty {
            parts.append(positive)
        } else {
            parts.append(style.qualityTags)
        }
        let finalPositive = parts.filter { !$0.isEmpty }.joined(separator: ", ")
        var extras: [String] = []
        if let r = ChatPrompts.realismNegative(character: c, globalPositive: settings.positivePrompt) { extras.append(r) }
        extras.append(ChatPrompts.safetyNegative)
        if pose.view == "from behind" { extras.append(PosePrompt.behindNegative.joined(separator: ", ")) }
        if male { extras.append("woman, female, breasts") }
        let negative = buildNegative(base: settings.negativePrompt, extras: extras, positive: finalPositive,
                                     level: level, safeMode: false, male: male)
        return BuiltPrompt(positive: finalPositive, negative: negative, outfit: o, pose: pose)
    }

    /// The character's default outfit as outfit pieces (without the groups taken off).
    static func defaultPieces(_ c: ChatCharacter, removed: [String]) -> [String] {
        CharacterLook.tags(c.defaultOutfit).filter { (p: String) -> Bool in
            guard let g = groupOf(phrase: p) else { return true }
            if removed.contains(g) { return false }
            if let k = kind(g), k.underwear && removed.contains("underwear") { return false }
            return true
        }
    }

    /// Words that mark the most distinctive parts of a look (put first, extra weight).
    static let distinctiveWords: [String] = ["hair", "eyes", "eye", "skin", "freckle", "beauty mark", "mole", "tattoo",
                                             "piercing", "necklace", "earring", "glasses", "beard", "stubble", "scar",
                                             "dimple", "braids", "bangs", "bob", "curls", "highlights"]

    /// Avatar prompt by style. Realistic: "<age>-year-old <ethnicity> woman, <look>, confident
    /// sexy pose, looking at viewer, upper body portrait, <setting>, professional photoshoot,
    /// 85mm lens, soft key light, rim light, sharp focus on eyes, detailed skin". Anime:
    /// Danbooru tags (1girl, look, upper body, looking at viewer, background) + anime quality
    /// words. No age when age is Off (unless the look names one). Never a face reference.
    static func avatarPrompt(character c: ChatCharacter, style: ChatPromptStyle, settings: GenerationSettings) -> BuiltPrompt {
        let appearance = [c.lookText, c.defaultOutfit].filter { !$0.isEmpty }.joined(separator: ", ").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        let lower = " " + appearance.lowercased() + " "
        let hasAge: Bool = lower.contains("year-old") || lower.contains("years old")
        let age: Int? = hasAge ? nil : c.ageForPrompts
        let setting: String = (c.favoritePlaces ?? "").split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }
            ?? "luxury penthouse at golden hour"
        let trigger = c.triggerWords.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        if c.style == .anime {
            parts.append(c.isMale ? "1boy, solo" : "1girl, solo")
            if !appearance.isEmpty { parts.append(appearance) }
            if !trigger.isEmpty { parts.append(trigger) }
            parts.append("upper body, looking at viewer, " + setting + " background")
            parts.append("masterpiece, best quality, amazing quality")
        } else {
            let who: String = c.isMale ? "man" : "woman"
            let ethnicity: String = (c.ethnicity ?? "").trimmingCharacters(in: .whitespaces)
            parts.append([age.map { "\($0)-year-old" } ?? "", ethnicity, who].filter { !$0.isEmpty }.joined(separator: " "))
            if !appearance.isEmpty { parts.append(appearance) }
            if !trigger.isEmpty { parts.append(trigger) }
            parts.append((c.isMale ? "confident pose" : "confident sexy pose") + ", looking at viewer, upper body portrait")
            parts.append(setting)
            parts.append("professional photoshoot, 85mm lens, soft key light, rim light, sharp focus on eyes, detailed skin")
            let photoStyle = (c.photoStyle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !photoStyle.isEmpty { parts.append(photoStyle) }
        }
        let positive = parts.joined(separator: ", ")
        var extras: [String] = []
        if c.style == .realistic, let r = ChatPrompts.realismNegative(character: c, globalPositive: settings.positivePrompt) { extras.append(r) }
        extras.append(ChatPrompts.safetyNegative)
        if c.isMale { extras.append("woman, female, breasts") }
        let negative = buildNegative(base: settings.negativePrompt, extras: extras, positive: positive,
                                     level: .none, safeMode: false, male: c.isMale)
        return BuiltPrompt(positive: positive, negative: negative)
    }

    /// Assistant pictures: the Assistant's own prompt + the global positive prompt (or
    /// quality words), Imagine's negative + the anti-minor words. No look, outfit or pose.
    static func assistantPicture(scene: String, style: ChatPromptStyle, settings: GenerationSettings) -> BuiltPrompt {
        let cleanScene: String = scene.trimmingCharacters(in: .whitespacesAndNewlines)
        let positive: String = settings.positivePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalPositive: String = [cleanScene, positive.isEmpty ? style.qualityTags : positive]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        let level: NudityLevel = settings.safeMode ? .none : nudity(inPrompt: cleanScene)
        let negative = buildNegative(base: settings.negativePrompt, extras: [ChatPrompts.safetyNegative],
                                     positive: finalPositive, level: level, safeMode: false)
        return BuiltPrompt(positive: finalPositive, negative: negative)
    }

    /// What the image engine really gets, for every path (Imagine, Remix, Edit, Extend,
    /// chat). Safe mode works the same everywhere: on = its words are added to the
    /// negative; off = nothing that blocks nudity is added, and when the prompt asks for
    /// nudity, words that would block it are taken out of the negative.
    static func engine(prompt text: String, hiddenSuffix: String?, settings s: GenerationSettings,
                       addGlobalPositive: Bool) -> BuiltPrompt {
        var positive = hiddenSuffix.map { text + ", " + $0 } ?? text
        let global = s.positivePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if addGlobalPositive && !global.isEmpty && !positive.lowercased().contains(global.lowercased()) {
            positive += ", " + global
        }
        let level: NudityLevel = s.safeMode ? .none : nudity(inPrompt: text)
        // Seen from behind: the face words go to the negative (unless the prompt asks for them).
        var extras: [String] = []
        if PosePrompt.apply(message: text, to: PoseState()).view == "from behind" {
            let lower = " " + positive.lowercased() + " "
            extras = PosePrompt.behindNegative.filter { (w: String) -> Bool in !containsPhrase(lower, w) }
        }
        let negative = buildNegative(base: s.negativePrompt, extras: extras, positive: positive,
                                     level: level, safeMode: s.safeMode)
        return BuiltPrompt(positive: positive, negative: negative)
    }

    /// The negative prompt: the person's words + extras, without anything that would
    /// block the nudity asked for, + clothing words for it (only those not in the
    /// positive prompt), + Safe mode words when it's on. No duplicates.
    static func buildNegative(base: String, extras: [String], positive: String,
                              level: NudityLevel, safeMode: Bool, male: Bool = false) -> String {
        var terms: [String] = []
        for chunk in [base] + extras {
            for t in chunk.components(separatedBy: ",") {
                let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { terms.append(trimmed) }
            }
        }
        if level != .none && !safeMode {
            terms = terms.filter { (t: String) -> Bool in
                let plain = t.lowercased().replacingOccurrences(of: "[()\\[\\]]", with: "", options: .regularExpression)
                    .replacingOccurrences(of: ":[0-9.]+$", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                return !nudityBlockers.contains(plain)
            }
            let lowerPositive = " " + positive.lowercased() + " "
            for w in clothingNegatives(level, male: male) where !containsPhrase(lowerPositive, w) {
                terms.append(w)
            }
        }
        if safeMode {
            terms.append(contentsOf: SafeMode.negativeTerms.components(separatedBy: ", "))
        }
        var seen = Set<String>()
        var out: [String] = []
        for t in terms where !seen.contains(t.lowercased()) {
            seen.insert(t.lowercased())
            out.append(t)
        }
        return out.joined(separator: ", ")
    }

    /// Told to the hidden scene step so it can't carry over removed clothes.
    static func outfitInstruction(_ o: OutfitState, safeMode: Bool) -> String? {
        let level: NudityLevel = safeMode ? .none : NudityLevel.from(o)
        var lines: [String] = []
        switch level {
        case .nude: lines.append("Right now: completely nude, no clothes at all.")
        case .topless: lines.append("Right now: topless, nothing on top.")
        case .bottomless: lines.append("Right now: bottomless, nothing below the waist.")
        case .none: break
        }
        if !o.pieces.isEmpty { lines.append("Wearing: \(o.pieces.joined(separator: ", ")).") }
        if !safeMode && !o.removed.isEmpty {
            lines.append("NOT wearing: \(o.removed.joined(separator: ", ")).")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}

/// What Settings › About › Test chat prompt shows.
struct ChatPromptPreview: Hashable {
    var positive: String
    var negative: String
    var outfit: String
    var pose: String
    var sceneNote: String
    var note: String
}

extension PromptBuilder {
    /// Editable in Settings › Advanced › app fix (list.PromptBuilder.nudePhrases).
    static var nudePhrases: [String] { RulesStore.shared.list("list.PromptBuilder.nudePhrases") }
}

extension PromptBuilder {
    /// Editable in Settings › Advanced › app fix (list.PromptBuilder.toplessPhrases).
    static var toplessPhrases: [String] { RulesStore.shared.list("list.PromptBuilder.toplessPhrases") }
}

extension PromptBuilder {
    /// Editable in Settings › Advanced › app fix (list.PromptBuilder.bottomlessPhrases).
    static var bottomlessPhrases: [String] { RulesStore.shared.list("list.PromptBuilder.bottomlessPhrases") }
}

extension PromptBuilder {
    /// Editable in Settings › Advanced › app fix (list.PromptBuilder.arabicRemove).
    static var arabicRemove: [String] { RulesStore.shared.list("list.PromptBuilder.arabicRemove") }
}

extension PromptBuilder {
    /// Editable in Settings › Advanced › app fix (list.PromptBuilder.arabicWear).
    static var arabicWear: [String] { RulesStore.shared.list("list.PromptBuilder.arabicWear") }
}

extension PromptBuilder {
    /// Editable in Settings › Advanced › app fix (list.PromptBuilder.coverWords).
    static var coverWords: [String] { RulesStore.shared.list("list.PromptBuilder.coverWords") }
}
