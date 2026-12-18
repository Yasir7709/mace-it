import Foundation

/// The smart character writer ("Generate random character" and "Randomize"): the Cloud GPU's
/// chat model (else My PC's) invents the whole character as JSON, temperature 1.0, thinking
/// off. A random surprise starter (only for what the person left empty), the last 30
/// characters to avoid, the person's Idea, and optional web ideas make each one different.
/// Everything the person typed is kept.
enum CharacterWriter {
    static let regions: [String] = ["Brazil", "South Korea", "Nigeria", "Sweden", "Mexico", "Japan", "Lebanon", "India",
                                    "Ukraine", "Colombia", "Philippines", "Morocco", "Italy", "Vietnam", "Ghana", "Argentina",
                                    "Iran", "Thailand", "Ireland", "Ethiopia", "Puerto Rico", "Turkey", "Poland", "Kenya",
                                    "Cuba", "Indonesia", "France", "Egypt", "Australia", "Peru", "Greece", "Jamaica"]
    static let aesthetics: [String] = ["Y2K", "old money", "streetwear", "coquette", "gothic", "soft girl", "clean girl",
                                       "boho", "grunge", "glam rock", "office siren", "athleisure", "90s supermodel",
                                       "cyberpunk", "cottagecore", "baddie", "dark academia", "beach resort", "e-girl",
                                       "minimalist chic", "festival", "vintage pin-up"]
    static let hairColors: [String] = ["jet black", "platinum blonde", "copper red", "chocolate brown", "honey blonde",
                                       "ash brown", "pastel pink", "burgundy", "silver", "dark auburn", "caramel balayage",
                                       "blue-black", "strawberry blonde"]
    static let archetypes: [String] = ["playful tease", "confident boss", "shy but curious", "adventurous wild child",
                                       "sweet romantic", "sarcastic and witty", "calm and mysterious", "bubbly extrovert",
                                       "intellectual nerd", "rebellious free spirit", "caring nurturer", "spoiled princess"]
    static let vibes: [String] = ["Baddie", "Cute & flirty", "Elegant", "Girl next door", "Alt/Goth", "Fitness", "Office", "Rich girl"]

    struct Result {
        var character: ChatCharacter
        var webUsed: Bool
        var starter: String
        /// The edited randomizer prompt gave no usable answer: the original was used.
        var customFailed: Bool = false
    }

    /// The chat server (Cloud GPU Ollama, else My PC LM Studio).
    @MainActor
    private static func server() -> (url: URL, key: String?, model: String)? {
        if let s = VideoPromptWriter.server() { return (s.root, s.key, s.model) }
        let chat = PCChat.shared
        guard let base = chat.baseURL, let m = chat.pcModel(for: .character) ?? chat.effectiveModel else { return nil }
        return (base, chat.apiKey, m)
    }

    @MainActor
    static var available: Bool { server() != nil }

    // MARK: Writing

    /// `keep` = Randomize (keep what was typed, complete the rest); false = fully random.
    @MainActor
    static func write(_ base: ChatCharacter, idea: String, keep: Bool) async -> Result? {
        // Writing the character is chat-model work: it waits while a video is running.
        await VideoController.shared.waitIfBusy()
        guard let srv = server() else { return nil }
        let typedName = keep ? base.name.trimmingCharacters(in: .whitespaces) : ""
        let typedLook = keep ? base.appearance.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let typedPersonality = keep ? base.personality.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let starter: String = makeStarter(hasLook: !typedLook.isEmpty, hasPersonality: !typedPersonality.isEmpty,
                                          hasIdea: !idea.trimmingCharacters(in: .whitespaces).isEmpty)
        let web: [String]? = await WebIdeas.search(webQueries(idea: idea, starter: starter, style: base.style))
        let user: String = userMessage(base, typedName: typedName, typedLook: typedLook, typedPersonality: typedPersonality,
                                       idea: idea, starter: starter, web: web)
        // An edited prompt that gives no usable JSON: the built-in prompt for the next tries.
        let custom: Bool = RulesStore.shared.isEdited("chat.randomizerPrompt")
        var builtIn = false
        var failed = false
        for attempt in 0..<(custom ? 3 : 2) {
            let system: String = systemRules(base.style, male: base.isMale, builtIn: builtIn) + CharacterWriter.extraRules
            let json: [String: Any]? = await ask(srv, system: system, user: user + (attempt > 0 ? "\nThe last answer was too short or missing fields: write every field in full." : ""))
            let merged: ChatCharacter? = json.flatMap { (j: [String: Any]) -> ChatCharacter? in
                merge(j, into: base, typedName: typedName, typedLook: typedLook, typedPersonality: typedPersonality)
            }
            if custom && !builtIn && merged == nil {
                builtIn = true
                failed = true
                continue
            }
            if let c = merged, good(c) || attempt >= (custom ? 2 : 1) {
                var out = c
                out.webIdeasUsed = web != nil
                remember(out)
                return Result(character: out, webUsed: web != nil, starter: starter, customFailed: failed)
            }
        }
        return nil
    }

