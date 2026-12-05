import Foundation

/// One file of a download.
struct DownloadItem: Codable, Hashable {
    var url: URL
    /// Path inside the job's destination folder.
    var relativePath: String
    /// Expected size in bytes (0 = unknown until the server answers).
    var size: Int64
    /// Login to add when the request is made ("hf" / "civitai"); the secret itself is
    /// read from the Keychain then, never saved here.
    var auth: String? = nil
}

/// A download of one or more files (a chat model, an upscaler…). Saved to disk, so it
/// continues after the app restarts (finished files are kept; the current file restarts
/// unless it was paused, then it resumes where it stopped).
struct DownloadJob: Codable, Identifiable {
    let id: String
    /// What to do when it's done ("chat", "upscaler").
    var kind: String
    var title: String
    var destination: String
    var items: [DownloadItem]
    var done: [Int] = []
    var paused: Bool = false
    var error: String? = nil

    var destinationURL: URL { URL(fileURLWithPath: destination, isDirectory: true) }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    var doneBytes: Int64 {
        done.reduce(0) { (sum: Int64, i: Int) -> Int64 in i < items.count ? sum + items[i].size : sum }
    }
}

/// Live numbers for the UI.
struct DownloadProgress: Equatable {
    var downloaded: Int64
    var total: Int64
    var bytesPerSecond: Double
    var paused: Bool
    var error: String?
    /// All files are there; the app is checking / converting them.
    var finishing: Bool = false

    var fraction: Double { total > 0 ? min(1, Double(downloaded) / Double(total)) : 0 }

    /// "1.8 / 4.3 GB · 12.4 MB/s · 3 min left"
    var text: String {
        var parts: [String] = []
        if total > 0 {
            parts.append("\(DownloadProgress.size(downloaded, unitOf: total)) / \(DownloadProgress.size(total, unitOf: total))")
        } else {
            parts.append(DownloadProgress.size(downloaded, unitOf: downloaded))
        }
        if finishing { parts.append("preparing…"); return parts.joined(separator: " · ") }
        if paused { parts.append("paused"); return parts.joined(separator: " · ") }
        if bytesPerSecond > 1 {
            parts.append(String(format: "%.1f MB/s", bytesPerSecond / 1_000_000))
            if total > downloaded {
                parts.append(DownloadProgress.timeLeft(Double(total - downloaded) / bytesPerSecond))
            }
        } else {
            parts.append("starting…")
        }
        return parts.joined(separator: " · ")
    }

    static func size(_ bytes: Int64, unitOf reference: Int64) -> String {
        let b = Double(bytes)
        if reference >= 1_000_000_000 { return String(format: "%.1f GB", b / 1e9) }
        return String(format: "%.0f MB", b / 1e6)
    }

    static func timeLeft(_ seconds: Double) -> String {
        if seconds < 60 { return "\(max(1, Int(seconds))) s left" }
        if seconds < 3600 { return "\(Int((seconds / 60).rounded())) min left" }
        return String(format: "%.1f h left", seconds / 3600)
    }
}

