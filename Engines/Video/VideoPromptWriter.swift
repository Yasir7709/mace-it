import Foundation
import UIKit

/// The Cloud GPU's chat model (Ollama, vision) writes LTX video prompts: 3–6 plain
/// sentences in order (first, next, how it ends), body and clothing literally, the camera,
/// then the sounds. LTX ignores short commands like "get naked".
enum VideoPromptWriter {
    static let format = """
    Write a video prompt for an image-to-video model as 3 to 6 plain English sentences, in order: \
    what she does first, what happens next, and how it ends. Describe the body, pose and clothing explicitly \
    and literally, and any change to them step by step. Then one sentence for the camera (static shot, slow \
    push-in, handheld…). Then one sentence for the sounds (her voice and what she says, laughter, breathing, \
    fabric, the background). Natural sentences only: no tags, no weights, no lists, no quotes around the text. \
    Everyone is an adult. Answer with the prompt only.
    """

    /// The chat server of the active Cloud GPU (Ollama, OpenAI-compatible), and its model.
    @MainActor
    static func server() -> (root: URL, key: String?, model: String)? {
        guard let s = PCLink.shared.activeServer, let root = s.chatRoot,
              let model = PCChat.shared.chatModel(onServer: s.id) else { return nil }
        return (root, s.apiKey, model)
    }

    /// Writes the prompt (nil = no chat model reachable). `idea` = the person's short idea;
    /// `previous` = the video prompt being continued (Extend).
    @MainActor
    static func write(image: CGImage?, idea: String, character: ChatCharacter?, history: [String],
                      previous: String?) async -> String? {
        // Nothing goes to Ollama while a video is queued or running; then one request at a
        // time with the chat model fully on the GPU (one retry after freeing ComfyUI).
        await VideoController.shared.waitIfBusy()
        return await OllamaGate.shared.run { () async -> String? in
            if let r = await writeRaw(image: image, idea: idea, character: character, history: history, previous: previous) { return r }
            await OllamaGate.shared.freeComfy()
            return await writeRaw(image: image, idea: idea, character: character, history: history, previous: previous)
        }
    }

    @MainActor
    private static func writeRaw(image: CGImage?, idea: String, character: ChatCharacter?, history: [String],
                                 previous: String?) async -> String? {
        guard let srv = server() else { return nil }
        var user: String = ""
        if let c = character, !c.isAssistantChat {
            user += "The woman in the picture is \(c.name). Personality: \(c.personality)\n"
            if !c.appearance.isEmpty { user += "Look: \(c.appearance)\n" }
        }
        if !history.isEmpty { user += "Last chat messages:\n" + history.joined(separator: "\n") + "\n" }
        if let p = previous, !p.isEmpty {
            user += "The picture is the last frame of a video made with this prompt: \"\(p)\". Continue naturally from it.\n"
        }
        if idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            user += "Write a natural continuation of what the picture shows (pose, clothes, place, expression) with fitting movement, camera and sounds."
        } else {
            user += "Turn this idea into the prompt: \(idea)"
        }
        let dataURL: String? = image.flatMap { (img: CGImage) -> String? in
            let ui = UIImage(cgImage: img)
            guard let d = ui.jpegData(compressionQuality: 0.85) else { return nil }
            return "data:image/jpeg;base64," + d.base64EncodedString()
        }
        var content: [[String: Any]] = [["type": "text", "text": user]]
        if let u = dataURL { content.append(["type": "image_url", "image_url": ["url": u]]) }
        let body: [String: Any] = ["model": srv.model, "stream": false, "max_tokens": 500, "temperature": 0.7,
                                   "reasoning_effort": "none", "options": ["num_gpu": 999],
                                   "messages": [["role": "system", "content": format], ["role": "user", "content": content]]]
        var request = URLRequest(url: srv.root.appendingPathComponent("v1/chat/completions"), timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = srv.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = message["content"] as? String else { return nil }
        let clean = ChatPrompts.stripThinking(text).trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        return clean.isEmpty ? nil : clean
    }

