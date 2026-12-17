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
    case pose, view, framing, focus, front, portrait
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
             "turn back around", "من قدام", "من الأمام", "من الامام", "شوفي الكاميرا"], .front, "front")
        // Face → close-up portrait
        add(["your face", "my face", "your smile", "my smile", "your eyes", "my eyes", "your lips", "وجهك", "وجهي",
             "ابتسامتك", "عيونك", "عيونج", "شفايفك"], .portrait, "portrait", view: "facing viewer", framing: "close-up portrait")
        // Framing
        add(["full body", "whole body", "head to toe", "head to toes", "جسمك كامل", "كامل جسمك", "جسمك كله"], .framing, "full body")
        add(["upper body", "waist up", "من الخصر وفوق"], .framing, "upper body")
        add(["lower body", "waist down", "من الخصر وتحت"], .framing, "lower body")
        add(["close-up", "close up", "closeup", "closer", "zoom in", "zoom", "قربي", "عن قرب", "زوم"], .framing, "close-up")
        // Her own words ("lying on my back") for reading her last reply.
        add(["lying on my back", "on my back", "على ظهري"], .pose, "lying on back")
        add(["lying on my stomach", "on my stomach", "on my belly", "على بطني"], .pose, "lying on stomach")
        add(["on my knees", "على ركبي"], .pose, "kneeling")
        // Body-part focus: any mention counts ("tits", "my chest"), and it replaces the old
        // view: chest → front, upper body; butt / back → from behind; legs → full body;
        // feet → lower body.
        add(["your butt", "your ass", "your booty", "your bum", "your behind", "my butt", "my ass", "my booty",
             "butt", "ass", "booty", "طيزك", "مؤخرتك", "طيز", "طيزي", "مؤخرتي"], .focus, "ass focus",
            view: "from behind", framing: "lower body")
        add(["your back", "my back", "ظهرك", "ظهري"], .focus, "back focus", view: "from behind", framing: "upper body")
        add(["your legs", "your thighs", "my legs", "my thighs", "legs", "thighs", "رجولك", "رجلينك", "سيقانك", "فخوذك",
             "فخذك", "رجولي", "فخوذي"], .focus, "legs focus", framing: "full body")
        add(["your feet", "your foot", "your toes", "my feet", "my toes", "feet", "toes", "قدميك", "اقدامك", "أقدامك",
             "رجليك", "قدمي", "اقدامي"], .focus, "feet focus", framing: "lower body")
        add(["your chest", "your tits", "your boobs", "your breasts", "your titties", "my chest", "my tits", "my boobs",
             "my breasts", "tits", "boobs", "boobies", "breasts", "titties", "chest", "nipples", "cleavage",
             "صدرك", "بزازك", "نهودك", "صدري", "بزازي", "نهودي", "بزاز"], .focus,
            "breast focus", view: "facing viewer", framing: "upper body")
        add(["your belly", "your stomach", "your tummy", "my belly", "my tummy", "بطنك", "بطني"], .focus,
            "midriff focus", framing: "upper body")
        add(["your hips", "my hips", "خصرك", "وراكك", "خصري"], .focus, "hips focus", framing: "lower body")
        add(["your pussy", "my pussy", "pussy", "كسك", "كسي"], .focus, "pussy focus", framing: "lower body")
        // Men (and anyone): abs, pecs, arms.
        add(["your abs", "my abs", "abs", "six pack", "six-pack", "your pecs", "my pecs", "pecs", "your muscles", "my muscles",
             "عضلاتك", "بطنك المشدود"], .focus, "abs focus", view: "facing viewer", framing: "upper body")
        add(["your arms", "your biceps", "my arms", "biceps", "ذراعك", "ذراعيك"], .focus, "arms focus", framing: "upper body")
        // Longest first, so "lie on your back" wins over "your back".
        return list.sorted { $0.phrase.count > $1.phrase.count }
    }()

    static let seeWords: [String] = PromptBuilder.seeWords + [
        "close", "zoom", "focus", "closer", "قربي", "زوم", "ابي اشوف", "ابغى اشوف"
    ]

    /// "same pose", "like before": keep the old pose / view even with a new body part.
    static let sameWords: [String] = ["same pose", "same position", "like before", "same as before", "same angle",
                                      "same view", "نفس الوضعية", "نفس الوضع", "نفس الشي", "زي قبل", "مثل قبل"]

    /// True when the text says anything about pose, view, framing or a body part.
    static func mentions(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        if sameWords.contains(where: { PromptBuilder.containsPhrase(t, $0) }) { return true }
        return phrases.contains { PromptBuilder.containsPhrase(t, $0.phrase) }
    }

    /// Changes the pose / view from one message (the person's, or her last reply).
    static func apply(message: String, to state: PoseState) -> PoseState {
        var o = state
        let keepSame: Bool = sameWords.contains { PromptBuilder.containsPhrase(" " + message.lowercased() + " ", $0) }
        let sentences: [String] = message.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: ".!?\n؟"))
        for sentence in sentences {
            var text = " " + sentence.trimmingCharacters(in: .whitespaces) + " "
            guard text.trimmingCharacters(in: .whitespaces).isEmpty == false else { continue }
            var setView = false
            var setFraming = false
            var setFocus = false
            var setPose = false
            for p in phrases where PromptBuilder.containsPhrase(text, p.phrase) {
                switch p.kind {
                case .pose:
                    o.pose = p.tag
                    setPose = true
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
                case .focus, .portrait:
                    // A new body part replaces the old pose and view (unless "same pose").
                    if !keepSame {
                        o.focus = p.kind == .focus ? p.tag : nil
                        if !setView { o.view = p.view }
                        if !setFraming { o.framing = p.framing }
                        if !setPose { o.pose = nil }
                    } else if p.kind == .focus {
                        o.focus = p.tag
                    }
                    setFocus = true
                }
                text = text.replacingOccurrences(of: p.phrase, with: String(repeating: " ", count: p.phrase.count))
            }
            // A new camera view without a body part asked for ends the old focus.
            if setView && !setFocus && o.view != "from behind" { o.focus = nil }
        }
        return o
    }

    /// Messages without any pose / view / body-part mention before it all goes back to a
    /// normal front-facing selfie.
    static var expiresAfter: Int { RulesStore.shared.int("num.pose.expiresAfter") }

    /// Replays a chat: the pose now (newest words win, old ones expire), and the pose of the
    /// last picture before it. When the person's last 3 messages say nothing about pose,
    /// body or outfit (e.g. just "let me see"), her last reply fills in ("my chest" →
    /// chest, front view). The person's words always win over hers.
    static func history(_ entries: [ChatEntry]) -> (now: PoseState, lastPicture: PoseState?) {
        var o = PoseState()
        var last: PoseState? = nil
        var quiet = 0
        for e in entries {
            switch e.role {
            case .user:
                if mentions(e.text) {
                    o = apply(message: e.text, to: o)
                    quiet = 0
                } else {
                    quiet += 1
                }
            case .assistant:
                if e.scenePrompt != nil { last = o }
                quiet += 1
            }
            if quiet >= expiresAfter && !o.isEmpty {
                o = PoseState()
                quiet = 0
            }
        }
        if !PosePrompt.userSaidSomething(entries), let her = PosePrompt.herLastReply(entries), mentions(her) {
            o = apply(message: her, to: o)
        }
        return (o, last)
    }

    /// The person's last 3 messages mention a pose, view, body part or clothes.
    static func userSaidSomething(_ entries: [ChatEntry]) -> Bool {
        let recent: [ChatEntry] = Array(entries.filter { $0.role == .user }.suffix(3))
        return recent.contains { (e: ChatEntry) -> Bool in mentions(e.text) || PromptBuilder.mentionsOutfit(e.text) }
    }

    /// Her last reply before the newest message (only if it came after the person's
    /// previous message, so it's part of the current topic).
    static func herLastReply(_ entries: [ChatEntry]) -> String? {
        guard let i = entries.lastIndex(where: { $0.role == .assistant }) else { return nil }
        let text = entries[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Scene words that show the face (dropped when the face isn't the point).
    static let faceWords: [String] = [
        "looking at the camera", "looking at camera", "looking at viewer", "looking at the viewer", "facing the camera",
        "facing camera", "facing viewer", "face close-up", "close-up of her face", "close up of her face", "portrait",
        "headshot", "smiling at the camera", "eye contact", "selfie"
    ]

    /// Pose words in the chat model's scene that would fight the asked pose.
    static let scenePoseWordsBuiltIn: [String] = ["standing", "sitting", "seated", "lying", "laying", "kneeling", "squatting",
                                           "leaning", "posing", "reclining"]

    /// The scene's pieces with clashing view / pose words taken out.
    static func clean(rest: [String], pose: PoseState) -> [String] {
        var out: [String] = rest
        if pose.hidesFace || (pose.view != nil && !["mirror selfie", "selfie", "facing viewer"].contains(pose.view ?? "")) {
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
    static let behindNegativeBuiltIn: [String] = ["face", "looking at viewer", "portrait", "close-up of face"]

    /// Told to the hidden scene step.
    static func instruction(_ pose: PoseState) -> String? {
        guard !pose.isEmpty else { return nil }
        let tags: [String] = [pose.view, pose.pose, pose.focus, pose.framing].compactMap { $0 }
        var text = "Pose and camera: " + tags.joined(separator: ", ") + "."
        if pose.hidesFace { text += " The face is not the focus." }
        return text
    }
}

extension PosePrompt {
    /// Editable in Settings › Advanced › app fix (list.PosePrompt.scenePoseWords).
    static var scenePoseWords: [String] { RulesStore.shared.list("list.PosePrompt.scenePoseWords") }
}

extension PosePrompt {
    /// Editable in Settings › Advanced › app fix (list.PosePrompt.behindNegative).
    static var behindNegative: [String] { RulesStore.shared.list("list.PosePrompt.behindNegative") }
}