/// Runs every built-in download with sizes, speed, time left, pause and resume.
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var progress: [String: DownloadProgress] = [:]

    /// Called when all files of a job are there; returns an error message or nil.
    typealias Finisher = (DownloadJob) async -> String?
    private var finishers: [String: Finisher] = [:]

    private var jobs: [String: DownloadJob] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var taskOwner: [Int: (job: String, index: Int)] = [:]
    private var currentBytes: [String: Int64] = [:]
    private var speedSample: [String: (time: Date, bytes: Int64)] = [:]
    private var speed: [String: Double] = [:]
    private let delegate = DownloadDelegate()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }()

    private static var folder: URL {
        let url = AppPaths.applicationSupport.appendingPathComponent("Downloads", isDirectory: true)
        AppPaths.ensureDirectory(url)
        return url
    }

    private static var jobsURL: URL { folder.appendingPathComponent("jobs.json") }

    private init() {
        delegate.owner = self
        if let data = try? Data(contentsOf: DownloadManager.jobsURL),
           let saved = try? JSONDecoder().decode([DownloadJob].self, from: data) {
            for var job in saved {
                // After a restart everything waits for "Resume".
                job.paused = true
                jobs[job.id] = job
            }
            for id in jobs.keys { publish(id) }
        }
    }

    /// The code that finishes a kind of download (e.g. the chat model store).
    func register(kind: String, finisher: @escaping Finisher) {
        finishers[kind] = finisher
    }

    func has(_ id: String) -> Bool { jobs[id] != nil }

    // MARK: Control

    func start(_ job: DownloadJob) {
        if jobs[job.id] != nil {
            resume(job.id)
            return
        }
        var j = job
        j.paused = false
        j.error = nil
        jobs[j.id] = j
        save()
        next(j.id)
    }

    func pause(_ id: String) {
        guard var job = jobs[id] else { return }
        job.paused = true
        jobs[id] = job
        save()
        if let task = tasks[id] {
            let file = resumeURL(id)
            task.cancel(byProducingResumeData: { (data: Data?) in
                if let d = data { try? d.write(to: file, options: .atomic) }
            })
        }
        tasks[id] = nil
        speed[id] = 0
        publish(id)
    }

    func resume(_ id: String) {
        guard var job = jobs[id] else { return }
        job.paused = false
        job.error = nil
        jobs[id] = job
        save()
        publish(id)
        if tasks[id] == nil { next(id) }
    }

    /// Stops and removes the download (finished files are deleted).
    func cancel(_ id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        // All partial files go: the job's folder only ever holds this download.
        if let job = jobs[id] { try? FileManager.default.removeItem(at: job.destinationURL) }
        try? FileManager.default.removeItem(at: resumeURL(id))
        jobs[id] = nil
        progress[id] = nil
        currentBytes[id] = nil
        save()
    }

    // MARK: Running

    private func next(_ id: String) {
        guard let job = jobs[id], !job.paused else { return }
        guard let index = job.items.indices.first(where: { !job.done.contains($0) }) else {
            finish(id)
            return
        }
        let item = job.items[index]
        let task: URLSessionDownloadTask
        if let data = try? Data(contentsOf: resumeURL(id)) {
            task = session.downloadTask(withResumeData: data)
            try? FileManager.default.removeItem(at: resumeURL(id))
        } else {
            currentBytes[id] = 0
            task = session.downloadTask(with: LinkAuth.request(item.url, auth: item.auth))
        }
        tasks[id] = task
        taskOwner[task.taskIdentifier] = (id, index)
        speedSample[id] = (Date(), currentBytes[id] ?? 0)
        publish(id)
        task.resume()
    }

    private func finish(_ id: String) {
        guard let job = jobs[id] else { return }
        progress[id]?.finishing = true
        Task { [weak self] in
            let error: String? = await self?.finishers[job.kind]?(job) ?? "Nothing handles this download."
            guard let self = self else { return }
            if let e = error {
                var failed = job
                failed.error = e
                failed.paused = true
                self.jobs[id] = failed
                self.save()
                self.publish(id)
            } else {
                self.jobs[id] = nil
                self.progress[id] = nil
                self.save()
            }
        }
    }

    // MARK: Callbacks (main actor)

    fileprivate func wrote(task: Int, total: Int64, expected: Int64) {
        guard let owner = taskOwner[task], var job = jobs[owner.job] else { return }
        currentBytes[owner.job] = total
        if expected > 0 && job.items[owner.index].size != expected {
            job.items[owner.index].size = expected
            jobs[owner.job] = job
        }
        let now = Date()
        if let sample = speedSample[owner.job], now.timeIntervalSince(sample.time) >= 0.7 {
            let instant = Double(total - sample.bytes) / now.timeIntervalSince(sample.time)
            let old = speed[owner.job] ?? instant
            speed[owner.job] = instant > 0 ? old * 0.6 + instant * 0.4 : old
            speedSample[owner.job] = (now, total)
            publish(owner.job)
        }
    }

    fileprivate func finished(task: Int, file: URL?, error: String?) {
        guard let owner = taskOwner[task] else {
            if let f = file { try? FileManager.default.removeItem(at: f) }
            return
        }
        taskOwner[task] = nil
        tasks[owner.job] = nil
        guard var job = jobs[owner.job] else { return }
        if let e = error {
            if job.paused { publish(owner.job); return }   // paused on purpose
            job.error = e
            job.paused = true
            jobs[owner.job] = job
            save()
            publish(owner.job)
            return
        }
        guard let file = file else { return }
        let dest = job.destinationURL.appendingPathComponent(job.items[owner.index].relativePath)
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: file, to: dest)
        } catch {
            job.error = "Couldn't save the file: \(error.localizedDescription)"
            job.paused = true
            jobs[owner.job] = job
            save()
            publish(owner.job)
            return
        }
        let size = AppPaths.sizeOfItem(at: dest)
        if size > 0 { job.items[owner.index].size = size }
        job.done.append(owner.index)
        jobs[owner.job] = job
        currentBytes[owner.job] = 0
        save()
        publish(owner.job)
        next(owner.job)
    }

    fileprivate func saveResumeData(task: Int, data: Data) {
        guard let owner = taskOwner[task] else { return }
        try? data.write(to: resumeURL(owner.job), options: .atomic)
    }

    // MARK: Helpers

    private func publish(_ id: String) {
        guard let job = jobs[id] else { progress[id] = nil; return }
        let current: Int64 = tasks[id] != nil ? (currentBytes[id] ?? 0) : 0
        progress[id] = DownloadProgress(downloaded: job.doneBytes + current, total: job.totalBytes,
                                        bytesPerSecond: job.paused ? 0 : (speed[id] ?? 0),
                                        paused: job.paused, error: job.error,
                                        finishing: progress[id]?.finishing ?? false)
    }

    private func resumeURL(_ id: String) -> URL {
        let safe = id.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return DownloadManager.folder.appendingPathComponent(safe + ".resume")
    }

    private func save() {
        let list = Array(jobs.values)
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: DownloadManager.jobsURL, options: .atomic)
        }
    }
}

