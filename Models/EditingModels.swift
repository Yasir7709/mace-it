import Foundation
import SwiftUI

/// Repaint / Extend engine: Inpaint Pro (Fooocus patch, experimental) or Standard.
enum EditEngine: String {
    case inpaintPro, standard

    var title: String { self == .inpaintPro ? "Inpaint Pro" : "Standard" }
}

/// The EDITING section of Models: built-in editing add-ons (like the upscalers). For now
/// Inpaint Pro (Fooocus inpaint v2.6, lllyasviel/fooocus_inpaint): a patch added on top of
/// the selected SDXL model for Repaint and Extend only. Never listed as an Imagine model.
@MainActor
final class EditingModels: ObservableObject {
    static let shared = EditingModels()

    static let jobID = "editing:inpaintpro"
    static let title = "Inpaint Pro (Fooocus)"
    static let sizeText = "~1.3 GB"
    private static let repo = "https://huggingface.co/lllyasviel/fooocus_inpaint/resolve/main/"
    private static let marker = ".mace-complete"
    private static let choiceKey = "edit.engine"

    /// The person tapped Inpaint Pro on the chip before it was installed: select it when done.
    private var selectWhenDone = false

    @Published private(set) var installed: Bool = false
    @Published private(set) var choice: EditEngine

    nonisolated static var folder: URL {
        let url = AppPaths.modelsFolder.appendingPathComponent("Editing/fooocus_inpaint", isDirectory: true)
        AppPaths.ensureDirectory(url)
        return url
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: EditingModels.choiceKey).flatMap(EditEngine.init(rawValue:))
        choice = saved ?? .inpaintPro
        refresh()
        DownloadManager.shared.register(kind: "editing") { [weak self] (job: DownloadJob) async -> String? in
            guard let self = self else { return "The app isn't ready yet. Tap Resume." }
            return await self.finish(job)
        }
    }

    func refresh() {
        let fm = FileManager.default
        let f = EditingModels.folder
        installed = fm.fileExists(atPath: f.appendingPathComponent(EditingModels.marker).path)
            && fm.fileExists(atPath: f.appendingPathComponent(InpaintPro.headFile).path)
            && fm.fileExists(atPath: f.appendingPathComponent(InpaintPro.patchFile).path)
    }

    /// The engine a Repaint / Extend job will really use.
    var effective: EditEngine { installed && choice == .inpaintPro ? .inpaintPro : .standard }

    func select(_ engine: EditEngine) {
        choice = engine
        UserDefaults.standard.set(engine.rawValue, forKey: EditingModels.choiceKey)
    }

    func download(selectAfter: Bool = false) {
        selectWhenDone = selectWhenDone || selectAfter
        let items: [DownloadItem] = [
            DownloadItem(url: URL(string: EditingModels.repo + InpaintPro.headFile)!, relativePath: InpaintPro.headFile, size: 0),
            DownloadItem(url: URL(string: EditingModels.repo + InpaintPro.patchFile)!, relativePath: InpaintPro.patchFile, size: 0)
        ]
        let job = DownloadJob(id: EditingModels.jobID, kind: "editing", title: EditingModels.title,
                              destination: EditingModels.folder.path, items: items)
        DownloadManager.shared.start(job)
    }

    func pause() { DownloadManager.shared.pause(EditingModels.jobID) }
    func resume() { DownloadManager.shared.resume(EditingModels.jobID) }
    func cancel() { DownloadManager.shared.cancel(EditingModels.jobID) }

    func delete() {
        try? FileManager.default.removeItem(at: EditingModels.folder)
        try? FileManager.default.removeItem(at: AppPaths.modelsFolder.appendingPathComponent("Editing/patched", isDirectory: true))
        refresh()
    }

    private func finish(_ job: DownloadJob) -> String? {
        let f = job.destinationURL
        let patchSize = AppPaths.sizeOfItem(at: f.appendingPathComponent(InpaintPro.patchFile))
        let headSize = AppPaths.sizeOfItem(at: f.appendingPathComponent(InpaintPro.headFile))
        guard patchSize > 500_000_000, headSize > 10_000 else {
            return "The download was incomplete. Tap Resume to try again."
        }
        FileManager.default.createFile(atPath: f.appendingPathComponent(EditingModels.marker).path, contents: Data())
        refresh()
        if selectWhenDone || UserDefaults.standard.string(forKey: EditingModels.choiceKey) == nil {
            select(.inpaintPro)
        }
        selectWhenDone = false
        return nil
    }
}
