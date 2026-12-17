import Foundation

/// One file on the server (for POST /mace/delete).
struct ServerFile: Codable, Hashable {
    var filename: String
    var subfolder: String
    var type: String

    init(filename: String, subfolder: String, type: String) {
        self.filename = filename
        self.subfolder = subfolder
        self.type = type
    }

    init(_ f: ComfyFile) {
        self.init(filename: f.filename, subfolder: f.subfolder, type: f.type)
    }

    /// From an upload's LoadImage name ("sub/name.png [temp]" or "name.png").
    init(uploaded name: String) {
        var n = name
        var type = "input"
        if n.hasSuffix(" [temp]") { n = String(n.dropLast(7)); type = "temp" }
        if n.hasSuffix(" [input]") { n = String(n.dropLast(8)) }
        let ns = n as NSString
        self.init(filename: ns.lastPathComponent, subfolder: ns.deletingLastPathComponent, type: type)
    }

    var json: [String: Any] { ["filename": filename, "subfolder": subfolder, "type": type] }
}

/// Everything one job left on the server: outputs, uploads, prompt ids.
struct CleanupJob {
    var files: [ServerFile] = []
    var prompts: [String] = []

    mutating func add(_ f: ComfyFile) { files.append(ServerFile(f)) }
    mutating func addUpload(_ name: String) { files.append(ServerFile(uploaded: name)) }
    mutating func addPrompt(_ id: String) { if !prompts.contains(id) { prompts.append(id) } }
    var isEmpty: Bool { files.isEmpty && prompts.isEmpty }
}

/// Privacy: after a picture or video is fully saved on the phone, every file of its job is
/// deleted from the Cloud GPU (POST /mace/delete) and its prompts from /history. Failed
/// deletes are kept on the phone and retried before the next request to that server.
@MainActor
final class ServerCleanup {
    static let shared = ServerCleanup()

    private struct Pending: Codable {
        var server: String
        var files: [ServerFile]
        var prompts: [String]
        var ids: [String]
    }

    private let pendingKey = "cleanup.pending"
    private init() {}

    private var pending: [Pending] {
        get {
            guard let d = UserDefaults.standard.data(forKey: pendingKey),
                  let p = try? JSONDecoder().decode([Pending].self, from: d) else { return [] }
            return p
        }
        set {
            if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: pendingKey) }
        }
    }

    // MARK: Status (Info)

    /// "yes" / "pending" / "not supported" for a Gallery id or "v:<video id>".
    func status(_ id: String) -> String? { UserDefaults.standard.string(forKey: "cleanup.status." + id) }

    private func setStatus(_ s: String, ids: [String]) {
        for id in ids { UserDefaults.standard.set(s, forKey: "cleanup.status." + id) }
    }

    // MARK: Deleting

    /// Deletes the job's files and prompts (call only after everything is saved on the phone).
    /// `ids` = the Gallery ids / "v:<id>" whose Info shows the result.
    func finish(_ job: CleanupJob, client: ComfyClient, ids: [String]) async {
        guard !job.isEmpty else { return }
        let result = await delete(files: job.files, prompts: job.prompts, client: client)
        switch result {
        case .done: setStatus("yes", ids: ids)
        case .unsupported: setStatus("not supported", ids: ids)
        case .failed:
            setStatus("pending", ids: ids)
            var p = pending
            p.append(Pending(server: client.base.absoluteString, files: job.files, prompts: job.prompts, ids: ids))
            pending = Array(p.suffix(200))
        }
    }

    /// Retries the pending deletes for this server (before the next request to it).
    func flush(_ client: ComfyClient) async {
        let all = pending
        guard all.contains(where: { $0.server == client.base.absoluteString }) else { return }
        var keep: [Pending] = []
        for p in all {
            guard p.server == client.base.absoluteString else { keep.append(p); continue }
            switch await delete(files: p.files, prompts: p.prompts, client: client) {
            case .done: setStatus("yes", ids: p.ids)
            case .unsupported: setStatus("not supported", ids: p.ids)
            case .failed: keep.append(p)
            }
        }
        pending = keep
    }

    private enum Outcome { case done, unsupported, failed }

    private func delete(files: [ServerFile], prompts: [String], client: ComfyClient) async -> Outcome {
        var outcome: Outcome = .done
        if !files.isEmpty {
            let unique: [ServerFile] = Array(Set(files))
            let body = try? JSONSerialization.data(withJSONObject: ["files": unique.map { $0.json }])
            if let (_, code) = try? await client.data("/mace/delete", method: "POST", body: body,
                                                      contentType: "application/json", timeout: 15) {
                if code == 404 {
                    outcome = .unsupported      // server without the add-on: skipped silently
                } else if !(200...299).contains(code) {
                    outcome = .failed
                }
            } else {
                outcome = .failed
            }
        }
        if !prompts.isEmpty {
            let body = try? JSONSerialization.data(withJSONObject: ["delete": prompts])
            if let (_, code) = try? await client.data("/history", method: "POST", body: body,
                                                      contentType: "application/json", timeout: 10),
               (200...299).contains(code) {
                // done
            } else {
                outcome = .failed
            }
        }
        return outcome
    }
}

