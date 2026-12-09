import Foundation

/// What went wrong talking to ComfyUI on the person's PC.
struct ComfyError: LocalizedError {
    enum Kind {
        /// Can't reach the PC (off, ComfyUI not running, Tailscale off, wrong address).
        case unreachable
        /// ComfyUI answered with an error (missing model, out of memory…).
        case comfy
        /// No answer for too long.
        case timeout
        /// Something unexpected in the answer.
        case bad
    }
    let kind: Kind
    let message: String
    /// The full error text (Info / Settings › Engine › Last error).
    var details: String = ""

    var errorDescription: String? { message }

    static let unreachableMessage = "PC not reachable — is the PC on, ComfyUI running and Tailscale on?"
}

/// The PC's GPU, from GET /system_stats.
struct ComfySystem: Equatable {
    var gpu: String
    var vramBytes: Int64

    /// "AMD Radeon RX 5700 XT · 8.0 GB VRAM"
    var summary: String {
        vramBytes > 0 ? "\(gpu) · \(String(format: "%.1f", Double(vramBytes) / 1_073_741_824)) GB VRAM" : gpu
    }
}

/// Model lists on the PC (GET /object_info).
struct ComfyLists: Codable, Equatable {
    var checkpoints: [String] = []
    var loras: [String] = []
    var vaes: [String] = []
    var upscalers: [String] = []
}

/// Live events of one ComfyUI job.
enum ComfyEvent {
    case queued
    case started
    case progress(step: Int, total: Int)
    /// A preview image (JPEG / PNG bytes) when ComfyUI sends previews.
    case preview(Data)
}

/// Thread-safe "last time the PC said something".
final class ComfyActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()

    func touch() {
        lock.lock(); last = Date(); lock.unlock()
    }

    var idleSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(last)
    }
}

/// HTTP + WebSocket client for ComfyUI's API (http://<address>).
struct ComfyClient: Sendable {
    let base: URL

    /// "100.101.102.103:8188", "http://192.168.1.5:8188/", "mypc:8188" → http://host:port
    init?(address raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard var parts = URLComponents(string: text), parts.host != nil else { return nil }
        if parts.port == nil && parts.scheme == "http" { parts.port = 8188 }
        parts.path = ""
        guard let url = parts.url else { return nil }
        base = url
    }

    var display: String { base.host.map { h in base.port.map { "\(h):\($0)" } ?? h } ?? base.absoluteString }

    private func url(_ path: String, query: [URLQueryItem] = []) -> URL? {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = path
        if !query.isEmpty { parts.queryItems = query }
        return parts.url
    }

    func webSocketURL(clientID: String) -> URL? {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        parts.path = "/ws"
        parts.queryItems = [URLQueryItem(name: "clientId", value: clientID)]
        return parts.url
    }

    // MARK: Plain requests

    private static func mapNetwork(_ error: Error) -> ComfyError {
        if let e = error as? ComfyError { return e }
        if error is CancellationError { return ComfyError(kind: .bad, message: "Stopped.") }
        if let u = error as? URLError {
            switch u.code {
            case .timedOut:
                return ComfyError(kind: .unreachable, message: ComfyError.unreachableMessage, details: "Timed out (\(u.localizedDescription))")
            default:
                return ComfyError(kind: .unreachable, message: ComfyError.unreachableMessage, details: u.localizedDescription)
            }
        }
        return ComfyError(kind: .unreachable, message: ComfyError.unreachableMessage, details: error.localizedDescription)
    }

