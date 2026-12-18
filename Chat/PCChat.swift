import Foundation
import UIKit

/// Why a PC chat request failed.
enum PCChatError: LocalizedError {
    case unreachable(String)
    case unauthorized
    case server(String)
    case noModel

    var errorDescription: String? {
        switch self {
        case .unreachable(let d): return "Chat server not reachable: \(d). Is the server on and Tailscale connected?"
        case .unauthorized: return "Wrong or missing API key (Settings › Engine › Chat server API key)."
        case .server(let m): return "LM Studio: \(m)"
        case .noModel: return "Pick a PC chat model in Models › Chat models (tap Test in Settings › Engine first)."
        }
    }
}

/// Speed numbers of the last PC reply (written by the stream, read on the main actor).
final class PCChatStats: @unchecked Sendable {
    private let lock = NSLock()
    private var firstToken: Double?
    private var tokens = 0
    private var seconds: Double = 0
    private var thinking: Double?
    private var outOfSpace = false

    func reset() {
        lock.lock(); defer { lock.unlock() }
        firstToken = nil; tokens = 0; seconds = 0; thinking = nil; outOfSpace = false; native = nil
    }

    func record(firstToken f: Double?, tokens t: Int, seconds s: Double, thinking th: Double?, ranOut: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        firstToken = f; tokens = t; seconds = s; thinking = th; outOfSpace = ranOut
        if let k = serverKey { finished[k] = Date() }
    }

    private var serverKey: String?
    private var finished: [String: Date] = [:]

    /// The server of the request being streamed (set before it starts).
    var server: String? {
        get { lock.lock(); defer { lock.unlock() }; return serverKey }
        set { lock.lock(); serverKey = newValue; lock.unlock() }
    }

    /// A reply on that server finished within `seconds` (the model is loaded).
    func succeeded(key: String, within seconds: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let d = finished[key] else { return false }
        return Date().timeIntervalSince(d) < seconds
    }

    /// The reply ended while still thinking (token limit, or reasoning but no answer).
    var ranOut: Bool {
        lock.lock(); defer { lock.unlock() }
        return outOfSpace
    }

    // MARK: Ollama /api/chat timings (Cloud GPU)

    private var native: OllamaTimings?

    func recordNative(_ t: OllamaTimings) {
        lock.lock(); defer { lock.unlock() }
        native = t
    }

    /// Info lines from Ollama's final message: load time, prompt tokens, reading / writing speed,
    /// GPU/CPU split, total time, and a warning when the prompt is read slowly.
    var nativeLines: [String] {
        lock.lock(); defer { lock.unlock() }
        guard let t = native else { return [] }
        var out: [String] = []
        out.append(String(format: "Load time: %.1f s", t.load))
        out.append("Prompt tokens: \(t.promptTokens)")
        let reading: Double? = t.promptSeconds > 0 ? Double(t.promptTokens) / t.promptSeconds : nil
        let writing: Double? = t.evalSeconds > 0 ? Double(t.evalTokens) / t.evalSeconds : nil
        if let r = reading { out.append(String(format: "Reading %.0f tokens/s", r)) }
        if let w = writing { out.append(String(format: "Writing %.1f tokens/s (%d tokens)", w, t.evalTokens)) }
        if let s = t.split { out.append("GPU/CPU split: " + s) }
        out.append(String(format: "Total time: %.1f s", t.total))
        // A few cached tokens give no real speed: only judged from 50 prompt tokens up.
        if let r = reading, r < 200, t.promptTokens >= 50 { out.append("⚠️ Server reads the prompt slowly") }
        return out
    }

    /// "48.2 tok/s · first token 0.8 s · thinking 3.1 s"
    var text: String? {
        lock.lock(); defer { lock.unlock() }
        guard tokens > 0 else { return nil }
        var parts: [String] = []
        let gen = max(0.001, seconds - (firstToken ?? 0))
        parts.append("\(tokens) tokens")
        parts.append(String(format: "%.1f tok/s", Double(tokens) / gen))
        if let f = firstToken { parts.append(String(format: "first token %.1f s", f)) }
        if let t = thinking { parts.append(String(format: "thinking %.1f s", t)) }
        return parts.joined(separator: " · ")
    }
}