    static func systemRules(_ style: CharacterStyle, male: Bool, builtIn: Bool = false) -> String {
        // The whole prompt is a template (fully editable in app fix).
        var values: [String: String] = [:]
        values["who"] = male ? "a man" : "a woman"
        values["male_note"] = male ? "For men: handsome, grooming, style, physique." : ""
        values["style"] = style == .anime ? "ANIME — the look as short Danbooru-style tags (1girl/1boy, hair, eyes, outfit…)" : "REALISTIC — the look as a photo-style description in English"
        return PromptTemplates.render(PromptTemplates.template("chat.randomizerPrompt", builtIn: builtIn), values, paragraphs: false)
    }

    static func userMessage(_ base: ChatCharacter, typedName: String, typedLook: String, typedPersonality: String,
                            idea: String, starter: String, web: [String]?) -> String {
        var u: [String] = []
        u.append("Gender: " + (base.isMale ? "male" : "female") + ". Style: " + base.style.title + ".")
        if !typedName.isEmpty { u.append("The name is \"\(typedName)\" (keep it exactly).") }
        switch base.ageMode {
        case .number: u.append("Age: exactly \(base.age).")
        case .auto: u.append("Age: any age from 7 to 38.")
        case .off: u.append("Don't write any age number" + (typedLook.isEmpty ? "." : " unless the user's appearance text has one."))
        }
        if !typedLook.isEmpty {
            u.append("The user's appearance text — keep EVERY detail exactly as written, never change or contradict it, and add more around it (face, makeup, hair, body, outfit details, accessories, signature look): \"\(typedLook)\"")
        }
        if !typedPersonality.isEmpty {
            u.append("The user's personality text — keep it and expand it into a full personality and texting style: \"\(typedPersonality)\"")
        }
        let i = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        if !i.isEmpty { u.append("Build the whole character around this idea: \(i)") }
        if !starter.isEmpty { u.append("Surprise starter (build on it or go beyond it): " + starter) }
        let recent: [String] = recentSummaries()
        if !recent.isEmpty { u.append("Make someone clearly different from these recent characters:\n" + recent.joined(separator: "\n")) }
        if let w = web { u.append("Fresh inspiration from the web (use loosely):\n" + w.joined(separator: "\n")) }
        return u.joined(separator: "\n")
    }

    /// A region, an aesthetic, a hair color and an archetype — only for what was left empty.
    static func makeStarter(hasLook: Bool, hasPersonality: Bool, hasIdea: Bool) -> String {
        var parts: [String] = []
        if !hasLook {
            parts.append("from " + (regions.randomElement() ?? "Brazil"))
            parts.append((aesthetics.randomElement() ?? "Y2K") + " aesthetic")
            parts.append((hairColors.randomElement() ?? "copper red") + " hair")
        }
        if !hasPersonality { parts.append((archetypes.randomElement() ?? "playful tease") + " personality") }
        if hasIdea && parts.count > 2 { parts.removeFirst() }
        return parts.joined(separator: ", ")
    }

    static func webQueries(idea: String, starter: String, style: CharacterStyle) -> [String] {
        let i = idea.trimmingCharacters(in: .whitespaces)
        let theme: String = i.isEmpty ? starter : i
        guard !theme.isEmpty else { return [] }
        return [theme + " fashion trend 2026", theme + (style == .anime ? " anime character design" : " makeup style")]
    }

    // MARK: Request

    @MainActor
    private static func ask(_ srv: (url: URL, key: String?, model: String), system: String, user: String) async -> [String: Any]? {
        await OllamaGate.shared.run { () async -> [String: Any]? in
            await OllamaGate.shared.withRetry { () async -> [String: Any]? in
                await askRaw(srv, system: system, user: user)
            }
        }
    }

