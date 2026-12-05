import Foundation

/// "Add from link" (Models, both tabs): looks a Hugging Face / Civitai link up, shows a
/// confirm card, downloads only the needed file(s) through the DownloadManager (sizes,
/// speed, pause / resume, resume after a restart, cancel deletes partial files), then
/// imports and converts it automatically into the right section.
@MainActor
final class LinkImportStore: ObservableObject {
    static let shared = LinkImportStore()

    @Published private(set) var checking: Bool = false
    @Published private(set) var checkingText: String = ""
    /// The confirm card (nil = closed).
    @Published var plan: LinkPlan?
    /// Saved info about running "link:" downloads (title, kind, trigger words).
    @Published private(set) var infos: [String: LinkJobInfo] = [:]

    private weak var models: ModelStore?
    private var task: Task<Void, Never>?

    private static var infoURL: URL {
        let folder = AppPaths.applicationSupport.appendingPathComponent("Downloads", isDirectory: true)
        AppPaths.ensureDirectory(folder)
        return folder.appendingPathComponent("link-jobs.json")
    }

    private init() {
        if let data = try? Data(contentsOf: LinkImportStore.infoURL),
           let saved = try? JSONDecoder().decode([LinkJobInfo].self, from: data) {
            for i in saved { infos[i.jobID] = i }
        }
        DownloadManager.shared.register(kind: "link") { [weak self] (job: DownloadJob) async -> String? in
            guard let self = self else { return "The app isn't ready yet. Tap Resume." }
            return await self.finish(job)
        }
    }

    /// Called at start-up so downloads finished after a restart can be added.
    func connect(_ models: ModelStore) {
        self.models = models
    }

    /// Running "link:" downloads, newest last.
    func jobIDs(in progress: [String: DownloadProgress]) -> [String] {
        progress.keys.filter { $0.hasPrefix("link:") }.sorted()
    }

    // MARK: Checking a link

    func add(_ text: String) {
        guard !checking else { return }
        guard let source = LinkParser.parse(text) else {
            PopupCenter.shared.notice("That link isn't supported",
                                      message: "Paste a Hugging Face name (owner/repo) or link (huggingface.co/…), or a Civitai model link (civitai.com/models/…).")
            return
        }
        checking = true
        checkingText = "Looking up \(source.display)…"
        task = Task { [weak self] in
            let step: LinkInspector.Step = { (s: String) in
                Task { @MainActor [weak self] in
                    if self?.checking == true { self?.checkingText = s }
                }
            }
            let result: Result<LinkPlan, Error>
            do {
                result = .success(try await LinkInspector.inspect(source, step: step))
            } catch {
                result = .failure(error)
            }
            guard let self = self, !Task.isCancelled else { return }
            self.checking = false
            self.checkingText = ""
            self.task = nil
            switch result {
            case .success(let p):
                if case .unsupported(let why) = p.kind {
                    PopupCenter.shared.notice("Can't use “\(p.title)”", message: why)
                } else {
                    Haptics.light()
                    self.plan = p
                }
            case .failure(let e):
                if let problem = e as? LinkInspector.Problem {
                    PopupCenter.shared.notice(problem.title, message: problem.message)
                } else {
                    PopupCenter.shared.notice("Couldn't check the link", message: e.localizedDescription)
                }
            }
        }
    }

    func stopChecking() {
        task?.cancel()
        task = nil
        checking = false
        checkingText = ""
    }

    // MARK: Downloading

    /// Starts the download the confirm card asked for. Returns the kind (to show its tab).
    @discardableResult
    func confirm(_ plan: LinkPlan, selected: String?, bits: Int) -> LinkKind {
        var p = plan
        if let s = selected { p.selected = s }
        let kind = p.effectiveKind
        self.plan = nil
        switch kind {
        case .chat:
            startChat(p)
        case .inpaintPro:
            if EditingModels.shared.installed {
                PopupCenter.shared.notice("Already added", message: "Inpaint Pro is already in Models › Editing.")
            } else {
                EditingModels.shared.download()
            }
        case .unsupported(let why):
            PopupCenter.shared.notice("Can't use this file", message: why)
        default:
            if kind == .sdxl { UserDefaults.standard.set(String(bits), forKey: SDXLConverter.choiceKey) }
            startFile(p, kind: kind)
        }
        return kind
    }

    private func startChat(_ p: LinkPlan) {
        guard let repo = p.repo else { return }
        if ChatModelStore.shared.isInstalled(repo) {
            PopupCenter.shared.notice("Already added", message: "“\(repo)” is already in Chat models.")
            return
        }
        let items: [DownloadItem] = p.files.map { (f: LinkFile) -> DownloadItem in
            DownloadItem(url: f.url, relativePath: f.path, size: f.size, auth: p.auth)
        }
        ChatModelStore.shared.remoteSizes[repo] = p.downloadBytes
        let job = DownloadJob(id: ChatModelStore.jobID(repo), kind: "chat", title: repo,
                              destination: ChatModelStore.directory(for: repo).path, items: items)
        DownloadManager.shared.start(job)
    }

    private func startFile(_ p: LinkPlan, kind: LinkKind) {
        guard let file = p.selectedFile else { return }
        let id = "link:" + UUID().uuidString.prefix(8).lowercased()
        let folder = AppPaths.importScratch.appendingPathComponent(id.replacingOccurrences(of: ":", with: "-"), isDirectory: true)
        // The file keeps its own name (the importer reads the extension and the name).
        var name = (file.path as NSString).lastPathComponent
        if (name as NSString).pathExtension.isEmpty { name += kind == .coreML ? ".zip" : ".safetensors" }
        let item = DownloadItem(url: file.url, relativePath: name, size: file.size, auth: p.auth)
        let info = LinkJobInfo(jobID: id, title: p.title, kindTitle: kind.title, triggerWords: p.triggerWords,
                               baseModel: p.baseModel, fileName: name)
        infos[id] = info
        saveInfos()
        DownloadManager.shared.start(DownloadJob(id: id, kind: "link", title: p.title, destination: folder.path, items: [item]))
    }

    func pause(_ id: String) { DownloadManager.shared.pause(id) }
    func resume(_ id: String) { DownloadManager.shared.resume(id) }

    /// Stops it and deletes the partial files.
    func cancel(_ id: String) {
        DownloadManager.shared.cancel(id)
        infos[id] = nil
        saveInfos()
    }

    /// All files are there: import (and convert) it like a picked file.
    private func finish(_ job: DownloadJob) async -> String? {
        guard let models = models else { return "Open the Models screen and tap Resume to finish." }
        guard let item = job.items.first else { return "Unknown download." }
        let file = job.destinationURL.appendingPathComponent(item.relativePath)
        let size = AppPaths.sizeOfItem(at: file)
        guard size > 1000 else {
            try? FileManager.default.removeItem(at: job.destinationURL)
            return "The download was empty. Tap Resume to try again."
        }
        let info = infos[job.id]
        await models.importDownloaded(file, name: info?.title, triggerWords: info?.triggerWords ?? [],
                                      baseModel: info?.baseModel ?? "")
        try? FileManager.default.removeItem(at: job.destinationURL)
        infos[job.id] = nil
        saveInfos()
        return nil
    }

    private func saveInfos() {
        if let data = try? JSONEncoder().encode(Array(infos.values)) {
            try? data.write(to: LinkImportStore.infoURL, options: .atomic)
        }
    }
}
