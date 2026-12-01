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

/// Downloads a built-in upscaler through the DownloadManager (sizes, speed, pause/resume),
/// then imports it like a picked file (read safely, converted once). Works offline after.
@MainActor
final class UpscalerDownloader: ObservableObject {
    static let shared = UpscalerDownloader()

    private weak var models: ModelStore?

    private init() {
        DownloadManager.shared.register(kind: "upscaler") { [weak self] (job: DownloadJob) async -> String? in
            guard let self = self else { return "The app isn't ready yet. Tap Resume." }
            return await self.finish(job)
        }
    }

    static func jobID(_ item: BuiltInUpscaler) -> String { "upscaler:" + item.id }

    /// Called at start-up so downloads finished after a restart can be added.
    func connect(_ models: ModelStore) {
        self.models = models
    }

    func start(_ item: BuiltInUpscaler, models: ModelStore) {
        self.models = models
        let folder = AppPaths.importScratch.appendingPathComponent("upscaler-" + item.id, isDirectory: true)
        let job = DownloadJob(id: UpscalerDownloader.jobID(item), kind: "upscaler", title: item.title,
                              destination: folder.path,
                              items: [DownloadItem(url: item.url, relativePath: item.fileBase + ".pth", size: 0)])
        DownloadManager.shared.start(job)
    }

    func pause(_ item: BuiltInUpscaler) { DownloadManager.shared.pause(UpscalerDownloader.jobID(item)) }
    func resume(_ item: BuiltInUpscaler) { DownloadManager.shared.resume(UpscalerDownloader.jobID(item)) }
    func cancel(_ item: BuiltInUpscaler) { DownloadManager.shared.cancel(UpscalerDownloader.jobID(item)) }

    /// The .pth is there: check it, convert it and add it to the Upscalers.
    private func finish(_ job: DownloadJob) async -> String? {
        guard let item = BuiltInUpscaler.all.first(where: { UpscalerDownloader.jobID($0) == job.id }),
              let file = job.items.first.map({ job.destinationURL.appendingPathComponent($0.relativePath) }) else {
            return "Unknown download."
        }
        let size = AppPaths.sizeOfItem(at: file)
        if size < item.minimumBytes {
            try? FileManager.default.removeItem(at: job.destinationURL)
            return "The download was incomplete (\(AppPaths.formatBytes(size))). Tap Resume to try again."
        }
        guard let models = models else { return "Open the Models screen and tap Resume to finish." }
        let outcome: ModelImporter.Outcome = await Task.detached(priority: .userInitiated) { () -> ModelImporter.Outcome in
            ModelImporter.importPthUpscaler(at: file, progress: nil)
        }.value
        try? FileManager.default.removeItem(at: job.destinationURL)
        switch outcome {
        case .upscaler(var up):
            up.name = item.fileBase
            up.customName = item.title
            models.addUpscaler(up)
            return nil
        case .rejected(_, let reason):
            return reason
        default:
            return "The downloaded file couldn't be used."
        }
    }
}
