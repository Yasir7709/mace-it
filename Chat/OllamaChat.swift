import Foundation

/// Cloud GPU chat through Ollama's native POST /api/chat (streaming NDJSON). The last line
/// ("done": true) carries load_duration, prompt_eval_count / _duration and eval_count /
/// _duration, shown in the chat Info.
extension PCChat {
    nonisolated static func nativeBody(_ r: PCChatRequest, think: Bool?) -> [String: Any] {
        var messages: [[String: Any]] = []
        let lastUser: Int? = r.turns.lastIndex { $0.role == .user }
        let firstSystem: Int? = r.turns.firstIndex { $0.role == .system }
        let noThinkAt: Int? = r.thinking ? nil : (firstSystem ?? lastUser)
        for (i, t) in r.turns.enumerated() {
            let role: String
            switch t.role {
            case .system: role = "system"
            case .user: role = "user"
            case .assistant: role = "assistant"
            }
            var text: String = t.content
            if i == noThinkAt { text += "\n\n/no_think" }
            var m: [String: Any] = ["role": role, "content": text]
            if i == lastUser {
                // Ollama wants plain base64 (no "data:" prefix).
                let photos: [String] = t.images.compactMap { (u: URL) -> String? in
                    jpegDataURL(u).map { (s: String) -> String in
                        s.replacingOccurrences(of: "data:image/jpeg;base64,", with: "")
                    }
                }
                if !photos.isEmpty { m["images"] = photos }
            }
            messages.append(m)
        }
        var body: [String: Any] = ["model": r.model, "messages": messages, "stream": true,
                                   "options": ["num_gpu": 999, "num_predict": r.maxTokens,
                                               "temperature": r.temperature, "top_p": r.topP]]
        if let t = think { body["think"] = t }
        // app fix › Chat: model name, temperature, top_p, context, reply length, keep-alive.
        DevChatOverrides.apply(&body, native: true, ollama: true)
        return body
    }

    private nonisolated static func nativeRequest(_ r: PCChatRequest, think: Bool?) -> URLRequest {
        var request = URLRequest(url: r.base.appendingPathComponent("api/chat"), timeoutInterval: r.firstTokenTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = r.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: nativeBody(r, think: think))
        return request
    }

