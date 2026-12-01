import Foundation

// Pose, camera view, framing and body-part focus, read by the app from what the person
// wrote (English and Arabic) — part of the shared PromptBuilder, the same for every model.

/// Pose and camera for one chat, worked out again from the chat's messages every time.
struct PoseState: Codable, Hashable {
    /// e.g. "on all fours", "sitting", "lying on back".
    var pose: String? = nil
    /// e.g. "from behind", "from side", "from above", "from below", "pov", "mirror selfie".
    var view: String? = nil
    /// "full body", "upper body", "lower body", "close-up".
    var framing: String? = nil
    /// e.g. "ass focus", "back focus", "legs focus".
    var focus: String? = nil

    var isEmpty: Bool { pose == nil && view == nil && framing == nil && focus == nil }

    /// A pose or focus was asked for (the appearance then gets normal weight).
    var hasPoseOrFocus: Bool { pose != nil || focus != nil || view == "from behind" }

    /// The face isn't the point of the picture: no "face visible".
    var hidesFace: Bool { view == "from behind" || focus != nil || framing == "lower body" }

    /// Tags for the prompt, strongest first: view, pose, focus (weighted), then framing.
    var weightedTags: [String] {
        var out: [String] = []
        for t in [view, pose, focus].compactMap({ $0 }) { out.append("(\(t):1.3)") }
        if let f = framing { out.append(f) }
        return out
    }

    /// e.g. "Pose: on all fours · View: from behind · Focus: ass focus · Framing: lower body"
    var summary: String {
        var parts: [String] = []
        if let p = pose { parts.append("Pose: \(p)") }
        if let v = view { parts.append("View: \(v)") }
        if let f = focus { parts.append("Focus: \(f)") }
        if let f = framing { parts.append("Framing: \(f)") }
        return parts.isEmpty ? "Pose / view: not asked for" : parts.joined(separator: " · ")
    }
}

enum PoseKind {
    case pose, view, framing, focus, front
}

/// One phrase the person may write and what it means.
struct PosePhrase {
    let phrase: String
    let kind: PoseKind
    let tag: String
    /// Focus requests: the view and framing they need.
    var view: String? = nil
    var framing: String? = nil
}

enum PosePrompt {

