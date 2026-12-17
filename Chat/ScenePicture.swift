import Foundation
import SwiftUI

/// Per chat: when the character sends pictures (chat menu).
enum ChatPictureMode: String, CaseIterable {
    case off, ask, every

    var title: String {
        switch self {
        case .off: return "Off"
        case .ask: return "When I ask"
        case .every: return "Every reply"
        }
    }
}

/// Per chat: "Pictures in chat" (chat settings). SDXL only = every picture uses the same
/// checkpoint, LoRA and VAE, so nothing reloads; SDXL + Qwen edits = small edits with Qwen 2.1.
enum ChatPictureEngine: String, CaseIterable {
    case sdxl, sdxlQwen

    var title: String {
        switch self {
        case .sdxl: return "SDXL only (fast)"
        case .sdxlQwen: return "SDXL + Qwen edits (slower when switching)"
        }
    }

    static let note = "Switching between SDXL and Qwen reloads the model (~20 s on a 32 GB GPU)."
}

/// The hidden first line of a character reply: <pic mode="edit|remix|new">…</pic>.
struct PicLine: Equatable {
    enum Mode: String { case edit, remix, new }
    var mode: Mode
    let text: String

    /// `<pic mode="new">…</pic>` (Info).
    var raw: String { "<pic mode=\"\(mode.rawValue)\">\(text)</pic>" }
}

/// What the chat's pictures show right now: kept until the story changes it.
struct SceneState: Codable, Equatable {
    var outfit: String = ""
    var location: String = ""
    var timeOfDay: String = ""
    /// The SDXL scene tags of the last picture (rebuilt with an edit instruction).
    var lastTags: String = ""
    /// Gallery id of the last chat picture (the Qwen edit source).
    var lastPictureID: String? = nil
    /// The last picture's view / framing ("from behind, lower body") — for the chat model only.
    var lastView: String? = nil
    /// Gallery id of the last picture made with "new" ("Edit from: last new picture").
    var lastNewPictureID: String? = nil

    /// "outfit: red dress · location: bedroom · time: night"
    var summary: String {
        var parts: [String] = []
        if !outfit.isEmpty { parts.append("outfit: " + outfit) }
        if !location.isEmpty { parts.append("location: " + location) }
        if !timeOfDay.isEmpty { parts.append("time: " + timeOfDay) }
        return parts.isEmpty ? "(nothing yet)" : parts.joined(separator: " · ")
    }
}

/// Settings per chat (picture mode, engine, scene state), saved in UserDefaults.
@MainActor
final class ChatPictureSettings: ObservableObject {
    static let shared = ChatPictureSettings()
    @Published private(set) var version: Int = 0

    private init() {}

    func mode(_ conv: UUID?) -> ChatPictureMode {
        guard let c = conv else { return .ask }
        return ChatPictureMode(rawValue: UserDefaults.standard.string(forKey: "chatpic.mode." + c.uuidString) ?? "") ?? .ask
    }

    func setMode(_ m: ChatPictureMode, _ conv: UUID?) {
        guard let c = conv else { return }
        UserDefaults.standard.set(m.rawValue, forKey: "chatpic.mode." + c.uuidString)
        version += 1
    }

    /// Default "SDXL only (fast)" (older saved choices start as SDXL only too).
    func engine(_ conv: UUID?) -> ChatPictureEngine {
        guard let c = conv else { return .sdxl }
        return ChatPictureEngine(rawValue: UserDefaults.standard.string(forKey: "chatpic.engine2." + c.uuidString) ?? "") ?? .sdxl
    }

    func setEngine(_ e: ChatPictureEngine, _ conv: UUID?) {
        guard let c = conv else { return }
        UserDefaults.standard.set(e.rawValue, forKey: "chatpic.engine2." + c.uuidString)
        version += 1
    }

    func state(_ conv: UUID?) -> SceneState {
        guard let c = conv, let d = UserDefaults.standard.data(forKey: "chatpic.state." + c.uuidString),
              let s = try? JSONDecoder().decode(SceneState.self, from: d) else { return SceneState() }
        return s
    }

    func bump() { version += 1 }

