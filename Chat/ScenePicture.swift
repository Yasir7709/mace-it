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

/// Per chat: which picture engine (chat menu).
enum ChatPictureEngine: String, CaseIterable {
    case auto, sdxl, qwen

    var title: String {
        switch self {
        case .auto: return "Auto"
        case .sdxl: return "SDXL only"
        case .qwen: return "Qwen edit only"
        }
    }
}

/// The hidden first line of a character reply: <pic mode="edit|new">…</pic>.
struct PicLine: Equatable {
    enum Mode: String { case edit, new }
    let mode: Mode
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

    func engine(_ conv: UUID?) -> ChatPictureEngine {
        guard let c = conv else { return .auto }
        return ChatPictureEngine(rawValue: UserDefaults.standard.string(forKey: "chatpic.engine." + c.uuidString) ?? "") ?? .auto
    }

    func setEngine(_ e: ChatPictureEngine, _ conv: UUID?) {
        guard let c = conv else { return }
        UserDefaults.standard.set(e.rawValue, forKey: "chatpic.engine." + c.uuidString)
        version += 1
    }

    /// "Picture model for new pictures": SDXL (default) or Qwen 2.1.
    func qwenForNew(_ conv: UUID?) -> Bool {
        guard let c = conv else { return false }
        return UserDefaults.standard.bool(forKey: "chatpic.qwenNew." + c.uuidString)
    }

    func setQwenForNew(_ on: Bool, _ conv: UUID?) {
        guard let c = conv else { return }
        UserDefaults.standard.set(on, forKey: "chatpic.qwenNew." + c.uuidString)
        version += 1
    }

    func state(_ conv: UUID?) -> SceneState {
        guard let c = conv, let d = UserDefaults.standard.data(forKey: "chatpic.state." + c.uuidString),
              let s = try? JSONDecoder().decode(SceneState.self, from: d) else { return SceneState() }
        return s
    }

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
        return PicLine(mode: attrs.contains("edit") ? .edit : .new, text: String(body.prefix(600)))
    }

    /// The reply without its <pic> line (an unfinished one hides the rest while streaming).
    static func strip(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "<pic[^>]*>[\\s\\S]*?</pic>", with: "", options: [.regularExpression, .caseInsensitive])
        if let open = t.range(of: "<pic", options: .caseInsensitive) { t = String(t[..<open.lowerBound]) }
        return t
    }

    /// Added to the character's system prompt (nil = pictures off).
    static func instruction(mode: ChatPictureMode, forced: Bool, hasPrevious: Bool, lastView: String? = nil) -> String? {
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
            lines.append("<pic mode=\"edit\">short plain-English instruction to change the PREVIOUS picture, e.g. turn her around to show her back, same outfit, same room</pic> — when you, the outfit and the place stay the same and only the pose, angle, expression or a small detail changes.")
        }
        lines.append("<pic mode=\"new\">comma-separated image tags: pose, camera angle, framing, expression, outfit, location, lighting</pic> — for the first picture or when the scene clearly changes.")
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
}