    /// Ollama: the chat model leaves (keep_alive 0) or is loaded and kept (keep_alive -1).
    @MainActor
    static func setChatLoaded(_ loaded: Bool) async -> Bool {
        guard let srv = server() else { return false }
        var request = URLRequest(url: srv.root.appendingPathComponent("api/generate"), timeoutInterval: loaded ? 120 : 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = srv.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": srv.model, "keep_alive": loaded ? -1 : 0])
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}

// MARK: Rewrite + motion (Improve my video prompt, automatic strength)

extension VideoPromptWriter {
    /// Wan 2.2: the same step-by-step format without sounds; big movements very explicit.
    static let wanRules = """
    Rewrite the user's video idea for the Wan 2.2 image-to-video model, looking at the first-frame picture. \
    Write 3 to 6 plain English sentences in order. Spell out each body movement and position literally, and \
    describe big movements very explicitly (for example: turns her whole body around 180 degrees until her back \
    faces the camera). Say what she does with her hands and where she looks. Then the camera. No sounds or \
    spoken words. Keep the user's intent and every explicit detail; don't tone anything down and don't add \
    things the user didn't ask for. Everyone is an adult.
    Also judge the motion: "small" (expressions, small body moves) or "big" (turning around, changing position, \
    standing up, lying down, undressing).
    Answer ONLY with JSON: {"prompt": "…", "motion": "small" or "big"}
    """

    static let rewriteRules = """
    Rewrite the user's video idea for an image-to-video model, looking at the first-frame picture. \
    Write 3 to 6 plain English sentences in order. Spell out each body movement and position literally \
    (for example: gets down on her hands and knees on the bed, arching her back), what she does with her hands, \
    and where she looks. Then the camera. Spoken words as a quote with how she says them \
    (She whispers softly: "…"). Then the sounds. Keep the user's intent and every explicit detail; \
    don't tone anything down and don't add things the user didn't ask for. Everyone is an adult.
    Also judge the motion: "small" (expressions, talking, small body moves) or "big" (turning around, \
    changing position, standing up, lying down, undressing).
    Answer ONLY with JSON: {"prompt": "…", "motion": "small" or "big"}
    """

    /// The prompt (rewritten, or written from the picture when `idea` is empty) and the motion.
    @MainActor
    static func compose(image: CGImage?, idea: String, character: ChatCharacter?, history: [String],
                        previous: String?, engine: VideoEngine = .ltx) async -> (prompt: String, motion: String?)? {
        // Free ComfyUI → chat model fully on the GPU → write (one retry after freeing again).
        return await OllamaGate.shared.run { () async -> (prompt: String, motion: String?)? in
            if let r = await composeRaw(image: image, idea: idea, character: character, history: history,
                                        previous: previous, engine: engine) { return r }
            await OllamaGate.shared.freeComfy()
            return await composeRaw(image: image, idea: idea, character: character, history: history,
                                    previous: previous, engine: engine)
        }
    }

    @MainActor
    private static func composeRaw(image: CGImage?, idea: String, character: ChatCharacter?, history: [String],
                                   previous: String?, engine: VideoEngine) async -> (prompt: String, motion: String?)? {
        guard let srv = server() else { return nil }
        var user: String = ""
        if let c = character, !c.isAssistantChat {
            user += "The woman in the picture is \(c.name). Personality: \(c.personality)\n"
        }
        if !history.isEmpty { user += "Last chat messages:\n" + history.joined(separator: "\n") + "\n" }
        if let p = previous, !p.isEmpty {
            user += "The picture is the last frame of a video made with this prompt: \"\(p)\". Continue naturally from it.\n"
        }
        let trimmed = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        user += trimmed.isEmpty
            ? "No idea given: write a natural continuation of what the picture shows (pose, clothes, place, expression) with fitting movement, camera and sounds."
            : "The user's idea: " + trimmed
        var content: [[String: Any]] = [["type": "text", "text": user]]
        if let img = image, let d = UIImage(cgImage: img).jpegData(compressionQuality: 0.85) {
            content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + d.base64EncodedString()]])
        }
        let body: [String: Any] = ["model": srv.model, "stream": false, "max_tokens": 600, "temperature": 0.6,
                                   "reasoning_effort": "none", "options": ["num_gpu": 999],
                                   "messages": [["role": "system", "content": engine == .wan ? wanRules : rewriteRules], ["role": "user", "content": content]]]
        var request = URLRequest(url: srv.root.appendingPathComponent("v1/chat/completions"), timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = srv.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let message = (obj["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let text = message["content"] as? String else { return nil }
        return parseComposed(ChatPrompts.stripThinking(text))
    }

    /// {"prompt": "…", "motion": "big"} (or plain text when the model ignored the JSON).
    static func parseComposed(_ raw: String) -> (prompt: String, motion: String?)? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = t.firstIndex(of: "{"), let close = t.lastIndex(of: "}"), open < close {
            let json = String(t[open...close])
            if let d = json.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
               let p = obj["prompt"] as? String, !p.isEmpty {
                let m = (obj["motion"] as? String)?.lowercased()
                return (p.trimmingCharacters(in: .whitespacesAndNewlines), m == "big" || m == "small" ? m : nil)
            }
        }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”`"))
        return t.isEmpty ? nil : (t, nil)
    }
}

// MARK: Freeing the GPU before a video (Ollama)

extension VideoPromptWriter {
    /// The models Ollama has loaded (GET /api/ps); nil = not reachable.
    @MainActor
    static func loadedModels() async -> [String]? {
        guard let s = PCLink.shared.activeServer, let root = s.chatRoot else { return nil }
        var request = URLRequest(url: root.appendingPathComponent("api/ps"), timeoutInterval: 5)
        if let k = s.apiKey { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let models: [[String: Any]] = (obj["models"] as? [[String: Any]]) ?? []
        return models.compactMap { ($0["name"] as? String) ?? ($0["model"] as? String) }
    }

    /// Every model in /api/ps gets keep_alive 0; then /api/ps is read every 0.5 s until it's
    /// empty (at most 20 s). Returns the seconds it took and the models unloaded.
    @MainActor
    static func freeGPU() async -> (seconds: Double, models: [String]) {
        let started = Date()
        guard let s = PCLink.shared.activeServer, let root = s.chatRoot,
              let loaded = await loadedModels(), !loaded.isEmpty else { return (Date().timeIntervalSince(started), []) }
        for m in loaded {
            var request = URLRequest(url: root.appendingPathComponent("api/generate"), timeoutInterval: 20)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let k = s.apiKey { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": m, "keep_alive": 0])
            _ = try? await URLSession.shared.data(for: request)
        }
        while Date().timeIntervalSince(started) < 20 {
            if let now = await loadedModels(), now.isEmpty { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return (Date().timeIntervalSince(started), loaded)
    }
}