    func data(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil,
              contentType: String? = nil, timeout: TimeInterval = 5) async throws -> (Data, Int) {
        guard let u = url(path, query: query) else { throw ComfyError(kind: .bad, message: "The PC address isn't valid.") }
        var request = URLRequest(url: u, timeoutInterval: timeout)
        request.httpMethod = method
        if let b = body { request.httpBody = b }
        if let c = contentType { request.setValue(c, forHTTPHeaderField: "Content-Type") }
        do {
            let (d, response) = try await URLSession.shared.data(for: request)
            return (d, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ComfyClient.mapNetwork(error)
        }
    }

    func json(_ path: String, timeout: TimeInterval = 5) async throws -> Any {
        let (d, status) = try await data(path, timeout: timeout)
        guard status == 200, let any = try? JSONSerialization.jsonObject(with: d) else {
            throw ComfyError(kind: .bad, message: "ComfyUI answered with error \(status) for \(path).",
                             details: String(data: d.prefix(2000), encoding: .utf8) ?? "")
        }
        return any
    }

    // MARK: Status and lists

    func systemStats() async throws -> ComfySystem {
        let any = try await json("/system_stats")
        let devices: [[String: Any]] = ((any as? [String: Any])?["devices"] as? [[String: Any]]) ?? []
        guard let d = devices.first else { return ComfySystem(gpu: "ComfyUI (no GPU listed)", vramBytes: 0) }
        let vram = (d["vram_total"] as? NSNumber)?.int64Value ?? 0
        return ComfySystem(gpu: ComfyClient.cleanGPU((d["name"] as? String) ?? "GPU"), vramBytes: vram)
    }

    /// "cuda:0 AMD Radeon RX 5700 XT : native" → "AMD Radeon RX 5700 XT"
    static func cleanGPU(_ raw: String) -> String {
        var t = raw
        if let r = t.range(of: " : ") { t = String(t[..<r.lowerBound]) }
        let parts = t.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 2, parts[0].contains(":") { t = parts[1] }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// The dropdown options of one node input (old and new /object_info formats).
    static func options(_ any: Any, node: String, input: String) -> [String] {
        guard let n = (any as? [String: Any])?[node] as? [String: Any],
              let inputs = n["input"] as? [String: Any] else { return [] }
        let required = (inputs["required"] as? [String: Any]) ?? [:]
        guard let spec = required[input] as? [Any], let first = spec.first else { return [] }
        if let list = first as? [String] { return list }
        if let kind = first as? String, kind == "COMBO", spec.count > 1,
           let opts = (spec[1] as? [String: Any])?["options"] as? [String] { return opts }
        return []
    }

    func lists() async throws -> ComfyLists {
        var out = ComfyLists()
        let nodes: [(String, String)] = [("CheckpointLoaderSimple", "ckpt_name"), ("LoraLoader", "lora_name"),
                                         ("VAELoader", "vae_name"), ("UpscaleModelLoader", "model_name")]
        var all: Any? = nil
        var found: [[String]] = []
        for (node, input) in nodes {
            var list: [String] = []
            if let one = try? await json("/object_info/\(node)", timeout: 10) {
                list = ComfyClient.options(one, node: node, input: input)
            } else {
                if all == nil { all = try await json("/object_info", timeout: 20) }
                if let a = all { list = ComfyClient.options(a, node: node, input: input) }
            }
            found.append(list)
        }
        out.checkpoints = found[0]
        out.loras = found[1]
        out.vaes = found[2]
        out.upscalers = found[3]
        return out
    }

    // MARK: Jobs

    /// POST /upload/image (multipart). Returns the name to use in LoadImage.
    func upload(png: Data, name: String) async throws -> String {
        let boundary = "MaceItAI-" + UUID().uuidString
        var body = Data()
        func add(_ s: String) { body.append(s.data(using: .utf8) ?? Data()) }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"\(name)\"\r\nContent-Type: image/png\r\n\r\n")
        body.append(png)
        add("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"overwrite\"\r\n\r\ntrue\r\n")
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"type\"\r\n\r\ninput\r\n--\(boundary)--\r\n")
        let (d, status) = try await data("/upload/image", method: "POST", body: body,
                                         contentType: "multipart/form-data; boundary=\(boundary)", timeout: 60)
        guard status == 200, let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let saved = obj["name"] as? String else {
            throw ComfyError(kind: .comfy, message: "The PC couldn't receive the picture (error \(status)).",
                             details: String(data: d.prefix(2000), encoding: .utf8) ?? "")
        }
        let sub = (obj["subfolder"] as? String) ?? ""
        return sub.isEmpty ? saved : sub + "/" + saved
    }