    static let phrases: [PosePhrase] = {
        var list: [PosePhrase] = []
        func add(_ words: [String], _ kind: PoseKind, _ tag: String, view: String? = nil, framing: String? = nil) {
            for w in words { list.append(PosePhrase(phrase: w, kind: kind, tag: tag, view: view, framing: framing)) }
        }
        // Poses
        add(["on all fours", "all fours", "on your hands and knees", "hands and knees", "doggystyle", "doggy style",
             "على اربع", "على أربع", "على ركبك ويدينك"], .pose, "on all fours")
        add(["bent over", "bend over", "bending over", "انحني", "منحنية", "انحنائة"], .pose, "bent over")
        add(["kneeling", "kneel", "on your knees", "on her knees", "اركعي", "راكعة", "على ركبك", "على ركبتيك"], .pose, "kneeling")
        add(["squatting", "squat", "قرفصي", "مقرفصة"], .pose, "squatting")
        add(["lying on your back", "lie on your back", "lay on your back", "laying on your back", "on your back",
             "على ظهرك", "استلقي على ظهرك", "انسدحي على ظهرك"], .pose, "lying on back")
        add(["lying on your stomach", "lie on your stomach", "lay on your stomach", "on your stomach", "on your belly",
             "lying face down", "face down", "على بطنك", "انبطحي", "منبطحة"], .pose, "lying on stomach")
        add(["lying on your side", "lie on your side", "على جنبك"], .pose, "lying on side")
        add(["lying down", "lie down", "lay down", "laying down", "lying in bed", "استلقي", "انسدحي", "منسدحة", "مستلقية"],
            .pose, "lying down")
        add(["sitting", "sit down", "sit on", "seated", "اجلسي", "جالسة", "اقعدي", "قاعدة"], .pose, "sitting")
        add(["standing", "stand up", "وقفي", "واقفة", "قومي"], .pose, "standing")
        add(["legs crossed", "cross your legs", "crossed legs", "رجل على رجل", "حطي رجل على رجل"], .pose, "crossed legs")
        add(["spread your legs", "legs spread", "spread legs", "open your legs", "legs open", "افتحي رجولك",
             "افتحي رجلينك", "باعدي رجولك", "باعدي رجلينك"], .pose, "spread legs")
        add(["arms up", "hands up", "raise your arms", "arms raised", "hands above your head", "ارفعي يدينك",
             "ارفعي ايديك", "ارفعي يديك"], .pose, "arms up")
        add(["arch your back", "arching your back", "arched back", "قوسي ظهرك"], .pose, "arched back")
        add(["lean forward", "leaning forward", "ميلي لقدام"], .pose, "leaning forward")
        add(["stretching", "stretch"], .pose, "stretching")
        // Camera view ("selfie" first, so the Arabic "سيلفي" is never read as "لفي")
        add(["selfie", "سيلفي"], .view, "selfie")
        add(["from behind", "from the back", "from back", "turn around", "turn your back", "back view", "rear view",
             "facing away", "من ورا", "من وراء", "من الخلف", "لفي", "لفّي", "اعطيني ظهرك", "عطيني ظهرك"], .view, "from behind")
        add(["from the side", "from side", "side view", "profile view", "turn sideways", "sideways",
             "من الجنب", "من الجانب"], .view, "from side")
        add(["from above", "from the top", "top view", "high angle", "overhead", "من فوق"], .view, "from above")
        add(["from below", "from the bottom", "from under", "low angle", "من تحت"], .view, "from below")
        add(["pov", "point of view", "first person"], .view, "pov")
        add(["mirror selfie", "in the mirror", "mirror pic", "بالمراية", "بالمرايه", "في المراية", "في المرايه"], .view, "mirror selfie")
        add(["from the front", "front view", "face the camera", "facing the camera", "look at me", "look at the camera",
             "turn back around", "show me your face", "your face", "من قدام", "من الأمام", "من الامام", "وجهك",
             "شوفي الكاميرا"], .front, "front")
        // Framing
        add(["full body", "whole body", "head to toe", "head to toes", "جسمك كامل", "كامل جسمك", "جسمك كله"], .framing, "full body")
        add(["upper body", "waist up", "من الخصر وفوق"], .framing, "upper body")
        add(["lower body", "waist down", "من الخصر وتحت"], .framing, "lower body")
        add(["close-up", "close up", "closeup", "closer", "zoom in", "zoom", "قربي", "عن قرب", "زوم"], .framing, "close-up")
        // Body-part focus (only when the person asks to see it)
        add(["your butt", "your ass", "your booty", "your bum", "your behind", "طيزك", "مؤخرتك", "طيز"], .focus, "ass focus",
            view: "from behind", framing: "lower body")
        add(["your back", "ظهرك"], .focus, "back focus", view: "from behind", framing: "upper body")
        add(["your legs", "your thighs", "رجولك", "رجلينك", "سيقانك", "فخوذك", "فخذك"], .focus, "legs focus", framing: "lower body")
        add(["your feet", "your foot", "your toes", "قدميك", "اقدامك", "أقدامك", "رجليك"], .focus, "feet focus", framing: "lower body")
        add(["your chest", "your tits", "your boobs", "your breasts", "your titties", "صدرك", "بزازك", "نهودك"], .focus,
            "breast focus", framing: "upper body")
        add(["your belly", "your stomach", "your abs", "your tummy", "بطنك"], .focus, "midriff focus", framing: "upper body")
        add(["your hips", "خصرك", "وراكك"], .focus, "hips focus", framing: "lower body")
        add(["your pussy", "كسك"], .focus, "pussy focus", framing: "lower body")
        // Longest first, so "lie on your back" wins over "your back".
        return list.sorted { $0.phrase.count > $1.phrase.count }
    }()

    static let seeWords: [String] = PromptBuilder.seeWords + [
        "close", "zoom", "focus", "closer", "قربي", "زوم", "ابي اشوف", "ابغى اشوف"
    ]