/// The timings Ollama's native /api/chat sends in its last message (seconds).
struct OllamaTimings: Sendable {
    var load: Double
    var promptTokens: Int
    var promptSeconds: Double
    var evalTokens: Int
    var evalSeconds: Double
    var total: Double
    var split: String?
}

/// Which chat model setting a PC model is picked for.
enum PCChatRole: String {
    case assistant, character, helper
}

/// What one request needs (crosses into the streaming task).
struct PCChatRequest: Sendable {
    let base: URL
    let key: String?
    let model: String
    let turns: [ChatTurn]
    let maxTokens: Int
    let temperature: Double
    let topP: Double
    let thinking: Bool
    let firstTokenTimeout: TimeInterval
    /// Cloud servers: also send "think" (servers ignore what they don't support).
    var sendThinkField: Bool = false
    /// Cloud GPU (Ollama): native POST /api/chat (NDJSON stream with timings).
    var native: Bool = false
    /// "Cloud GPU · http://100.x.x.x:11434" (error messages).
    var serverLabel: String = ""
}

/// "Chat on my PC": LM Studio's OpenAI-compatible server (e.g. http://100.x.x.x:1234),
/// used for chat when Settings › Engine is My PC (or Auto and it answers).
@MainActor
final class PCChat: ObservableObject {
    static let shared = PCChat()

    enum Status: Equatable {
        case unknown
        case checking
        case ok([String])
        case failed(String)
    }

    enum Route {
        case phone, pc, unreachable
    }

    static let keyName = "pcchat.key"
    static let defaultServer = "http://100.93.241.125:1234"

    @Published var server: String {
        didSet {
            UserDefaults.standard.set(server, forKey: "pcchat.server")
            if oldValue != server { statusByKey["mypc"] = .unknown; lastCheckByKey["mypc"] = nil }
        }
    }
    /// Per chat server ("mypc" or a cloud server's id).
    @Published private var statusByKey: [String: Status] = [:]
    @Published private var modelsByKey: [String: [String]] = [:]
    @Published private var modelByKey: [String: String] = [:]
    private var lastCheckByKey: [String: Date] = [:]
    /// Settings › Servers › Active chat server: nil = as before (My PC by engine / picks),
    /// "phone" = iPhone, "mypc" = My PC, or a cloud server's id.
    @Published var chatServerKey: String? {
        didSet { UserDefaults.standard.set(chatServerKey, forKey: "pcchat.serverKey") }
    }

    /// The server of the picked chat model ("mypc" or a cloud id), set when the model is
    /// picked, at app start and again for every message (never a cached default).
    var requestKey: String?

    /// The enabled cloud server chat goes to (nil = My PC / iPhone).
    var activeCloudServer: RemoteServer? {
        guard let k = requestKey ?? chatServerKey, k != "phone", k != "mypc", let s = RemoteServers.shared.server(k), s.enabled else { return nil }
        return s
    }

    var activeKey: String { activeCloudServer?.id ?? "mypc" }
    /// "My PC" or the cloud server's name (Info, menus).
    var serverName: String { activeCloudServer?.name ?? "My PC" }

