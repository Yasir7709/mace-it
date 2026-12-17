import Foundation

/// Every request to the Cloud GPU's Ollama goes through here, one at a time:
/// 1) the chat model must be fully on the GPU: a partly-on-CPU copy is unloaded first;
/// 2) when it isn't loaded, ComfyUI frees its models and the app waits for ≥ 21 GB free VRAM;
/// 3) requests ask for "num_gpu": 999; an out-of-memory answer frees ComfyUI and retries once;
/// 4) afterwards /api/ps tells the GPU / CPU split (Info).
@MainActor
final class OllamaGate {
    static let shared = OllamaGate()

    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Info of the last chat-model job: "load 4.2 s · 100% GPU".
    private(set) var lastNote: String = ""
    /// "Chat model partly on CPU – slow" when /api/ps shows size_vram < size.
    private(set) var lastWarning: String?

    private init() {}

    // MARK: One request at a time

    func acquire() async {
        // Big GPU mode: chat and ComfyUI run at the same time; Ollama queues its own requests.
        if await isBig() { return }
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in waiters.append(c) }
    }

    func release() {
        if BigGPUMode.active {
            // Nobody waits in Big GPU mode: let any earlier waiters go too.
            let all = waiters
            waiters.removeAll()
            busy = false
            for w in all { w.resume() }
            return
        }
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    /// Runs `body` holding the gate, after the GPU is ready for the chat model.
    func run<T>(_ body: () async -> T) async -> T {
        await acquire()
        await prepare()
        let r = await body()
        await check()
        release()
        return r
    }

    // MARK: Server

    /// Big GPU mode for the server in use; its VRAM is read once when it isn't known yet.
    func isBig() async -> Bool {
        guard let s = PCLink.shared.activeServer ?? PCChat.shared.activeCloudServer else { return false }
        if BigGPUMode.vramGiB(s.id) == 0, let c = ComfyClient(address: s.comfyAddress),
           let sys = try? await c.systemStats() {
            BigGPUMode.remember(s.id, bytes: sys.vramBytes)
        }
        return BigGPUMode.isOn(s.id)
    }

    private var server: (ollama: URL, key: String?, comfy: ComfyClient?, model: String?)? {
        guard let s = PCLink.shared.activeServer ?? PCChat.shared.activeCloudServer, let root = s.chatRoot else { return nil }
        return (root, s.apiKey, ComfyClient(address: s.comfyAddress), PCChat.shared.chatModel(onServer: s.id))
    }

    private struct PSModel {
        let name: String
        let size: Int64
        let vram: Int64
    }

    private func ps() async -> [PSModel]? {
        guard let srv = server else { return nil }
        var request = URLRequest(url: srv.ollama.appendingPathComponent("api/ps"), timeoutInterval: 5)
        if let k = srv.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return ((obj["models"] as? [[String: Any]]) ?? []).map { (m: [String: Any]) -> PSModel in
            PSModel(name: (m["name"] as? String) ?? (m["model"] as? String) ?? "",
                    size: (m["size"] as? NSNumber)?.int64Value ?? 0,
                    vram: (m["size_vram"] as? NSNumber)?.int64Value ?? 0)
        }
    }

    private func unload(_ model: String) async {
        guard let srv = server else { return }
        var request = URLRequest(url: srv.ollama.appendingPathComponent("api/generate"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = srv.key { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "keep_alive": 0])
        _ = try? await URLSession.shared.data(for: request)
        let started = Date()
        while Date().timeIntervalSince(started) < 15 {
            if let list = await ps(), !list.contains(where: { $0.name == model }) { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// ComfyUI frees its models (never free_memory), then ≥ 21 GB free VRAM (at most 15 s).
    func freeComfy() async {
        if BigGPUMode.active { return }
        guard let c = server?.comfy else { return }
        let body = try? JSONSerialization.data(withJSONObject: ["unload_models": true, "free_memory": false])
        _ = try? await c.data("/free", method: "POST", body: body, contentType: "application/json", timeout: 15)
        PCLink.shared.resetWarm(PCLink.shared.activeKey)
        let started = Date()
        while Date().timeIntervalSince(started) < 15 {
            if let any = try? await c.json("/system_stats", timeout: 5) as? [String: Any],
               let d = (any["devices"] as? [[String: Any]])?.first,
               let free = (d["vram_free"] as? NSNumber)?.int64Value, free >= 21 * 1_073_741_824 { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// The chat model fully on the GPU before the request.
    func prepare() async {
        let started = Date()
        lastWarning = nil
        guard let srv = server, let model = srv.model else { lastNote = ""; return }
        if BigGPUMode.active {
            lastNote = "kept (Big GPU: everything stays loaded)"
            return
        }
        let loaded = await ps() ?? []
        if let m = loaded.first(where: { $0.name == model }), m.vram >= m.size, m.size > 0 {
            // Already fully on the GPU: nothing is freed.
            lastNote = "kept (already fully on the GPU)"
            return
        }
        var why = "loading"
        if let m = loaded.first(where: { $0.name == model }), m.vram < m.size {
            await unload(model)
            why = "unloaded (partly on the CPU), loading again"
        }
        await freeComfy()
        lastNote = why + String(format: " · ComfyUI freed in %.1f s", Date().timeIntervalSince(started))
    }

    /// After the request: the GPU / CPU split.
    func check() async {
        guard let srv = server, let model = srv.model, let m = await ps()?.first(where: { $0.name == model }), m.size > 0 else { return }
        let gpu = Int((Double(m.vram) / Double(m.size) * 100).rounded())
        let split = gpu >= 100 ? "100% GPU" : "\(100 - gpu)%/\(gpu)% CPU/GPU"
        lastNote += (lastNote.isEmpty ? "" : " · ") + split
        if gpu < 100 { lastWarning = "Chat model partly on CPU – slow" }
    }

    /// An out-of-memory answer from Ollama.
    static func isOutOfMemory(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("out of memory") || t.contains("cuda") || t.contains("failed to allocate")
    }

    // MARK: Retry rule

    /// The last request failed in a way worth one retry: a connection error, or an error that
    /// mentions memory. Never after a timeout (the model may still be working).
    private(set) var lastFailureRetryable = false
    /// The last request's error, shown when there's no retry.
    private(set) var lastError: String?

    /// A request to Ollama: the 200 answer, or nil with `lastFailureRetryable` / `lastError` set.
    func fetch(_ request: URLRequest) async -> (Data, URLResponse)? {
        lastFailureRetryable = false
        lastError = nil
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code: Int = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { return (data, response) }
            let text: String = String(data: data.prefix(400), encoding: .utf8) ?? ""
            lastError = "Chat model error \(code)" + (text.isEmpty ? "" : ": " + text)
            lastFailureRetryable = OllamaGate.isOutOfMemory(text)
            return nil
        } catch {
            let code: URLError.Code? = (error as? URLError)?.code
            if code == .timedOut {
                lastError = "The chat model didn't answer in time (it may still be working)."
                lastFailureRetryable = false
            } else {
                lastError = error.localizedDescription
                let connection: Set<URLError.Code> = [.cannotConnectToHost, .networkConnectionLost, .cannotFindHost,
                                                      .dnsLookupFailed, .notConnectedToInternet, .secureConnectionFailed]
                lastFailureRetryable = code.map { connection.contains($0) } ?? false
                    || OllamaGate.isOutOfMemory(error.localizedDescription)
            }
            return nil
        }
    }

    /// Runs `attempt`; a retryable failure frees ComfyUI (not in Big GPU mode) and tries once more.
    func withRetry<T>(_ attempt: () async -> T?) async -> T? {
        lastFailureRetryable = false
        if let r = await attempt() { return r }
        guard lastFailureRetryable else { return nil }
        await freeComfy()
        return await attempt()
    }
}