/// URLSession callbacks (background queue) forwarded to the main actor.
final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var owner: DownloadManager?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        let owner = self.owner
        Task { @MainActor in owner?.wrote(task: id, total: totalBytesWritten, expected: totalBytesExpectedToWrite) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        let owner = self.owner
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let code = http.statusCode
            let host: String? = downloadTask.originalRequest?.url?.host
            let message: String
            switch code {
            case 401, 403: message = LinkAuth.deniedMessage(host: host)
            case 404: message = "The file wasn't found on the server (it may have been removed or renamed)."
            default: message = "The server answered with error \(code)."
            }
            Task { @MainActor in owner?.finished(task: id, file: nil, error: message) }
            return
        }
        // The temporary file is deleted when this returns, so move it now.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: temp)
            Task { @MainActor in owner?.finished(task: id, file: temp, error: nil) }
        } catch {
            let message = "Couldn't save the download: \(error.localizedDescription)"
            Task { @MainActor in owner?.finished(task: id, file: nil, error: message) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error else { return }
        let id = task.taskIdentifier
        let owner = self.owner
        let ns = error as NSError
        if let data = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            Task { @MainActor in owner?.saveResumeData(task: id, data: data) }
        }
        let message: String
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
            message = "Paused."
        } else if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorNotConnectedToInternet {
            message = "No internet connection. Tap Resume when you're online."
        } else {
            message = "Download stopped: \(error.localizedDescription). Tap Resume to continue."
        }
        Task { @MainActor in owner?.finished(task: id, file: nil, error: message) }
    }
}