    /// Changes the pose / view from one message the person wrote.
    static func apply(message: String, to state: PoseState) -> PoseState {
        var o = state
        let sentences: [String] = message.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n؟"))
        for sentence in sentences {
            var text = " " + sentence.trimmingCharacters(in: .whitespaces) + " "
            guard text.trimmingCharacters(in: .whitespaces).isEmpty == false else { continue }
            let wantsToSee: Bool = seeWords.contains { PromptBuilder.containsPhrase(text, $0) }
            var setView = false
            var setFraming = false
            var setFocus = false
            for p in phrases where PromptBuilder.containsPhrase(text, p.phrase) {
                if p.kind == .focus && !wantsToSee { continue }
                switch p.kind {
                case .pose:
                    o.pose = p.tag
                case .view:
                    o.view = p.tag
                    setView = true
                case .framing:
                    o.framing = p.tag
                    setFraming = true
                case .front:
                    o.view = nil
                    o.focus = nil
                    if o.framing == "lower body" { o.framing = nil }
                    setView = true
                case .focus:
                    o.focus = p.tag
                    setFocus = true
                    if !setView { o.view = p.view }
                    if !setFraming { o.framing = p.framing }
                }
                text = text.replacingOccurrences(of: p.phrase, with: String(repeating: " ", count: p.phrase.count))
            }
            // A new camera view without a body part asked for ends the old focus.
            if setView && !setFocus && o.view != "from behind" { o.focus = nil }
        }
        return o
    }

    /// Replays a chat's messages: the pose now, and the pose of the last picture before it.
    static func history(_ entries: [ChatEntry]) -> (now: PoseState, lastPicture: PoseState?) {
        var o = PoseState()
        var last: PoseState? = nil
        for e in entries {
            switch e.role {
            case .user:
                o = apply(message: e.text, to: o)
            case .assistant:
                if e.scenePrompt != nil { last = o }
            }
        }
        return (o, last)
    }

    /// Scene words that show the face (dropped when the face isn't the point).
    static let faceWords: [String] = [
        "looking at the camera", "looking at camera", "looking at viewer", "looking at the viewer", "facing the camera",
        "facing camera", "facing viewer", "face close-up", "close-up of her face", "close up of her face", "portrait",
        "headshot", "smiling at the camera", "eye contact", "selfie"
    ]

    /// Pose words in the chat model's scene that would fight the asked pose.
    static let scenePoseWords: [String] = ["standing", "sitting", "seated", "lying", "laying", "kneeling", "squatting",
                                           "leaning", "posing", "reclining"]

    /// The scene's pieces with clashing view / pose words taken out.
    static func clean(rest: [String], pose: PoseState) -> [String] {
        var out: [String] = rest
        if pose.hidesFace || (pose.view != nil && pose.view != "mirror selfie" && pose.view != "selfie") {
            // Take the face / selfie words out but keep the rest ("in her bedroom").
            var words: [String] = faceWords
            if pose.framing != "close-up" { words.append(contentsOf: ["close-up", "close up", "closeup"]) }
            out = out.compactMap { (piece: String) -> String? in
                var p = piece
                for w in words {
                    let pattern = "(?i)(?<![a-z])" + NSRegularExpression.escapedPattern(for: w) + "(?![a-z])"
                    p = p.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
                }
                p = p.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                let meaningful = p.split(separator: " ").filter { (w: Substring) -> Bool in
                    !["a", "an", "the", "her", "in", "on", "at", "with", "and", "of"].contains(w.lowercased())
                }
                return meaningful.isEmpty ? nil : p
            }
        }
        if pose.pose != nil {
            out = out.compactMap { (piece: String) -> String? in
                var p = piece
                for w in scenePoseWords {
                    p = p.replacingOccurrences(of: "(?i)\\b" + w + "( down| up)?\\b", with: "", options: .regularExpression)
                }
                p = p.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                return p.count >= 3 ? p : nil
            }
        }
        return out
    }

    /// Negative words when she is seen from behind.
    static let behindNegative: [String] = ["face", "looking at viewer", "portrait", "close-up of face"]

    /// Told to the hidden scene step.
    static func instruction(_ pose: PoseState) -> String? {
        guard !pose.isEmpty else { return nil }
        let tags: [String] = [pose.view, pose.pose, pose.focus, pose.framing].compactMap { $0 }
        var text = "Pose and camera: " + tags.joined(separator: ", ") + "."
        if pose.hidesFace { text += " Her face is not the focus." }
        return text
    }
}