    func setState(_ s: SceneState, _ conv: UUID?) {
        guard let c = conv, let d = try? JSONEncoder().encode(s) else { return }
        UserDefaults.standard.set(d, forKey: "chatpic.state." + c.uuidString)
    }
}

enum ScenePic {
    /// The first complete <pic …>…</pic> in the streamed text.
    static func parse(_ raw: String) -> PicLine? {
        guard let open = raw.range(of: "<pic", options: .caseInsensitive),
              let tagEnd = raw.range(of: ">", range: open.upperBound..<raw.endIndex),
              let close = raw.range(of: "</pic>", options: .caseInsensitive, range: tagEnd.upperBound..<raw.endIndex) else { return nil }
        let attrs = String(raw[open.upperBound..<tagEnd.lowerBound]).lowercased()
        let body = String(raw[tagEnd.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        let mode: PicLine.Mode = attrs.contains("remix") ? .remix : (attrs.contains("edit") ? .edit : .new)
        return PicLine(mode: mode, text: String(body.prefix(600)))
    }

    /// The reply without its <pic> line (an unfinished one hides the rest while streaming).
    static func strip(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "<pic[^>]*>[\\s\\S]*?</pic>", with: "", options: [.regularExpression, .caseInsensitive])
        // The <vid> line (video) is hidden the same way.
        t = t.replacingOccurrences(of: "<vid[^>]*>[\\s\\S]*?</vid>", with: "", options: [.regularExpression, .caseInsensitive])
        if let open = t.range(of: "<pic", options: .caseInsensitive) { t = String(t[..<open.lowerBound]) }
        if let open = t.range(of: "<vid", options: .caseInsensitive) { t = String(t[..<open.lowerBound]) }
        return t
    }

    /// Added to the character's system prompt (nil = pictures off). SDXL lines are short
    /// Danbooru-style tags (the checkpoint is Illustrious-based); Qwen edits are one sentence.
    static func instruction(mode: ChatPictureMode, forced: Bool, hasPrevious: Bool, lastView: String? = nil,
                            qwenEdits: Bool = false) -> String? {
        guard mode != .off else { return nil }
        var lines: [String] = []
        if let v = lastView, !v.isEmpty { lines.append("Last picture: " + v + ".") }
        lines.append("For 'turn around' and similar requests, describe the change relative to the last picture (if it showed her back, turn her to face the camera).")
        let when: String
        if mode == .every || forced {
            when = "This time you MUST start your reply with exactly one hidden picture line."
        } else {
            when = "Only when a picture fits (the user asks to see something, or the scene clearly changes), start your reply with exactly one hidden picture line; otherwise write no picture line."
        }
        lines.append(when)
        lines.append("The picture line is one of:")
        if hasPrevious {
            if qwenEdits {
                lines.append("<pic mode=\"edit\">one short natural English sentence describing the change to the PREVIOUS picture, e.g. She turns around and looks over her shoulder at the camera.</pic> — a small non-explicit change only: expression, smile, looking at the camera.")
            } else {
                lines.append("<pic mode=\"edit\">short Danbooru tags for the small change, e.g. from behind, looking back, smile</pic> — a small non-explicit change of the PREVIOUS picture only: expression, smile, looking at the camera.")
            }
            lines.append("<pic mode=\"remix\">short Danbooru tags for the new clothing state, e.g. nude, completely nude</pic> — same pose, place and framing as the PREVIOUS picture, only the clothing removed or changed.")
        }
        lines.append("<pic mode=\"new\">short Danbooru tags: act and position, camera / POV, framing, expression, outfit, location, lighting</pic> — the first picture, a new place, turning around, another pose (sit, lie down, kneel…), fully nude, or any sexual act or position.")
        lines.append("The picture line must show exactly what your message says: the same place, clothes and pose. If your message moves to a new place, use mode new with that location. Never add nudity your message doesn't describe.")
        lines.append("Danbooru tags = short lowercase tags separated by commas, no sentences and no weights.")
        lines.append("If the picture shows an act with the user (oral, handjob, sex, touching him), always include: pov, 1boy, male pov, the body part named plainly (penis) and the act tags (fellatio, handjob, sex…). Camera: oral, handjob or kneeling → pov, from above, looking up at viewer; from behind → pov, from behind; lying → pov, from above, on back. Then never add cowboy shot, front view, face view, portrait or selfie. The clothing follows your message (nude, dress pulled down…).")
        lines.append("Never write your name or nickname in the picture line.")
        lines.append("When the user asks for a picture, ALWAYS include the picture line — never say you can't send pictures right now. You may react in character in your message.")
        lines.append("Then write your normal text message on the next line. Never mention the picture line in your message. Everyone in pictures is an adult.")
        return lines.joined(separator: "\n")
    }

    private static let locationWords: [String] = ["bedroom", "bathroom", "kitchen", "living room", "office", "beach", "pool",
                                                  "park", "street", "car", "gym", "cafe", "restaurant", "bar", "hotel",
                                                  "forest", "garden", "balcony", "studio", "classroom", "outdoors", "indoors",
                                                  "room", "shower", "bed", "sofa", "couch"]
    private static let timeWords: [String] = ["night", "evening", "morning", "sunset", "sunrise", "daytime", "day", "dusk", "dawn"]
    private static let outfitWords: [String] = ["dress", "shirt", "top", "skirt", "jeans", "shorts", "bikini", "swimsuit",
                                                "lingerie", "bra", "panties", "hoodie", "jacket", "sweater", "uniform",
                                                "pajamas", "robe", "towel", "nude", "naked", "leggings", "stockings",
                                                "heels", "suit", "tank top", "crop top", "outfit", "wearing"]

    /// The scene state after this picture (outfit, place and time from the tags).
    static func updated(_ s: SceneState, tags: String) -> SceneState {
        var out = s
        let list = tags.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let lower = list.map { $0.lowercased() }
        let outfit = zip(list, lower).filter { (pair: (String, String)) -> Bool in
            outfitWords.contains { pair.1.contains($0) }
        }.map { $0.0 }
        if !outfit.isEmpty { out.outfit = outfit.joined(separator: ", ") }
        if let place = zip(list, lower).first(where: { (pair: (String, String)) -> Bool in locationWords.contains { pair.1.contains($0) } }) {
            out.location = place.0
        }
        if let time = zip(list, lower).first(where: { (pair: (String, String)) -> Bool in timeWords.contains { pair.1.contains($0) } }) {
            out.timeOfDay = time.0
        }
        let view: [String] = viewTags(tags)
        out.lastView = (view + [out.location]).filter { !$0.isEmpty }.joined(separator: ", ")
        return out
    }

    private static let viewWords: [String] = ["from behind", "back view", "from back", "from side", "side view", "profile",
                                              "front view", "from front", "from above", "from below", "looking back",
                                              "looking at viewer", "close-up", "closeup", "lower body", "upper body",
                                              "full body", "cowboy shot", "portrait", "ass focus", "breast focus",
                                              "face focus", "pov", "over the shoulder"]

    /// The view / focus / framing tags of a <pic> line (only these decide the pose).
    static func viewTags(_ tags: String) -> [String] {
        tags.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { (t: String) -> Bool in
                let l = t.lowercased()
                return viewWords.contains { l.contains($0) }
            }
    }

    /// A "new" picture without a view tag: front view, looking at viewer, face visible, cowboy shot.
    static func withDefaultView(_ tags: String) -> String {
        let l = tags.lowercased()
        let hasView: Bool = ["from behind", "back view", "from back", "from side", "side view", "profile", "front view",
                             "from front", "from above", "from below", "pov", "looking back"].contains { l.contains($0) }
        let hasFraming: Bool = ["close-up", "closeup", "lower body", "upper body", "full body", "cowboy shot", "portrait"]
            .contains { l.contains($0) }
        var extra: [String] = []
        if !hasView { extra.append(contentsOf: ["front view", "looking at viewer", "face visible"]) }
        if !hasFraming { extra.append("cowboy shot") }
        return extra.isEmpty ? tags : tags + ", " + extra.joined(separator: ", ")
    }

    /// Outfit, place and time from the scene state (never its view / framing tags).
    static func stateTags(_ s: SceneState) -> String {
        [s.outfit, s.location, s.timeOfDay].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// 832×1216 portrait, or 1216×832 for wide framings.
    static func size(for tags: String) -> (Int, Int) {
        let t = tags.lowercased()
        let wide: [String] = ["landscape", "wide shot", "panorama", "lying on", "lying down", "horizontal", "wide angle"]
        return wide.contains(where: { t.contains($0) }) ? (1216, 832) : (832, 1216)
    }
}

/// Edit Picture › "Qwen edit" (no mask: the prompt is the instruction), when the active
/// server has Qwen Image 2.1.
enum QwenEditOption {
    static let key = "edit.qwen"
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// What a chat picture job needs beyond the prompt (looked up by its tag in the generator).
struct ChatPictureExtra {
    /// Qwen edit: the instruction and the previous picture (nil = SDXL).
    var qwenInstruction: String? = nil
    var previousImage: URL? = nil
    /// Edit Picture with "Qwen edit": the picture itself.
    var sourceImage: UIImage? = nil
    /// A chat "new" picture with Qwen 2.1 text-to-image.
    var qwenGenerate: Bool = false
    /// Fast preset: a speed LoRA with its steps / CFG.
    var fast: Bool = true
    var size: (Int, Int)? = nil
    /// The character's avatar as an IP-Adapter face reference (when the server has it).
    var faceRef: URL? = nil
    /// A chat <pic> picture: made with the server's SDXL checkpoint (never the Imagine
    /// model when that's Qwen / Z-Image / Krea), except Qwen edits.
    var isChat: Bool = false
    /// Avatar options: 4 in one server job (batch_size 4, one seed), previews shown together.
    var avatarBatch: Bool = false
    /// edit / remix / new and why ("model" or the auto switch).
    var picMode: PicLine.Mode? = nil
    var modeReason: String = ""
    /// SDXL img2img (edit / remix): the previous picture and the denoise.
    var sdxlSource: URL? = nil
    var denoise: Double? = nil
    /// The chat picture settings used (every value sent exactly as set).
    var config: ChatPictureConfig? = nil
    /// Where each value came from (Info): "sdxl.cfg" → "character".
    var configSources: [String: String] = [:]
    /// The server model to use (the character's), nil = the usual one.
    var serverModel: String? = nil
    /// Negative tags for clothes that are off (outfit state).
    var extraNegative: String = ""
    /// Outfit state and location (Info).
    var outfitState: String = ""
    var location: String = ""
}

// MARK: Picture modes (auto switch) and tag clean-up

extension ScenePic {
    /// Sexual acts and positions: the act or camera changes the composition → "new".
    private static let actWords: [String] = [
        "sex", "having sex", "fuck", "fucking", "fucked", "blowjob", "fellatio", "cunnilingus", "handjob", "titjob",
        "paizuri", "footjob", "missionary", "doggystyle", "doggy style", "doggy", "cowgirl", "reverse cowgirl",
        "cowgirl position", "riding", "69", "penetration", "vaginal", "anal", "oral", "deepthroat", "cum", "cumshot",
        "orgasm", "masturbation", "masturbating", "masturbate", "fingering", "grinding", "straddling", "spread legs",
        "spreading legs", "legs spread", "on all fours", "all fours", "bent over", "mating press", "prone bone",
        "spooning", "sucking", "licking", "thrusting", "penis", "dick", "cock", "sex position", "new position",
        "another position", "change position", "switch position", "different position", "lying on back", "on back",
        "lying on stomach", "legs up", "legs over head"]
    /// Undressing, nudity or a clothing change in the same pose → "remix".
    private static let nudityWords: [String] = [
        "nude", "naked", "topless", "bottomless", "undress", "undressing", "undressed", "strip", "stripping",
        "take off", "takes off", "taking off", "took off", "remove", "removes", "removing", "lingerie", "underwear",
        "panties", "bra", "nipples", "breasts", "bare", "no clothes", "without clothes", "clothes off", "change into",
        "changes into", "changing into", "put on", "puts on", "wearing nothing", "bikini", "swimsuit", "towel",
        "pussy", "completely nude", "naked body"]

    /// Whole words / phrases only ("sexy" never counts as "sex").
    private static func has(_ words: [String], in text: String) -> Bool {
        let cleaned: String = text.lowercased().unicodeScalars.map { (u: Unicode.Scalar) -> String in
            CharacterSet.alphanumerics.contains(u) ? String(u) : " "
        }.joined()
        let padded: String = " " + cleaned.split(separator: " ").joined(separator: " ") + " "
        return words.contains { padded.contains(" " + $0 + " ") }
    }

    static func isSexualAct(_ text: String) -> Bool { has(actWords, in: text) }
    static func isNudity(_ text: String) -> Bool { has(nudityWords, in: text) }
    /// Never sent to Qwen.
    static func isExplicit(_ text: String) -> Bool { isSexualAct(text) || isNudity(text) }

    /// The mode the app uses and why: a sexual act or position (in the <pic> line or the
    /// user's message) → new; undressing / nudity in the same pose → remix; otherwise the
    /// model's choice.
    static func decide(_ pic: PicLine, userText: String, hasPrevious: Bool) -> (mode: PicLine.Mode, reason: String) {
        if isSexualAct(pic.text) || isSexualAct(userText) {
            return (.new, pic.mode == .new ? "model" : "auto switch (sexual act or position → new)")
        }
        guard hasPrevious else {
            return (.new, pic.mode == .new ? "model" : "auto switch (no previous picture → new)")
        }
        // Fully nude / lower clothing off: a new picture (face reference, same place and pose tags).
        if pic.mode != .new && (isFullUndress(pic.text) || isFullUndress(userText)) {
            return (.new, "auto switch (fully nude or lower clothing removed → new)")
        }
        // Turning around, another pose, sitting, lying down…: a new picture with the face reference.
        if pic.mode != .new && (isPoseChange(pic.text) || isPoseChange(userText)) {
            return (.new, "auto switch (pose or view change → new)")
        }
        if pic.mode == .edit && (isNudity(pic.text) || isNudity(userText)) {
            return (.remix, "auto switch (undressing or nudity in the same pose → remix)")
        }
        return (pic.mode, "model")
    }

    private static let poseWords: [String] = [
        "turn around", "turns around", "turning around", "turn", "turns", "show your back", "your back", "her back",
        "from behind", "back view", "looking back", "sit", "sits", "sitting", "sit down", "lie", "lies", "lying",
        "lie down", "lying down", "kneel", "kneeling", "stand up", "standing", "bend over", "bending", "squat",
        "squatting", "different pose", "another pose", "new pose", "change pose", "pose", "walk", "walking",
        "lean", "leaning", "on the bed", "on her back", "on her stomach", "from side", "side view", "from above",
        "from below", "full body", "close up", "close-up"]
    private static let fullUndressWords: [String] = [
        "fully nude", "completely nude", "totally nude", "naked", "nude", "remove everything", "take everything off",
        "takes everything off", "strip completely", "all clothes off", "no clothes", "bottomless", "take off her pants",
        "takes off her pants", "pants off", "jeans off", "skirt off", "panties off", "take off your pants",
        "take off your jeans", "take off your skirt", "take off your panties", "removes her jeans", "removes her pants",
        "removes her skirt", "removes her panties", "pull down", "pulls down"]

    /// A pose / view / framing change (small changes like a smile or looking at the camera aren't).
    static func isPoseChange(_ text: String) -> Bool { has(poseWords, in: text) }
    /// Everything off, or the lower clothing off.
    static func isFullUndress(_ text: String) -> Bool { has(fullUndressWords, in: text) }

    /// Negative tags for clothes the outfit state says are off ("nude" → no jeans, pants…).
    static func removedClothesNegative(_ outfit: String) -> String {
        let l = " " + outfit.lowercased() + " "
        var out: [String] = []
        if l.contains("nude") || l.contains("naked") {
            out = ["clothes", "shirt", "top", "bra", "jeans", "pants", "leggings", "shorts", "skirt", "dress", "panties", "underwear"]
        } else {
            if l.contains("topless") { out += ["shirt", "top", "bra", "jacket"] }
            if l.contains("bottomless") { out += ["jeans", "pants", "leggings", "shorts", "skirt", "panties"] }
        }
        return out.joined(separator: ", ")
    }

    /// The picture must match the reply: a new place in the reply → that location and mode
    /// new; clothes the reply names are added; nudity neither the reply nor the user's message
    /// describes is taken out. Returns the line and Info notes.
    static func reconcile(_ pic: PicLine, reply: String, userText: String, state: SceneState) -> (pic: PicLine, notes: [String]) {
        guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (pic, []) }
        var tags: [String] = splitTags(pic.text)
        var mode: PicLine.Mode = pic.mode
        var notes: [String] = []
        let replyLower: String = reply.lowercased()
        // Location.
        let replyPlace: String? = locationWords.first { (w: String) -> Bool in has([w], in: reply) && w != "room" && w != "bed" }
        if let place = replyPlace, !pic.text.lowercased().contains(place) {
            tags = tags.filter { (t: String) -> Bool in !locationWords.contains { t.lowercased().contains($0) } }
            tags.append(place)
            if !state.location.lowercased().contains(place) && mode != .new {
                mode = .new
                notes.append("Reply moves to \"\(place)\": location updated, mode new")
            } else {
                notes.append("Location from the reply: \(place)")
            }
        }
        // Clothes the reply names.
        let worn: [String] = outfitWords.filter { (w: String) -> Bool in
            w != "wearing" && w != "outfit" && w != "nude" && w != "naked" && has([w], in: reply) && !pic.text.lowercased().contains(w)
        }
        if !worn.isEmpty && !isNudity(pic.text) {
            tags.append(contentsOf: worn)
            notes.append("Clothes from the reply: " + worn.joined(separator: ", "))
        }
        // No nudity the reply / message doesn't describe.
        if isNudity(pic.text) && !isNudity(reply) && !isNudity(userText) && !replyLower.contains("undress") {
            let before = tags.count
            tags = tags.filter { (t: String) -> Bool in !isNudity(t) }
            if tags.count != before { notes.append("Nudity tags removed (the reply doesn't describe it)") }
        }
        let text: String = tags.joined(separator: ", ")
        return (PicLine(mode: mode, text: text.isEmpty ? pic.text : text), notes)
    }

    /// The act / position tags of a <pic> line (they go right after the appearance).
    static func actTags(_ tags: String) -> [String] {
        splitTags(tags).filter { (t: String) -> Bool in isSexualAct(t) }
    }

    /// Tags split at commas outside ( ) / [ ] (weights like "(a, b:1.2)" stay one piece).
    static func splitTags(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var depth = 0
        for ch in text {
            if ch == "(" || ch == "[" { depth += 1 }
            if ch == ")" || ch == "]" { depth = max(0, depth - 1) }
            if ch == "," && depth == 0 {
                out.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        out.append(current)
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// "(red dress:1.2)" → "red dress" (for comparing tags).
    static func plainTag(_ t: String) -> String {
        t.lowercased()
            .replacingOccurrences(of: ":[0-9.]+\\s*\\)?$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[()\\[\\]{}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The same prompt with every tag only once (the first one is kept).
    static func dedupeTags(_ text: String) -> String {
        var seen: Set<String> = []
        var kept: [String] = []
        for t in splitTags(text) {
            let key = plainTag(t)
            if key.isEmpty || seen.contains(key) { continue }
            seen.insert(key)
            kept.append(t)
        }
        return kept.joined(separator: ", ")
    }

    private static let qualityWords: [String] = ["masterpiece", "best quality", "high quality", "amazing quality",
                                                 "very aesthetic", "absurdres", "highres", "newest", "ultra detailed",
                                                 "score_9", "score_8_up", "score_7_up", "score 9", "score 8 up",
                                                 "score 7 up", "8k", "4k", "hdr"]

    /// Qwen / Z-Image / Krea: no SDXL weights ("(… :1.2)"), no quality tags, and a tag
    /// list turned into one natural sentence.
    static func naturalSentence(_ text: String) -> String {
        var t = text.replacingOccurrences(of: ":\\s*[0-9.]+\\s*\\)", with: ")", options: .regularExpression)
            .replacingOccurrences(of: "[()\\[\\]{}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\bBREAK\\b", with: ",", options: .regularExpression)
            .replacingOccurrences(of: "_", with: " ")
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        var seen: Set<String> = []
        let pieces: [String] = splitTags(t).filter { (p: String) -> Bool in
            let key = p.lowercased()
            if qualityWords.contains(key) || seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
        guard !pieces.isEmpty else { return t.trimmingCharacters(in: .whitespacesAndNewlines) }
        let words: Int = pieces.reduce(0) { (n: Int, p: String) -> Int in n + p.split(separator: " ").count }
        let looksLikeTags: Bool = pieces.count > 2 && Double(words) / Double(pieces.count) <= 4
        var sentence: String
        if looksLikeTags {
            sentence = "A photo of " + pieces[0] + (pieces.count > 1 ? ", " + pieces.dropFirst().joined(separator: ", ") : "")
        } else {
            sentence = pieces.joined(separator: ", ")
        }
        sentence = sentence.trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
        if let first = sentence.first { sentence = first.uppercased() + sentence.dropFirst() }
        return sentence + "."
    }
}

// MARK: Scene tags per mode

extension ScenePic {
    static func isOutfitTag(_ tag: String) -> Bool {
        let l = tag.lowercased()
        return outfitWords.contains { l.contains($0) }
    }

    /// The SDXL scene tags for a chat picture and the scene state after it.
    /// new: act / position tags, then camera / POV tags, then the rest, then outfit and place
    /// from the scene state (the appearance goes first and the quality tags last in the prompt).
    /// edit: the change, then the last picture's tags (its view tags replaced when the change
    /// has its own). remix: the new clothing, then the last picture's tags without clothing.
    static func sceneTags(_ pic: PicLine, state old: SceneState) -> (scene: String, leading: [String], state: SceneState) {
        var state = old
        let lastTags: String = old.lastTags.isEmpty ? stateTags(old) : old.lastTags
        switch pic.mode {
        case .new:
            // Keep the previous picture's framing when the line names none.
            let framing: [String] = ["close-up", "closeup", "upper body", "lower body", "full body", "cowboy shot", "portrait"]
            var source: String = pic.text
            if !framing.contains(where: { pic.text.lowercased().contains($0) }),
               let f = splitTags(lastTags).first(where: { (t: String) -> Bool in framing.contains { t.lowercased().contains($0) } }) {
                source += ", " + f
            }
            // Acts with the user: pov, 1boy, his body part and a fitting camera (no default view).
            let fresh: String = involvesUser(pic.text) ? withUserAct(pic.text) : withDefaultView(source)
            state = updated(state, tags: fresh)
            let acts: [String] = actTags(pic.text)
            let views: [String] = viewTags(fresh)
            let rest: [String] = splitTags(fresh).filter { (t: String) -> Bool in !acts.contains(t) && !views.contains(t) }
            let scene: String = dedupeTags((acts + views + rest + [stateTags(state)]).joined(separator: ", "))
            return (scene, acts + views, state)
        case .edit:
            let newViews: [String] = viewTags(pic.text)
            let kept: [String] = splitTags(lastTags).filter { (t: String) -> Bool in
                newViews.isEmpty || viewTags(t).isEmpty
            }
            let l = pic.text.lowercased()
            if l.contains("back") && (l.contains("turn") || l.contains("show") || l.contains("behind")) {
                state.lastView = ["from behind", state.location].filter { !$0.isEmpty }.joined(separator: ", ")
            } else if l.contains("face") || l.contains("front") || l.contains("turn around") {
                state.lastView = ["front view, looking at viewer", state.location].filter { !$0.isEmpty }.joined(separator: ", ")
            } else if !newViews.isEmpty {
                state.lastView = (newViews + [state.location]).filter { !$0.isEmpty }.joined(separator: ", ")
            }
            return (dedupeTags(([pic.text] + kept).joined(separator: ", ")), [], state)
        case .remix:
            let kept: [String] = splitTags(lastTags).filter { (t: String) -> Bool in !isOutfitTag(t) }
            let clothing: [String] = splitTags(pic.text).filter { (t: String) -> Bool in isOutfitTag(t) }
            if !clothing.isEmpty { state.outfit = clothing.joined(separator: ", ") }
            return (dedupeTags(([pic.text] + kept).joined(separator: ", ")), [], state)
        }
    }
}
