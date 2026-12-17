import Foundation
import UIKit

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
    /// Qwen Image Edit (diffusion model, text encoder, VAE, Lightning LoRA) when installed.
    var qwenUnet: String? = nil
    var qwenClip: String? = nil
    var qwenVae: String? = nil
    var qwenLightning: String? = nil
    var qwenNode: String? = nil
    /// IP-Adapter nodes (face reference) are installed.
    var ipAdapter: Bool? = nil
    /// The Fooocus inpaint patch nodes (comfyui-inpaint-nodes) are installed.
    var inpaintPatch: Bool? = nil
    /// Diffusion models / text encoders (Z-Image, Krea), the CLIPLoader types and which of
    /// the nodes those graphs need exist (nil = not read yet).
    var unets: [String]? = nil
    var clips: [String]? = nil
    var clipTypes: [String]? = nil
    var nodes: [String]? = nil
    /// The IP-Adapter Face files (ip-adapter-plus-face_sdxl_vit-h + CLIP-ViT-H-14 vision) are on the server.
    var ipAdapterFaceFiles: Bool? = nil

    /// IP-Adapter Face can run (nodes and files; files unknown on older lists = assume yes).
    var faceRefReady: Bool { ipAdapter == true && ipAdapterFaceFiles != false }

    /// Qwen Image 2.1 Turbo edit is installed (the old Qwen-Image-Edit nodes don't count).
    var qwenReady: Bool { qwenUnet != nil && qwenClip != nil && qwenVae != nil && qwenNode == "TextEncodeQwenImage21" }
}

/// Live events of one ComfyUI job.
enum ComfyEvent {
    /// Queued on the PC (its prompt id).
    case queued(String)
    case started
    case progress(step: Int, total: Int)
    /// This node of our prompt started running (stages of video jobs).
    case executing(String)
    /// A preview image (JPEG / PNG bytes) when ComfyUI sends previews.
    case preview(Data)
    /// No message from the PC for a long time (watchdog): prompt id, last status, idle seconds.
    case stuck(promptID: String, lastStatus: String, idle: Double)
}

/// One output picture on the PC (for /view).
struct ComfyFile: Sendable {
    let filename: String
    let subfolder: String
    let type: String
}

/// A finished PC job: its pictures and when it started / finished on the PC.
struct ComfyRunResult: Sendable {
    let promptID: String
    let files: [ComfyFile]
    let sent: Date
    let started: Date?
    /// The first sampling step (loading models ends here).
    var sampling: Date? = nil
    /// When ComfyUI accepted the job (POST /prompt answered).
    var queued: Date? = nil
    let finished: Date
}