extension ComfyClient {
    /// Uploads, retrying once; the error is thrown after the second try (never an old file).
    func uploadRetrying(png: Data, name: String, temp: Bool) async throws -> String {
        let saved: String = try await uploadRetryingRaw(png: png, name: name, temp: temp)
        // Kept on the phone for Info › Edit & resend (the server deletes it after the job).
        SentJobStore.shared.noteUpload(name: saved, data: png)
        return saved
    }

    private func uploadRetryingRaw(png: Data, name: String, temp: Bool) async throws -> String {
        do {
            return try await upload(png: png, name: name, temp: temp)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try await Task.sleep(nanoseconds: 700_000_000)
            return try await upload(png: png, name: name, temp: temp)
        }
    }
}

extension ComfyClient {
    /// Runs a graph, downloads its originals and returns what it left on the server.
    func runCollecting(_ graph: [String: Any], onEvent: @escaping @Sendable (ComfyEvent) -> Void) async throws -> (datas: [Data], job: CleanupJob) {
        let result = try await runJob(graph, previews: false, onEvent: onEvent)
        var job = CleanupJob()
        job.addPrompt(result.promptID)
        var out: [Data] = []
        for f in result.files {
            job.add(f)
            out.append(try await ComfyClient.original(self, f))
        }
        return (out, job)
    }
}

// MARK: Downloads with progress (videos)

/// Reports bytes received while a download runs.
final class DownloadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var observation: NSKeyValueObservation?

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let report = onProgress
        observation = task.progress.observe(\.completedUnitCount) { (p: Progress, _: NSKeyValueObservedChange<Int64>) in
            report(p.completedUnitCount, p.totalUnitCount)
        }
    }
}

extension ComfyClient {
    /// GET /view for a finished file, reporting (bytes received, total bytes).
    func download(_ f: ComfyFile, timeout: TimeInterval, onProgress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> Data {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        parts?.path = "/view"
        parts?.queryItems = [URLQueryItem(name: "filename", value: f.filename), URLQueryItem(name: "subfolder", value: f.subfolder),
                             URLQueryItem(name: "type", value: f.type)]
        guard let url = parts?.url else { throw ComfyError(kind: .bad, message: "The download address isn't valid.") }
        let request = URLRequest(url: url, timeoutInterval: timeout)
        let delegate = DownloadProgressDelegate(onProgress: onProgress)
        let (fileURL, response) = try await URLSession.shared.download(for: request, delegate: delegate)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ComfyError(kind: .bad, message: "The video couldn't be downloaded.")
        }
        return try Data(contentsOf: fileURL)
    }
}
