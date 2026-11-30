import Foundation

/// The two upscalers the app can download itself (official Real-ESRGAN GitHub releases).
struct BuiltInUpscaler: Identifiable, Hashable {
    let id: String
    /// Shown on the card, e.g. "Real-ESRGAN x4plus".
    let title: String
    /// "realistic" / "anime".
    let kind: String
    /// File name without extension; also how an installed copy is recognised.
    let fileBase: String
    let url: URL
    /// Approximate size for the card ("64 MB").
    let sizeText: String
    /// Anything smaller than this is an error page, not the model.
    let minimumBytes: Int64

    static let all: [BuiltInUpscaler] = [
        BuiltInUpscaler(
            id: "realesrgan-x4plus",
            title: "Real-ESRGAN x4plus",
            kind: "realistic",
            fileBase: "RealESRGAN_x4plus",
            // Official release asset (xinntao/Real-ESRGAN, v0.1.0).
            url: URL(string: "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.0/RealESRGAN_x4plus.pth")!,
            sizeText: "64 MB",
            minimumBytes: 40_000_000),
        BuiltInUpscaler(
            id: "realesrgan-x4plus-anime6b",
            title: "Real-ESRGAN x4plus Anime 6B",
            kind: "anime",
            fileBase: "RealESRGAN_x4plus_anime_6B",
            // Official release asset (xinntao/Real-ESRGAN, v0.2.2.4).
            url: URL(string: "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.2.4/RealESRGAN_x4plus_anime_6B.pth")!,
            sizeText: "17 MB",
            minimumBytes: 10_000_000)
    ]
}

/// Downloads a built-in upscaler with progress, then imports it like a picked file
/// (read safely, converted once, stored in the app). After that it works offline.
@MainActor
final class UpscalerDownloader: ObservableObject {
    static let shared = UpscalerDownloader()

    enum State: Equatable {
        case downloading(Double)   // 0…1 (0 while the size is unknown)
        case preparing
        case failed(String)
    }

    @Published private(set) var states: [String: State] = [:]

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var taskOwners: [Int: String] = [:]
    private weak var models: ModelStore?
    private let delegate = UpscalerDownloadDelegate()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }()

    private init() {
        delegate.owner = self
    }

    func isBusy(_ item: BuiltInUpscaler) -> Bool {
        switch states[item.id] {
        case .downloading?, .preparing?: return true
        default: return false
        }
    }

    func start(_ item: BuiltInUpscaler, models: ModelStore) {
        guard !isBusy(item) else { return }
        self.models = models
        states[item.id] = .downloading(0)
        let task = session.downloadTask(with: item.url)
        tasks[item.id] = task
        taskOwners[task.taskIdentifier] = item.id
        task.resume()
    }

    func cancel(_ item: BuiltInUpscaler) {
        tasks[item.id]?.cancel()
        tasks[item.id] = nil
        states[item.id] = nil
    }

    func dismissError(_ item: BuiltInUpscaler) {
        states[item.id] = nil
    }

    // MARK: Callbacks (always on the main actor)

    fileprivate func progress(task: Int, fraction: Double) {
        guard let id = taskOwners[task], case .downloading? = states[id] else { return }
        states[id] = .downloading(fraction)
    }

    fileprivate func finished(task: Int, file: URL?, error: String?) {
        guard let id = taskOwners[task] else {
            if let f = file { try? FileManager.default.removeItem(at: f) }
            return
        }
        taskOwners[task] = nil
        tasks[id] = nil
        guard let item = BuiltInUpscaler.all.first(where: { $0.id == id }) else { return }
        if let error = error {
            if let f = file { try? FileManager.default.removeItem(at: f) }
            // A cancelled download simply disappears (cancel already cleared the state).
            if states[id] != nil { states[id] = .failed(error) }
            return
        }
        guard let file = file else {
            states[id] = .failed("The download didn't finish.")
            return
        }
        let size = AppPaths.sizeOfItem(at: file)
        if size < item.minimumBytes {
            try? FileManager.default.removeItem(at: file)
            states[id] = .failed("The download was incomplete (\(AppPaths.formatBytes(size))). Check your connection and try again.")
            return
        }
        states[id] = .preparing
        Task { [weak self] in
            let outcome: ModelImporter.Outcome = await Task.detached(priority: .userInitiated) { () -> ModelImporter.Outcome in
                let result = ModelImporter.importPthUpscaler(at: file, progress: nil)
                try? FileManager.default.removeItem(at: file)
                return result
            }.value
            self?.imported(item, outcome: outcome)
        }
    }

    private func imported(_ item: BuiltInUpscaler, outcome: ModelImporter.Outcome) {
        switch outcome {
        case .upscaler(var up):
            up.name = item.fileBase
            up.customName = item.title
            models?.addUpscaler(up)
            states[item.id] = nil
        case .rejected(_, let reason):
            states[item.id] = .failed(reason)
        default:
            states[item.id] = .failed("The downloaded file couldn't be used.")
        }
    }
}

/// URLSession callbacks (background queue) forwarded to the main actor.
final class UpscalerDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var owner: UpscalerDownloader?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        let id = downloadTask.taskIdentifier
        let owner = self.owner
        Task { @MainActor in owner?.progress(task: id, fraction: fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        let owner = self.owner
        // The temporary file is deleted when this returns, so move it now.
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let code = http.statusCode
            Task { @MainActor in owner?.finished(task: id, file: nil, error: "The server answered with error \(code). Try again later, or download the .pth in Safari and use Import File.") }
            return
        }
        let dest = AppPaths.importScratch.appendingPathComponent(UUID().uuidString + ".pth")
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            Task { @MainActor in owner?.finished(task: id, file: dest, error: nil) }
        } catch {
            let message = "Couldn't save the download: \(error.localizedDescription)"
            Task { @MainActor in owner?.finished(task: id, file: nil, error: message) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error else { return }   // success is handled in didFinishDownloadingTo
        let id = task.taskIdentifier
        let owner = self.owner
        let nsError = error as NSError
        let message: String
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            message = "Cancelled."
        } else if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorNotConnectedToInternet {
            message = "No internet connection. Connect and try again, or use Import File."
        } else {
            message = "Download failed: \(error.localizedDescription)"
        }
        Task { @MainActor in owner?.finished(task: id, file: nil, error: message) }
    }
}