    /// POST /prompt. Returns the prompt id, or throws ComfyUI's own error message.
    func queue(_ graph: [String: Any], clientID: String) async throws -> String {
        let payload: [String: Any] = ["prompt": graph, "client_id": clientID]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw ComfyError(kind: .bad, message: "The workflow couldn't be written.")
        }
        let (d, status) = try await data("/prompt", method: "POST", body: body, contentType: "application/json", timeout: 30)
        let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        if status == 200, let id = obj?["prompt_id"] as? String { return id }
        let text = String(data: d.prefix(8000), encoding: .utf8) ?? ""
        throw ComfyError(kind: .comfy, message: ComfyClient.errorMessage(obj) ?? "ComfyUI refused the job (error \(status)).", details: text)
    }

    /// "Prompt outputs failed validation: ckpt_name: 'x' not in [...]"
    static func errorMessage(_ obj: [String: Any]?) -> String? {
        guard let o = obj else { return nil }
        var parts: [String] = []
        if let e = o["error"] as? [String: Any] {
            if let m = e["message"] as? String { parts.append(m) }
            if let d = e["details"] as? String, !d.isEmpty { parts.append(d) }
        } else if let e = o["error"] as? String {
            parts.append(e)
        }
        if let nodes = o["node_errors"] as? [String: Any] {
            for (_, value) in nodes {
                guard let n = value as? [String: Any], let errs = n["errors"] as? [[String: Any]] else { continue }
                let cls = (n["class_type"] as? String) ?? "node"
                for e in errs.prefix(2) {
                    let detail = (e["details"] as? String) ?? (e["message"] as? String) ?? ""
                    parts.append("\(cls): \(detail)")
                }
            }
        }
        return parts.isEmpty ? nil : String(parts.joined(separator: " · ").prefix(600))
    }

    func interrupt() async {
        _ = try? await data("/interrupt", method: "POST", body: Data(), contentType: "application/json", timeout: 5)
    }

    /// Queues the graph and waits for it: live progress / previews over the WebSocket,
    /// completion and errors from /history (polled), images from /view. Gives up after
    /// 5 minutes without any message from the PC.
    func run(_ graph: [String: Any], onEvent: @escaping @Sendable (ComfyEvent) -> Void) async throws -> [Data] {
        let clientID = UUID().uuidString
        let activity = ComfyActivity()
        var socket: URLSessionWebSocketTask? = nil
        if let ws = webSocketURL(clientID: clientID) {
            let task = URLSession.shared.webSocketTask(with: ws)
            task.resume()
            socket = task
        }
        defer { socket?.cancel(with: .goingAway, reason: nil) }
        let promptID = try await queue(graph, clientID: clientID)
        activity.touch()
        onEvent(.queued)
        let listener: Task<Void, Never>? = socket.map { (task: URLSessionWebSocketTask) -> Task<Void, Never> in
            Task {
                while !Task.isCancelled {
                    guard let message = try? await task.receive() else { return }
                    activity.touch()
                    ComfyClient.handle(message, promptID: promptID, onEvent: onEvent)
                }
            }
        }
        defer { listener?.cancel() }
        var failures = 0
        while true {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            do {
                if let entry = try await historyEntry(promptID) {
                    failures = 0
                    let status = (entry["status"] as? [String: Any]) ?? [:]
                    if (status["status_str"] as? String) == "error" {
                        let text = ComfyClient.executionError(status)
                        throw ComfyError(kind: .comfy, message: text.short, details: text.full)
                    }
                    let outputs = (entry["outputs"] as? [String: Any]) ?? [:]
                    let done = (status["completed"] as? Bool) == true || (!outputs.isEmpty && status.isEmpty)
                    if done {
                        return try await downloadImages(outputs)
                    }
                }
                failures = 0
            } catch let e as ComfyError where e.kind == .unreachable {
                failures += 1
                if failures >= 5 { throw e }
            }
            if activity.idleSeconds > 300 {
                throw ComfyError(kind: .timeout, message: "The PC didn't answer for 5 minutes, so the job was stopped.")
            }
        }
    }

    private func historyEntry(_ id: String) async throws -> [String: Any]? {
        let (d, status) = try await data("/history/\(id)", timeout: 10)
        guard status == 200, let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        return obj[id] as? [String: Any]
    }

    private func downloadImages(_ outputs: [String: Any]) async throws -> [Data] {
        var files: [[String: Any]] = []
        for key in outputs.keys.sorted() {
            guard let o = outputs[key] as? [String: Any], let images = o["images"] as? [[String: Any]] else { continue }
            files.append(contentsOf: images)
        }
        let saved = files.filter { ($0["type"] as? String) == "output" }
        var result: [Data] = []
        for f in (saved.isEmpty ? files : saved) {
            guard let name = f["filename"] as? String else { continue }
            let query: [URLQueryItem] = [URLQueryItem(name: "filename", value: name),
                                         URLQueryItem(name: "subfolder", value: (f["subfolder"] as? String) ?? ""),
                                         URLQueryItem(name: "type", value: (f["type"] as? String) ?? "output")]
            let (d, status) = try await data("/view", query: query, timeout: 60)
            if status == 200 && !d.isEmpty { result.append(d) }
        }
        guard !result.isEmpty else {
            throw ComfyError(kind: .comfy, message: "The job finished but no picture came back (does the workflow have a SaveImage node?).")
        }
        return result
    }

    static func executionError(_ status: [String: Any]) -> (short: String, full: String) {
        let messages: [Any] = (status["messages"] as? [Any]) ?? []
        for m in messages {
            guard let pair = m as? [Any], pair.count >= 2, (pair[0] as? String) == "execution_error",
                  let info = pair[1] as? [String: Any] else { continue }
            let text = (info["exception_message"] as? String) ?? "Unknown error"
            let node = (info["node_type"] as? String) ?? ""
            let trace = ((info["traceback"] as? [String]) ?? []).joined()
            let short = (node.isEmpty ? "" : node + ": ") + text.trimmingCharacters(in: .whitespacesAndNewlines)
            return (String(short.prefix(500)), short + (trace.isEmpty ? "" : "\n\n" + trace))
        }
        return ("ComfyUI stopped with an error.", "\(status)")
    }

    /// One WebSocket message → progress / preview events for our prompt.
    static func handle(_ message: URLSessionWebSocketTask.Message, promptID: String, onEvent: (ComfyEvent) -> Void) {
        switch message {
        case .string(let text):
            guard let d = text.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let type = obj["type"] as? String else { return }
            let data = (obj["data"] as? [String: Any]) ?? [:]
            if let p = data["prompt_id"] as? String, p != promptID { return }
            switch type {
            case "execution_start":
                onEvent(.started)
            case "progress":
                let v = (data["value"] as? NSNumber)?.intValue ?? 0
                let m = (data["max"] as? NSNumber)?.intValue ?? 0
                if m > 0 { onEvent(.progress(step: v, total: m)) }
            default:
                break
            }
        case .data(let d):
            // Binary preview: 4 bytes event type (1 = preview image), 4 bytes format, image.
            guard d.count > 8 else { return }
            let b = [UInt8](d.prefix(4))
            let type = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
            if type == 1 { onEvent(.preview(d.subdata(in: (d.startIndex + 8)..<d.endIndex))) }
        @unknown default:
            break
        }
    }
}
