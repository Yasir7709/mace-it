import Foundation

/// The Prompt helper: the connected chat model (Cloud GPU or PC) turns the person's words
/// into ONE positive prompt for the selected model. Nothing else: no negative, settings,
/// explanations, quotes, lists or headings.
enum PromptRewriter {
    enum Family: String {
        case tags, realistic, natural, video

        var label: String {
            switch self {
            case .tags: return "Danbooru tags (Illustrious / Pony / anime)"
            case .realistic: return "realistic SDXL"
            case .natural: return "natural sentences (Qwen / Z-Image / Krea)"
            case .video: return "LTX video"
            }
        }
    }

    /// The format for the selected model (server model, else the phone model).
    @MainActor
    static func family(models: ModelStore) -> Family {
        let pc = PCLink.shared
        if pc.isActive {
            if pc.usesNonSDXLModel { return .natural }
            let m = pc.effectiveModel ?? ""
            if ServerImageSettings.isRealistic(m) { return .realistic }
            return .tags
        }
        guard let model = models.selectedModel else { return .tags }
        let name = model.name + " " + model.displayName
        if ServerImageSettings.isRealistic(name) { return .realistic }
        if model.looksAnime || ServerImageSettings.isIllustrious(name) { return .tags }
        return model.isSDXL ? .realistic : .tags
    }

    static func rules(_ f: Family, character: Bool) -> String {
        var r = """
        Rewrite the user's words into ONE positive prompt for an image model. Answer with the prompt only: \
        no negative prompt, no settings, no explanations, no quotes, no lists, no headings. Keep the user's meaning \
        and every explicit detail; don't tone anything down; don't add new ideas, people or clothing the user didn't \
        ask for. Everyone is an adult.
        """
        switch f {
        case .tags:
            r += " Format: short Danbooru-style tags separated by commas, most important first."
        case .realistic:
            r += " Format: one or two clear sentences plus a few key tags; body parts, positions and actions named plainly and literally; the camera angle (pov, from behind, close-up). If the act involves the viewer, include \"pov, 1boy\" and the body part."
        case .natural:
            r += " Format: one or two natural sentences."
        case .video:
            r += " Format: 3 to 6 sentences in order: each movement step by step, spoken words as a quote with how they are said, the camera, then the sounds."
        }
        if character {
            r += " A character is selected: don't describe her appearance (the app adds it); describe only the action, pose, place and camera."
        }
        let extraRules: String = RulesStore.shared.text("imagine.enhancerRules").trimmingCharacters(in: .whitespacesAndNewlines)
        if !extraRules.isEmpty { r += "\n" + extraRules }
        return r
    }

    /// The chat server to use: the Cloud GPU's (Ollama), else My PC (LM Studio).
    @MainActor
    private static func server() -> (url: URL, key: String?, model: String)? {
        if let s = VideoPromptWriter.server() { return (s.root, s.key, s.model) }
        let chat = PCChat.shared
        guard let base = chat.baseURL, let m = chat.pcModel(for: .helper) ?? chat.pcModel(for: .assistant) ?? chat.effectiveModel else {
            return nil
        }
        return (base, chat.apiKey, m)
    }

    /// One rewritten positive prompt, or nil (no chat model reachable).
    @MainActor
    static func rewrite(_ text: String, family f: Family, character: Bool) async -> String? {
        // Nothing goes to the chat model while a video is queued or running; one request at a time.
        await VideoController.shared.waitIfBusy()
        return await OllamaGate.shared.run { () async -> String? in
            await OllamaGate.shared.withRetry { () async -> String? in
                await rewriteRaw(text, family: f, character: character)
            }
        }
    }

    @MainActor
    private static func rewriteRaw(_ text: String, family f: Family, character: Bool) async -> String? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let srv = server() else { return nil }
        let body: [String: Any] = ["model": srv.model, "stream": false, "max_tokens": 400, "temperature": 0.5,
                                   "reasoning_effort": "none", "options": ["num_gpu": 999],
                                   "messages": [["role": "system", "content": rules(f, character: character)],
                                                ["role": "user", "content": words]]]
        var request = URLRequest(url: srv.url.appendingPathComponent("v1/chat/completions"), timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = srv.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = await OllamaGate.shared.fetch(request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let message = (obj["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let raw = message["content"] as? String else { return nil }
        return clean(ChatPrompts.stripThinking(raw))
    }

    /// Only the prompt: no "Prompt:" label, quotes, headings or list marks.
    static func clean(_ raw: String) -> String? {
        var lines: [String] = raw.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { (l: String) -> Bool in !l.isEmpty && !l.hasPrefix("#") && !l.lowercased().hasPrefix("negative") }
        lines = lines.map { (l: String) -> String in
            var x = l
            for prefix in ["positive prompt:", "prompt:", "positive:", "- ", "* "] where x.lowercased().hasPrefix(prefix) {
                x = String(x.dropFirst(prefix.count))
            }
            return x.trimmingCharacters(in: CharacterSet(charactersIn: " \"“”'`"))
        }
        let text = lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