/// Thread-safe "last time the PC said something", what it said, and the done signal.
final class ComfyActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()
    private var status = "queued"
    private var sampling = false
    private var startedAt: Date?
    private var done = false

    func touch(_ text: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        last = Date()
        if let t = text { status = t }
    }

    func markStarted() {
        lock.lock(); defer { lock.unlock() }
        if startedAt == nil { startedAt = Date() }
    }

    func markSampling() {
        lock.lock(); defer { lock.unlock() }
        sampling = true
        if samplingAt == nil { samplingAt = Date() }
    }

    private var samplingAt: Date?

    var samplingStarted: Date? {
        lock.lock(); defer { lock.unlock() }
        return samplingAt
    }

    func markDone() {
        lock.lock(); defer { lock.unlock() }
        done = true
    }

    /// Returns true once after the WebSocket said the job is done.
    func takeDone() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let d = done
        done = false
        return d
    }

    var idleSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(last)
    }

    var lastStatus: String {
        lock.lock(); defer { lock.unlock() }
        return status
    }

    var hasSampled: Bool {
        lock.lock(); defer { lock.unlock() }
        return sampling
    }

    var started: Date? {
        lock.lock(); defer { lock.unlock() }
        return startedAt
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
        await detectExtras(&out, all: all)
        return out
    }

    /// Qwen Image Edit (TextEncodeQwenImageEdit* + a "qwen_image" diffusion model, its text
    /// encoder and VAE, the Lightning LoRA) and IP-Adapter nodes.
    /// The file whose name (without folders) starts with `prefix`, preferring an int8 one.
    static func pick(_ files: [String], prefix: String) -> String? {
        let matches: [String] = files.filter { (($0 as NSString).lastPathComponent).lowercased().hasPrefix(prefix) }
        return matches.first { $0.lowercased().contains("int8") } ?? matches.first
    }

    private func detectExtras(_ out: inout ComfyLists, all: Any?) async {
        func exists(_ node: String) async -> Bool {
            if let a = all as? [String: Any] { return a[node] != nil }
            guard let one = try? await json("/object_info/\(node)", timeout: 10) as? [String: Any] else { return false }
            return one[node] != nil
        }
        // Qwen Image 2.1 Turbo edit: its own nodes and files (never the old Qwen-Image-Edit nodes).
        out.qwenNode = nil
        out.qwenLightning = nil
        // Diffusion models and text encoders (Qwen, Z-Image, Krea) and the CLIPLoader types.
        let unetInfo: Any? = try? await json("/object_info/UNETLoader", timeout: 10)
        let clipInfo: Any? = try? await json("/object_info/CLIPLoader", timeout: 10)
        let unets: [String] = unetInfo.map { ComfyClient.options($0, node: "UNETLoader", input: "unet_name") } ?? []
        let clips: [String] = clipInfo.map { ComfyClient.options($0, node: "CLIPLoader", input: "clip_name") } ?? []
        out.unets = unets
        out.clips = clips
        out.clipTypes = clipInfo.map { ComfyClient.options($0, node: "CLIPLoader", input: "type") } ?? []
        // The nodes the Z-Image / Krea graphs need (only when one of them is installed).
        if TurboModel.allCases.contains(where: { $0.installed(out) }) {
            var have: [String] = []
            for n in ["UNETLoader", "CLIPLoader", "VAELoader", "EmptySD3LatentImage", "KSampler", "CLIPTextEncode",
                      "VAEDecode", "ModelSamplingAuraFlow"] {
                if await exists(n) { have.append(n) }
            }
            out.nodes = have
        }
        if await exists("TextEncodeQwenImage21"), await exists("QwenImage21Cache") {
            out.qwenUnet = ComfyClient.pick(unets, prefix: "qwen_image_2.1_turbo")
            out.qwenClip = ComfyClient.pick(clips, prefix: "qwen3vl_8b")
            out.qwenVae = ComfyClient.pick(out.vaes, prefix: "qwen_image_2.1_vae")
            if out.qwenUnet != nil && out.qwenClip != nil && out.qwenVae != nil { out.qwenNode = "TextEncodeQwenImage21" }
        } else {
            out.qwenUnet = nil
            out.qwenClip = nil
            out.qwenVae = nil
        }
        out.inpaintPatch = await exists("INPAINT_LoadFooocusInpaint")
        let ip: Bool = await exists("IPAdapterUnifiedLoader")
        let face: Bool = ip ? true : await exists("IPAdapterFaceID")
        out.ipAdapter = ip || face
        if ip {
            let ipFiles: [String] = (try? await json("/object_info/IPAdapterModelLoader", timeout: 10))
                .map { ComfyClient.options($0, node: "IPAdapterModelLoader", input: "ipadapter_file") } ?? []
            let vision: [String] = (try? await json("/object_info/CLIPVisionLoader", timeout: 10))
                .map { ComfyClient.options($0, node: "CLIPVisionLoader", input: "clip_name") } ?? []
            let hasIP: Bool = ipFiles.contains { $0.lowercased().contains("ip-adapter-plus-face_sdxl_vit-h") }
            let hasVision: Bool = vision.contains { $0.lowercased().contains("clip-vit-h-14-laion2b-s32b-b79k") }
            out.ipAdapterFaceFiles = (ipFiles.isEmpty && vision.isEmpty) ? nil : (hasIP && hasVision)
        } else {
            out.ipAdapterFaceFiles = false
        }
    }

    // MARK: Jobs

    /// POST /upload/image (multipart). Returns the name to use in LoadImage.
    func upload(png: Data, name: String, temp: Bool = false) async throws -> String {
        let boundary = "MaceItAI-" + UUID().uuidString
        var body = Data()
        func add(_ s: String) { body.append(s.data(using: .utf8) ?? Data()) }
        let mime: String = name.lowercased().hasSuffix(".jpg") ? "image/jpeg" : "image/png"
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"\(name)\"\r\nContent-Type: \(mime)\r\n\r\n")
        body.append(png)
        add("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"overwrite\"\r\n\r\ntrue\r\n")
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"type\"\r\n\r\n\(temp ? "temp" : "input")\r\n--\(boundary)--\r\n")
        let (d, status) = try await data("/upload/image", method: "POST", body: body,
                                         contentType: "multipart/form-data; boundary=\(boundary)", timeout: 60)
        guard status == 200, let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let saved = obj["name"] as? String else {
            throw ComfyError(kind: .comfy, message: "The PC couldn't receive the picture (error \(status)).",
                             details: String(data: d.prefix(2000), encoding: .utf8) ?? "")
        }
        let sub = (obj["subfolder"] as? String) ?? ""
        let path = sub.isEmpty ? saved : sub + "/" + saved
        // Temp uploads (Cloud GPU): LoadImage reads them with the " [temp]" annotation.
        return temp ? path + " [temp]" : path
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
                    // A missing model: say which one instead of the raw list.
                    if let clear = ComfyModelCheck.friendly(detail, node: cls) {
                        return clear
                    }
                    parts.append("\(cls): \(detail)")
                }
            }
        }
        return parts.isEmpty ? nil : String(parts.joined(separator: " · ").prefix(600))
    }

    func interrupt() async {
        _ = try? await data("/interrupt", method: "POST", body: Data(), contentType: "application/json", timeout: 5)
    }

    /// Queues the graph and waits for it (old API): the original pictures.
    func run(_ graph: [String: Any], deleteAfter: Bool = false,
             onEvent: @escaping @Sendable (ComfyEvent) -> Void) async throws -> [Data] {
        let result = try await runJob(graph, previews: true, onEvent: onEvent)
        var out: [Data] = []
        for f in result.files { out.append(try await ComfyClient.original(self, f)) }
        if deleteAfter { await deleteHistory(result.promptID) }
        return out
    }

    /// POST /history {"delete": [id]}: the job leaves no trace on the server.
    func deleteHistory(_ id: String) async {
        let body = try? JSONSerialization.data(withJSONObject: ["delete": [id]])
        _ = try? await data("/history", method: "POST", body: body, contentType: "application/json", timeout: 8)
    }

    /// Queues the graph and waits for it. Live progress / previews over the WebSocket; the
    /// end is noticed at once from its "executing (node = null)" / "executed" message (the
    /// /history poll every 2 s is only a fallback). Watchdog: no message for 90 s (180 s
    /// before the first sampling step) → `.stuck` (then again every 90 s); it keeps waiting.
    func runJob(_ graph: [String: Any], previews: Bool,
                onEvent: @escaping @Sendable (ComfyEvent) -> Void) async throws -> ComfyRunResult {
        let clientID = UUID().uuidString
        let activity = ComfyActivity()
        var socket: URLSessionWebSocketTask? = nil
        if let ws = webSocketURL(clientID: clientID) {
            let task = URLSession.shared.webSocketTask(with: ws)
            task.resume()
            socket = task
            // The WebSocket must be open before the job is sent, or ComfyUI's
            // "execution_start" for it is missed (and "Waiting in queue" / "Loading models" are wrong).
            await ComfyClient.waitForSocket(task)
        }
        defer { socket?.cancel(with: .goingAway, reason: nil) }
        let sent = Date()
        let promptID = try await queue(graph, clientID: clientID)
        let queuedAt = Date()
        activity.touch("queued")
        onEvent(.queued(promptID))
        let listener: Task<Void, Never>? = socket.map { (task: URLSessionWebSocketTask) -> Task<Void, Never> in
            Task {
                while !Task.isCancelled {
                    guard let message = try? await task.receive() else { return }
                    ComfyClient.handle(message, promptID: promptID, previews: previews, activity: activity, onEvent: onEvent)
                }
            }
        }
        defer { listener?.cancel() }
        var failures = 0
        var ticks = 0
        var nextStuck: Double = 0
        while true {
            try await Task.sleep(nanoseconds: 250_000_000)
            ticks += 1
            let signalled = activity.takeDone()
            if signalled || ticks % 8 == 0 {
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
                            let files = ComfyClient.files(outputs)
                            guard !files.isEmpty else {
                                throw ComfyError(kind: .comfy, message: "The job finished but no picture came back (does the workflow have a SaveImage node?).")
                            }
                            return ComfyRunResult(promptID: promptID, files: files, sent: sent, started: activity.started,
                                                  sampling: activity.samplingStarted, queued: queuedAt, finished: Date())
                        }
                    }
                    failures = 0
                } catch let e as ComfyError where e.kind == .unreachable {
                    failures += 1
                    if failures >= 5 { throw e }
                }
            }
            // Watchdog.
            let idle = activity.idleSeconds
            let limit: Double = (activity.hasSampled ? 90 : 180) + nextStuck
            if idle > limit {
                onEvent(.stuck(promptID: promptID, lastStatus: activity.lastStatus, idle: idle))
                nextStuck += 90
            } else if idle < 5 {
                nextStuck = 0
            }
            if idle > RulesStore.shared.double("num.job.timeLimit") {
                throw ComfyError(kind: .timeout, message: "The PC didn't answer for 15 minutes, so the job was stopped.")
            }
        }
    }

    static func files(_ outputs: [String: Any]) -> [ComfyFile] {
        var all: [ComfyFile] = []
        for key in outputs.keys.sorted() {
            guard let o = outputs[key] as? [String: Any] else { continue }
            // Pictures under "images"; SaveVideo may use "videos" or "gifs".
            let images: [[String: Any]] = ["images", "videos", "gifs"].flatMap { (k: String) -> [[String: Any]] in
                (o[k] as? [[String: Any]]) ?? []
            }
            for f in images {
                guard let name = f["filename"] as? String else { continue }
                all.append(ComfyFile(filename: name, subfolder: (f["subfolder"] as? String) ?? "", type: (f["type"] as? String) ?? "output"))
            }
        }
        let saved = all.filter { $0.type == "output" }
        return saved.isEmpty ? all : saved
    }

    /// GET /view: the original PNG (preview nil) or a compressed quick preview ("webp;90").
    func download(_ f: ComfyFile, preview: String? = nil, timeout: TimeInterval = 60) async throws -> Data {
        var query: [URLQueryItem] = [URLQueryItem(name: "filename", value: f.filename),
                                     URLQueryItem(name: "subfolder", value: f.subfolder),
                                     URLQueryItem(name: "type", value: f.type)]
        if let p = preview { query.append(URLQueryItem(name: "preview", value: p)) }
        let (d, status) = try await data("/view", query: query, timeout: timeout)
        guard status == 200, !d.isEmpty else {
            throw ComfyError(kind: .bad, message: "The picture couldn't be downloaded (error \(status)).")
        }
        return d
    }

    /// The original full-quality picture, tried up to 4 times (1 + 3 retries).
    static func original(_ client: ComfyClient, _ f: ComfyFile) async throws -> Data {
        var lastError: Error = ComfyError(kind: .bad, message: "The full-quality picture couldn't be downloaded.")
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
            do {
                let d = try await client.download(f, preview: nil, timeout: 90)
                if UIImage(data: d) != nil { return d }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Takes a stuck job out of the queue (POST /queue {"delete": [id]}).
    func deleteFromQueue(_ id: String) async {
        let body = try? JSONSerialization.data(withJSONObject: ["delete": [id]])
        _ = try? await data("/queue", method: "POST", body: body, contentType: "application/json", timeout: 5)
    }

    /// ComfyUI-Manager's restart (POST, then GET as older versions use). True if accepted.
    func reboot() async -> Bool {
        if let (_, s) = try? await data("/api/manager/reboot", method: "POST", body: Data(), timeout: 8), (200...299).contains(s) {
            return true
        }
        if let (_, s) = try? await data("/api/manager/reboot", timeout: 8), (200...299).contains(s) { return true }
        return false
    }

    /// Waits until GET /system_stats answers again (after a restart), up to `seconds`.
    func waitUntilUp(seconds: Double) async -> Bool {
        let start = Date()
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        while Date().timeIntervalSince(start) < seconds {
            if (try? await systemStats()) != nil { return true }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        return false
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
    static func handle(_ message: URLSessionWebSocketTask.Message, promptID: String, previews: Bool,
                       activity: ComfyActivity, onEvent: (ComfyEvent) -> Void) {
        switch message {
        case .string(let text):
            guard let d = text.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let type = obj["type"] as? String else { activity.touch(); return }
            let data = (obj["data"] as? [String: Any]) ?? [:]
            if let p = data["prompt_id"] as? String, p != promptID { activity.touch(); return }
            let node: String = (data["node"] as? String) ?? ""
            activity.touch(node.isEmpty ? type : "\(type) (node \(node))")
            switch type {
            case "execution_start":
                activity.markStarted()
                onEvent(.started)
            case "progress":
                activity.markSampling()
                let v = (data["value"] as? NSNumber)?.intValue ?? 0
                let m = (data["max"] as? NSNumber)?.intValue ?? 0
                if m > 0 { onEvent(.progress(step: v, total: m)) }
            case "executing":
                // node = null: the whole job is done; a node: it runs (started, if missed).
                if data["node"] is NSNull || (data.keys.contains("node") && data["node"] == nil) {
                    activity.markDone()
                } else if !node.isEmpty {
                    activity.markStarted()
                    onEvent(.executing(node))
                }
            case "execution_cached":
                activity.markStarted()
            case "executed", "execution_success", "execution_error", "execution_interrupted":
                activity.markDone()
            default:
                break
            }
        case .data(let d):
            activity.touch()
            // Binary preview: 4 bytes event type (1 = preview image), 4 bytes format, image.
            guard previews, d.count > 8 else { return }
            let b = [UInt8](d.prefix(4))
            let type = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
            if type == 1 { onEvent(.preview(d.subdata(in: (d.startIndex + 8)..<d.endIndex))) }
        @unknown default:
            break
        }
    }
}

// MARK: WebSocket ready before sending

/// Resumes a continuation once (the pong or the time limit, whichever comes first).
final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Void, Never>?

    func set(_ c: CheckedContinuation<Void, Never>) {
        lock.lock(); cont = c; lock.unlock()
    }

    func fire() {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume()
    }
}

extension ComfyClient {
    /// Waits until the WebSocket answers a ping (the handshake is done), at most 3 s.
    static func waitForSocket(_ task: URLSessionWebSocketTask) async {
        let gate = OnceGate()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            gate.set(c)
            task.sendPing { (_: Error?) in gate.fire() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { gate.fire() }
        }
    }
}