    private(set) var status: Status {
        get { statusByKey[activeKey] ?? .unknown }
        set { statusByKey[activeKey] = newValue }
    }
    private(set) var models: [String] {
        get { modelsByKey[activeKey] ?? [] }
        set {
            modelsByKey[activeKey] = newValue
            UserDefaults.standard.set(newValue, forKey: activeKey == "mypc" ? "pcchat.models" : "pcchat.models." + activeKey)
        }
    }
    var model: String? {
        get { modelByKey[activeKey] }
        set {
            modelByKey[activeKey] = newValue
            UserDefaults.standard.set(newValue, forKey: activeKey == "mypc" ? "pcchat.model" : "pcchat.model." + activeKey)
        }
    }
    private var lastCheck: Date? {
        get { lastCheckByKey[activeKey] }
        set { lastCheckByKey[activeKey] = newValue }
    }
    /// "Use iPhone model" was tapped: chat stays on the iPhone this session.
    @Published var forceLocal = false
    /// True while a chat reply should go to the PC (set per message by ChatController).
    var routing = false
    /// "Retry without thinking": the next reply of this chat doesn't think.
    var skipThinkOnce = false
    static let ranOutNote = "Ran out of space while thinking"
    /// The reasoning_effort sent: "none" when thinking is off, "medium" when it is on.
    nonisolated static func reasoningEffort(_ thinking: Bool) -> String { thinking ? "medium" : "none" }

    func takeSkipThink() -> Bool {
        let s = skipThinkOnce
        skipThinkOnce = false
        return s
    }
    /// GPU swapping (8 GB): what ran last on the PC.
    var chatRanSinceImage = false
    var imageRanSinceChat = false
    private var lastSuccess: Date?
    let stats = PCChatStats()

    private init() {
        let d = UserDefaults.standard
        server = d.string(forKey: "pcchat.server") ?? PCChat.defaultServer
        chatServerKey = d.string(forKey: "pcchat.serverKey")
        modelByKey["mypc"] = d.string(forKey: "pcchat.model")
        modelsByKey["mypc"] = d.stringArray(forKey: "pcchat.models") ?? []
        for s in RemoteServers.loadList() {
            modelsByKey[s.id] = d.stringArray(forKey: "pcchat.models." + s.id) ?? []
            if let m = d.string(forKey: "pcchat.model." + s.id) { modelByKey[s.id] = m }
        }
        // The app starts with a server model picked: chat goes to that model's server.
        requestKey = d.string(forKey: "pcchat.roleServer." + PCChatRole.character.rawValue)
            ?? d.string(forKey: "pcchat.roleServer." + PCChatRole.assistant.rawValue)
    }

    var apiKey: String? {
        if let s = activeCloudServer { return s.apiKey }
        return Keychain.get(PCChat.keyName)
    }

    var baseURL: URL? {
        if let s = activeCloudServer { return s.chatRoot }
        return myPCBaseURL
    }