    /// Opens the stream; a model without thinking support is asked again without "think".
    private nonisolated static func openNative(_ r: PCChatRequest) async throws -> URLSession.AsyncBytes {
        var think: Bool? = r.thinking
        for attempt in 0..<2 {
            let bytes: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (bytes, response) = try await URLSession.shared.bytes(for: nativeRequest(r, think: think))
            } catch let e as URLError where e.code == .cancelled {
                throw CancellationError()
            } catch {
                throw PCChatError.unreachable(r.serverLabel + " — " + error.localizedDescription)
            }
            let code: Int = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { throw PCChatError.unauthorized }
            if code == 200 { return bytes }
            var text = ""
            for try await line in bytes.lines { text += line; if text.count > 600 { break } }
            if attempt == 0, text.lowercased().contains("think") {
                think = nil
                continue
            }
            throw PCChatError.server("error \(code) \(text.prefix(300))")
        }
        throw PCChatError.server("the chat model didn't answer")
    }

    nonisolated static func runNative(_ r: PCChatRequest, stats: PCChatStats, yield: (String) -> Void) async throws {
        let started = Date()
        let bytes: URLSession.AsyncBytes = try await openNative(r)
        var inThinking = false
        var firstToken: Double? = nil
        var thinkStart: Date? = nil
        var thinkSeconds: Double? = nil
        var tokens = 0
        var contentTokens = 0
        var reasoningTokens = 0
        var answerText = ""
        var doneReason: String? = nil
        var final: [String: Any]? = nil
        do {
            for try await line in bytes.lines {
                if Task.isCancelled { break }
                guard let d = line.data(using: .utf8),
                      let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
                if let err = obj["error"] {
                    throw PCChatError.server(String(describing: err).prefix(300).description)
                }
                let message: [String: Any] = (obj["message"] as? [String: Any]) ?? [:]
                let reasoning: String = (message["thinking"] as? String) ?? ""
                let content: String = (message["content"] as? String) ?? ""
                if !reasoning.isEmpty {
                    if firstToken == nil { firstToken = Date().timeIntervalSince(started) }
                    if !inThinking {
                        inThinking = true
                        thinkStart = Date()
                        yield("<think>")
                    }
                    tokens += 1
                    reasoningTokens += 1
                    yield(reasoning)
                }
                if !content.isEmpty {
                    if firstToken == nil { firstToken = Date().timeIntervalSince(started) }
                    if inThinking {
                        inThinking = false
                        thinkSeconds = thinkStart.map { Date().timeIntervalSince($0) }
                        yield("</think>")
                    }
                    tokens += 1
                    contentTokens += 1
                    if answerText.count < 200_000 { answerText += content }
                    yield(content)
                }
                if (obj["done"] as? Bool) == true {
                    doneReason = obj["done_reason"] as? String
                    final = obj
                    break
                }
            }
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch let e as URLError {
            throw PCChatError.unreachable(r.serverLabel + " — " + e.localizedDescription)
        }
        let inThinkingAtEnd: Bool = inThinking
        if inThinking {
            thinkSeconds = thinkStart.map { Date().timeIntervalSince($0) }
            yield("</think>")
        }
        let ranOut: Bool = (doneReason == "length" && (inThinkingAtEnd || contentTokens == 0)) || (reasoningTokens > 0 && contentTokens == 0)
            || ChatPrompts.stripThinking(answerText).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && answerText.contains("<think>")
        let evalCount: Int? = (final?["eval_count"] as? NSNumber)?.intValue
        stats.record(firstToken: firstToken, tokens: evalCount ?? tokens, seconds: Date().timeIntervalSince(started),
                     thinking: thinkSeconds, ranOut: ranOut)
        if let f = final {
            let split: String? = await gpuSplit(r)
            stats.recordNative(timings(f, split: split, fallbackTotal: Date().timeIntervalSince(started)))
        }
    }

    /// Nanoseconds → seconds from Ollama's final message.
    nonisolated static func timings(_ f: [String: Any], split: String?, fallbackTotal: Double) -> OllamaTimings {
        func sec(_ k: String) -> Double { ((f[k] as? NSNumber)?.doubleValue ?? 0) / 1_000_000_000 }
        func int(_ k: String) -> Int { (f[k] as? NSNumber)?.intValue ?? 0 }
        let total: Double = sec("total_duration")
        return OllamaTimings(load: sec("load_duration"), promptTokens: int("prompt_eval_count"),
                             promptSeconds: sec("prompt_eval_duration"), evalTokens: int("eval_count"),
                             evalSeconds: sec("eval_duration"), total: total > 0 ? total : fallbackTotal, split: split)
    }

    /// "100% GPU" or "30%/70% CPU/GPU" from /api/ps for this model.
    nonisolated static func gpuSplit(_ r: PCChatRequest) async -> String? {
        var request = URLRequest(url: r.base.appendingPathComponent("api/ps"), timeoutInterval: 4)
        if let k = r.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else { return nil }
        let m: [String: Any]? = models.first { (x: [String: Any]) -> Bool in
            ((x["name"] as? String) ?? (x["model"] as? String)) == r.model
        }
        guard let found = m, let size = (found["size"] as? NSNumber)?.doubleValue, size > 0 else { return nil }
        let vram: Double = (found["size_vram"] as? NSNumber)?.doubleValue ?? 0
        let gpu = Int((vram / size * 100).rounded())
        return gpu >= 100 ? "100% GPU" : "\(100 - gpu)%/\(gpu)% CPU/GPU"
    }
}