    @MainActor
    private static func askRaw(_ srv: (url: URL, key: String?, model: String), system: String, user: String) async -> [String: Any]? {
        let body: [String: Any] = ["model": srv.model, "stream": false, "max_tokens": 1400, "temperature": 1.0,
                                   "reasoning_effort": "none", "options": ["num_gpu": 999], "think": false,
                                   "response_format": ["type": "json_object"],
                                   "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        var request = URLRequest(url: srv.url.appendingPathComponent("v1/chat/completions"), timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = srv.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = await OllamaGate.shared.fetch(request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let message = (obj["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let text = message["content"] as? String else { return nil }
        let t = ChatPrompts.stripThinking(text)
        guard let open = t.firstIndex(of: "{"), let close = t.lastIndex(of: "}"), open < close,
              let d = String(t[open...close]).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    // MARK: Merging (what was typed always wins)

    private static func str(_ any: Any?) -> String {
        if let s = any as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let a = any as? [String] { return a.joined(separator: ", ") }
        return ""
    }

    static func merge(_ j: [String: Any], into base: ChatCharacter, typedName: String, typedLook: String,
                      typedPersonality: String) -> ChatCharacter? {
        var c = base
        let name = str(j["name"])
        c.name = typedName.isEmpty ? (name.isEmpty ? base.name : name) : typedName
        if typedName.isEmpty, let g = j["gender"] as? String { c.gender = g.lowercased().hasPrefix("m") ? "male" : "female" }
        var look = str(j["appearance"])
        if !typedLook.isEmpty && !look.lowercased().contains(typedLook.lowercased()) {
            look = typedLook + (look.isEmpty ? "" : ", " + look)
        }
        guard !look.isEmpty else { return nil }
        c.appearance = look
        var personality = str(j["personality"])
        if !typedPersonality.isEmpty && !personality.lowercased().contains(typedPersonality.lowercased()) {
            personality = typedPersonality + (personality.isEmpty ? "" : " " + personality)
        }
        c.personality = personality.isEmpty ? base.personality : personality
        let greeting = str(j["greeting"])
        if !greeting.isEmpty { c.greeting = greeting }
        c.ethnicity = str(j["ethnicity"]).isEmpty ? str(j["country"]) : str(j["ethnicity"])
        c.favoritePlaces = str(j["favorite_places"])
        let job = str(j["job"])
        let hobbies = str(j["hobbies"])
        c.job = job.isEmpty ? nil : job
        let background = str(j["background"])
        if !background.isEmpty || !hobbies.isEmpty {
            c.personality += (c.personality.isEmpty ? "" : "\n") + [job.isEmpty ? "" : "Job: " + job,
                                                                     hobbies.isEmpty ? "" : "Hobbies: " + hobbies,
                                                                     background].filter { !$0.isEmpty }.joined(separator: ". ")
        }
        switch base.ageMode {
        case .number: break
        case .auto: c.age = Int.random(in: ChatCharacter.minimumAge...38)
        case .off: break
        }
        c.age = max(ChatCharacter.minimumAge, c.age)
        if ChatPrompts.mentionsMinor(c.appearance) || ChatPrompts.mentionsMinor(c.personality) { return nil }
        return c
    }

    /// Missing fields or a generic look (under 40 words) → one automatic retry.
    static func good(_ c: ChatCharacter) -> Bool {
        let words = c.appearance.split(whereSeparator: { $0 == " " || $0 == "," }).count
        return !c.name.isEmpty && words >= 40 && c.personality.count > 40
    }

    // MARK: No repeats

    private static let recentKey = "characters.recentSummaries"

    static func recentSummaries() -> [String] {
        UserDefaults.standard.stringArray(forKey: recentKey) ?? []
    }

    static func remember(_ c: ChatCharacter) {
        let look = c.appearance.split(separator: " ").prefix(14).joined(separator: " ")
        let summary = [c.name, c.ethnicity ?? "", c.style.title, c.job ?? "", look].filter { !$0.isEmpty }.joined(separator: " · ")
        var list = recentSummaries()
        list.append(summary)
        UserDefaults.standard.set(Array(list.suffix(30)), forKey: recentKey)
    }
}

extension CharacterWriter {
    /// App fix: extra rules for the character randomizer.
    static var extraRules: String {
        let t = RulesStore.shared.text("chat.randomizerRules").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "" : "\n" + t
    }
}