    private var myPCBaseURL: URL? {
        var t = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !t.lowercased().hasPrefix("http") { t = "http://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        if t.hasSuffix("/v1") { t = String(t.dropLast(3)) }
        return URL(string: t)
    }

    /// The default chat model on the Cloud GPU (the Q4 one was removed from the server).
    static let defaultCloudModel: String = "hf.co/huihui-ai/Huihui-Qwen3.8-27B-abliterated-GGUF:UD-Q8_K_XL"

    var effectiveModel: String? {
        if let m = model, models.isEmpty || models.contains(m) { return m }
        if models.contains(PCChat.defaultCloudModel) { return PCChat.defaultCloudModel }
        return models.first
    }

    /// The PC is the chat engine right now (for the UI: vision, no local loading).
    var isAvailable: Bool {
        guard !forceLocal, effectiveModel != nil, baseURL != nil else { return false }
        if let k = chatServerKey { return k != "phone" }
        switch PCLink.shared.mode {
        case .phone: return false
        case .pc: return true
        case .auto:
            if case .ok = status { return true }
            return false
        }
    }

    // MARK: Checking

    /// Test: GET /v1/models with the API key.
    @discardableResult
    func test() async -> Bool {
        guard let base = baseURL else {
            status = .failed("Add the chat server address first.")
            return false
        }
        status = .checking
        var request = URLRequest(url: base.appendingPathComponent("v1/models"), timeoutInterval: 5)
        if let k = apiKey { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            lastCheck = Date()
            if code == 401 || code == 403 {
                status = .failed("Wrong or missing API key")
                return false
            }
            guard code == 200, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let list = obj["data"] as? [[String: Any]] else {
                status = .failed("The chat server answered with error \(code).")
                return false
            }
            let ids: [String] = list.compactMap { $0["id"] as? String }.filter { !$0.lowercased().contains("embed") }
            models = ids
            UserDefaults.standard.set(ids, forKey: "pcchat.models")
            status = .ok(ids)
            return true
        } catch {
            lastCheck = Date()
            status = .failed("PC chat not reachable — is LM Studio's server on and Tailscale connected?")
            return false
        }
    }

    /// Settings › Servers › Test: a cloud server's chat models (nil = not reachable / bad key).
    func testServer(_ s: RemoteServer) async -> [String]? {
        guard let root = s.chatRoot else { return nil }
        var request = URLRequest(url: root.appendingPathComponent("v1/models"), timeoutInterval: 6)
        if let k = s.apiKey { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else {
            statusByKey[s.id] = .failed("Cloud GPU offline")
            lastCheckByKey[s.id] = Date()
            return nil
        }
        let ids: [String] = list.compactMap { $0["id"] as? String }.filter { !$0.lowercased().contains("embed") }
        modelsByKey[s.id] = ids
        UserDefaults.standard.set(ids, forKey: "pcchat.models." + s.id)
        statusByKey[s.id] = .ok(ids)
        lastCheckByKey[s.id] = Date()
        return ids
    }

    // MARK: PC model per role (picked in Settings › Chat / the chat header)

    /// The LM Studio model picked for this role (nil = an iPhone model is used).
    func pcModel(for role: PCChatRole) -> String? {
        UserDefaults.standard.string(forKey: "pcchat.role." + role.rawValue)
    }

    /// Picks a server model for a role, remembered with its server ("mypc" or a cloud id).
    func choose(_ model: String?, for role: PCChatRole, server: String? = nil) {
        UserDefaults.standard.set(model, forKey: "pcchat.role." + role.rawValue)
        let key: String? = model == nil ? nil : (server ?? activeKey)
        UserDefaults.standard.set(key, forKey: "pcchat.roleServer." + role.rawValue)
        if model != nil {
            forceLocal = false
            requestKey = key
            if let k = key, let m = model { modelByKey[k] = m }
        }
        objectWillChange.send()
    }

    /// The server the role's picked model is on (nil = none picked or saved before this).
    func pcServer(for role: PCChatRole) -> String? {
        UserDefaults.standard.string(forKey: "pcchat.roleServer." + role.rawValue)
    }

    /// "http://100.x.x.x:11434" of the server chat goes to now.
    var address: String { baseURL?.absoluteString ?? "no address" }

    /// "Cloud GPU · http://100.x.x.x:11434"
    var serverLabel: String { serverName + " · " + address }

    /// The chat model used on a server (the picked one when it's there, else the first).
    func chatModel(onServer key: String) -> String? {
        for role in [PCChatRole.character, PCChatRole.assistant] where pcServer(for: role) == key {
            if let m = pcModel(for: role) { return m }
        }
        return modelByKey[key] ?? modelsByKey[key]?.first
    }

    /// Servers with chat models (My PC first, then each enabled Cloud GPU).
    var chatServers: [ChatServerEntry] {
        var out: [ChatServerEntry] = []
        if myPCBaseURL != nil, let m = modelsByKey["mypc"], !m.isEmpty {
            out.append(ChatServerEntry(key: "mypc", name: "My PC", kind: "LM Studio", icon: "desktopcomputer", models: m))
        }
        for s in RemoteServers.shared.enabledServers {
            guard let m = modelsByKey[s.id], !m.isEmpty else { continue }
            out.append(ChatServerEntry(key: s.id, name: s.name, kind: "Ollama", icon: "cloud", models: m))
        }
        return out
    }

    /// This role's chats go to the PC (a PC model is picked, or the engine is My PC / Auto).
    func usesPC(_ role: PCChatRole) -> Bool {
        guard !forceLocal else { return false }
        if pcModel(for: role) != nil { return true }
        guard baseURL != nil else { return false }
        if chatServerKey == "phone" { return false }
        if chatServerKey != nil && role != .helper { return true }
        return role != .helper && isAvailable
    }

    /// The model used for the request being made (the role's pick, else the engine's).
    var activeModel: String?

    /// Where this role's message goes. A picked PC model always means the PC.
    func decide(role: PCChatRole) async -> Route {
        // The server comes from the picked model's engine at the moment of sending (Think on
        // or off alike), never from a cached / default value.
        requestKey = pcModel(for: role) != nil ? pcServer(for: role) : nil
        if forceLocal || baseURL == nil || chatServerKey == "phone" && requestKey == nil { activeModel = nil; return .phone }
        if let m = pcModel(for: role) {
            let fresh: Bool = lastCheck.map { Date().timeIntervalSince($0) < 30 } ?? false
            var ok: Bool
            if fresh, case .ok = status { ok = true } else if fresh, case .failed = status { ok = false } else { ok = await test() }
            // A pick from another server's list: this server's own model instead.
            activeModel = (models.isEmpty || models.contains(m)) ? m : effectiveModel
            return ok ? .pc : .unreachable
        }
        activeModel = nil
        if role == .helper { return .phone }
        return await decide()
    }

    /// Where this message goes: the PC, the iPhone, or the PC was wanted but can't be reached.
    func decide() async -> Route {
        if forceLocal || baseURL == nil || chatServerKey == "phone" { return .phone }
        if chatServerKey != nil {
            let fresh: Bool = lastCheck.map { Date().timeIntervalSince($0) < 30 } ?? false
            var ok: Bool
            if fresh, case .ok = status { ok = true } else if fresh, case .failed = status { ok = false } else { ok = await test() }
            if ok && effectiveModel == nil { ok = false }
            return ok ? .pc : .unreachable
        }
        if PCLink.shared.mode == .phone { return .phone }
        let fresh: Bool = lastCheck.map { Date().timeIntervalSince($0) < 30 } ?? false
        var ok: Bool
        if fresh, case .ok = status { ok = true } else if fresh, case .failed = status { ok = false } else { ok = await test() }
        if ok && effectiveModel == nil { ok = false }
        if ok { return .pc }
        return PCLink.shared.mode == .pc ? .unreachable : .phone
    }

    // MARK: GPU swapping (8 GB VRAM shared with ComfyUI)

    /// Before a chat message right after a picture: ComfyUI frees its models.
    func prepareForChat() async {
        // Only the 8 GB My PC swaps; a Cloud GPU keeps chat and picture models loaded.
        guard imageRanSinceChat, !PCLink.shared.isCloud, activeCloudServer == nil, let comfy = PCLink.shared.client else { return }
        imageRanSinceChat = false
        let body = try? JSONSerialization.data(withJSONObject: ["unload_models": true, "free_memory": true])
        _ = try? await comfy.data("/free", method: "POST", body: body, contentType: "application/json", timeout: 10)
    }

    /// Before a picture on the PC: LM Studio unloads the chat model (if it can; otherwise
    /// its own idle unload does it).
    func unloadForPicture() async {
        guard chatRanSinceImage, let base = baseURL, let m = effectiveModel else { return }
        chatRanSinceImage = false
        var request = URLRequest(url: base.appendingPathComponent("api/v1/models/unload"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = apiKey { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["instance_id": m])
        _ = try? await URLSession.shared.data(for: request)
    }

    // MARK: Think toggle (per chat)

    func think(conversation: UUID?, assistant: Bool) -> Bool {
        guard let id = conversation else { return assistant }
        let key = "pcchat.think." + id.uuidString
        if UserDefaults.standard.object(forKey: key) == nil { return assistant }
        return UserDefaults.standard.bool(forKey: key)
    }

    func setThink(_ on: Bool, conversation: UUID?) {
        guard let id = conversation else { return }
        UserDefaults.standard.set(on, forKey: "pcchat.think." + id.uuidString)
        objectWillChange.send()
    }

    // MARK: Streaming

    func replyStream(turns: [ChatTurn], maxTokens: Int, temperature: Double, topP: Double,
                     thinking: Bool) -> AsyncThrowingStream<String, Error> {
        guard let base = baseURL, let m = activeModel ?? effectiveModel else {
            return AsyncThrowingStream { (c: AsyncThrowingStream<String, Error>.Continuation) in
                c.finish(throwing: PCChatError.noModel)
            }
        }
        // 10 s to the first token when the model was just used, 90 s when it may be loading.
        // Warm = a reply on this server really finished in the last 4 minutes (not just "sent").
        let warm: Bool = stats.succeeded(key: activeKey, within: 240)
        // Thinking needs room: at least 4096 tokens so it can't use up the whole budget.
        let request = PCChatRequest(base: base, key: apiKey, model: m, turns: turns,
                                    maxTokens: thinking ? max(4096, maxTokens) : maxTokens,
                                    temperature: temperature, topP: topP, thinking: thinking,
                                    firstTokenTimeout: warm ? 60 : 120, sendThinkField: activeCloudServer != nil,
                                    native: activeCloudServer != nil, serverLabel: serverLabel)
        stats.server = activeKey
        CloudCostReminder.shared.touch()
        chatRanSinceImage = true
        lastSuccess = Date()
        stats.reset()
        return PCChat.stream(request, stats: stats)
    }

    nonisolated static func stream(_ r: PCChatRequest, stats: PCChatStats) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { (continuation: AsyncThrowingStream<String, Error>.Continuation) in
            let task = Task {
                do {
                    try await run(r, stats: stats) { (text: String) in continuation.yield(text) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    nonisolated static func body(_ r: PCChatRequest) -> [String: Any] {
        var messages: [[String: Any]] = []
        let lastUser: Int? = r.turns.lastIndex { $0.role == .user }
        // Thinking off: "/no_think" in the system prompt as a backup to enable_thinking: false.
        let firstSystem: Int? = r.turns.firstIndex { $0.role == .system }
        let noThinkAt: Int? = r.thinking ? nil : (firstSystem ?? lastUser)
        for (i, t) in r.turns.enumerated() {
            let role: String
            switch t.role {
            case .system: role = "system"
            case .user: role = "user"
            case .assistant: role = "assistant"
            }
            var text = t.content
            // Qwen's no-think switch on the latest message.
            if i == noThinkAt { text += "\n\n/no_think" }
            // Only the current message's photos (base64 JPEG, at most 1024 px).
            let photos: [String] = i == lastUser ? t.images.compactMap { jpegDataURL($0) } : []
            if photos.isEmpty {
                messages.append(["role": role, "content": text])
            } else {
                var parts: [[String: Any]] = [["type": "text", "text": text]]
                for p in photos { parts.append(["type": "image_url", "image_url": ["url": p]]) }
                messages.append(["role": role, "content": parts])
            }
        }
        var body: [String: Any] = ["model": r.model, "messages": messages, "stream": true, "max_tokens": r.maxTokens,
                                   "temperature": r.temperature, "top_p": r.topP,
                                   "chat_template_kwargs": ["enable_thinking": r.thinking],
                                   "stream_options": ["include_usage": true]]
        if r.sendThinkField {
            body["think"] = r.thinking
            // Ollama: the whole model on the GPU (never partly on the CPU).
            body["options"] = ["num_gpu": 999]
        }
        // Ollama (and other OpenAI-compatible servers): Think off adds reasoning_effort "none";
        // Think on leaves it out.
        if !r.thinking { body["reasoning_effort"] = "none" }
        // app fix › Chat: model name, temperature, top_p, context, reply length, keep-alive.
        DevChatOverrides.apply(&body, native: false, ollama: r.sendThinkField)
        return body
    }

    nonisolated static func jpegDataURL(_ url: URL) -> String? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        let longest = max(image.size.width, image.size.height)
        var final = image
        if longest > 1024 {
            let k = 1024 / longest
            let size = CGSize(width: (image.size.width * k).rounded(), height: (image.size.height * k).rounded())
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            final = UIGraphicsImageRenderer(size: size, format: format).image { (_: UIGraphicsImageRendererContext) in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }
        guard let data = final.jpegData(compressionQuality: 0.85) else { return nil }
        return "data:image/jpeg;base64," + data.base64EncodedString()
    }

    /// SSE: "data: {choices:[{delta:{reasoning_content, content}}]}". The reasoning is sent
    /// wrapped in <think>…</think>, so the app shows it in the "Thought" row, never in the reply.
    nonisolated static func run(_ r: PCChatRequest, stats: PCChatStats, yield: (String) -> Void) async throws {
        if r.native {
            try await runNative(r, stats: stats, yield: yield)
            return
        }
        var request = URLRequest(url: r.base.appendingPathComponent("v1/chat/completions"), timeoutInterval: r.firstTokenTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let k = r.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body(r))
        let started = Date()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch {
            throw PCChatError.unreachable(r.serverLabel + " — " + error.localizedDescription)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw PCChatError.unauthorized }
        guard code == 200 else {
            var text = ""
            for try await line in bytes.lines { text += line; if text.count > 600 { break } }
            throw PCChatError.server("error \(code) \(text.prefix(300))")
        }
        var inThinking = false
        var firstToken: Double? = nil
        var thinkStart: Date? = nil
        var thinkSeconds: Double? = nil
        var tokens = 0
        var usageTokens: Int? = nil
        var finishReason: String? = nil
        var contentTokens = 0
        var answerText = ""
        var reasoningTokens = 0
        do {
            for try await line in bytes.lines {
                if Task.isCancelled { break }
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let d = payload.data(using: .utf8),
                      let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
                if let usage = obj["usage"] as? [String: Any], let n = (usage["completion_tokens"] as? NSNumber)?.intValue {
                    usageTokens = n
                }
                if let err = obj["error"] {
                    throw PCChatError.server(String(describing: err).prefix(300).description)
                }
                guard let choices = obj["choices"] as? [[String: Any]], let first = choices.first else { continue }
                if let f = first["finish_reason"] as? String { finishReason = f }
                guard let delta = first["delta"] as? [String: Any] else { continue }
                let reasoning: String = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String) ?? ""
                let content: String = (delta["content"] as? String) ?? ""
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
        let ranOut: Bool = (finishReason == "length" && (inThinkingAtEnd || contentTokens == 0)) || (reasoningTokens > 0 && contentTokens == 0)
            || ChatPrompts.stripThinking(answerText).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && answerText.contains("<think>")
        stats.record(firstToken: firstToken, tokens: usageTokens ?? tokens, seconds: Date().timeIntervalSince(started),
                     thinking: thinkSeconds, ranOut: ranOut)
    }
}

extension ChatController {
    /// " · RTX 5090" for the chat server's GPU (when its ComfyUI was tested), plus the time.
    static var serverGPU: String {
        let pc = PCChat.shared
        var gpu: String? = nil
        if let s = pc.activeCloudServer {
            gpu = RemoteServers.shared.gpus[s.id]
        } else if case .connected(let sys) = PCLink.shared.status(for: "mypc") {
            gpu = sys.gpu
        }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return (gpu.map { " · " + $0 } ?? "") + " · at " + f.string(from: Date())
    }
}

/// One chat server in the model menus.
struct ChatServerEntry {
    let key: String
    let name: String
    let kind: String
    let icon: String
    let models: [String]
}
