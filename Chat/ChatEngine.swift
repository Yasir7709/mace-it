import Foundation
import MLX
import MLXLMCommon
import MLXLLM
import MLXVLM
import Hub
import CoreImage
import os

// The only file that talks to mlx-swift-lm (MLXLLM / MLXLMCommon), so its type names
// (Chat, Message, ModelContainer, …) never clash with the app's own types.

/// One turn sent to the chat model.
struct ChatTurn: Sendable {
    enum Role: Sendable { case system, user, assistant }
    let role: Role
    let content: String
    /// Photos sent with this turn (vision models only).
    var images: [URL] = []
}

/// A chat model downloaded into the app.
struct InstalledChatModel: Identifiable, Hashable {
    var id: String { repo }
    /// Hugging Face repo, e.g. "mlx-community/Qwen2.5-3B-Instruct-4bit".
    let repo: String
    let directory: URL
    let sizeBytes: Int64
    /// From config.json: "qwen3_5", "qwen2"…, and whether it has a vision tower.
    var modelType: String = ""
    var hasVision: Bool = false

    var name: String { repo.split(separator: "/").last.map(String.init) ?? repo }

    var isLarge: Bool { sizeBytes > chatModelWarningBytes }
}

/// The built-in chat model the app offers to download.
struct BuiltInChatModel: Identifiable, Hashable {
    var id: String { repo }
    let repo: String
    let title: String
    let detail: String
    /// Extra pill, e.g. "Smarter · slower".
    var note: String? = nil
    /// Approximate download size in GB (for the over-5-GB warning).
    var approxGB: Double = 0

    static let all: [BuiltInChatModel] = [
        BuiltInChatModel(repo: "mlx-community/Qwen2.5-3B-Instruct-4bit",
                         title: "Qwen2.5 3B Instruct", detail: "4-bit, ~1.8 GB", note: nil, approxGB: 1.8),
        BuiltInChatModel(repo: "mlx-community/Qwen3.5-4B-MLX-4bit",
                         title: "Qwen3.5 4B", detail: "4-bit, vision, ~2.9 GB", note: "Smarter · can see images",
                         approxGB: 2.9),
        BuiltInChatModel(repo: "mlx-community/Qwen2.5-7B-Instruct-4bit",
                         title: "Qwen2.5 7B Instruct", detail: "4-bit, ~4.3 GB", note: "Smarter · slower", approxGB: 4.3)
    ]
}

/// Chat models above this size may be closed by iOS for using too much memory.
let chatModelWarningBytes: Int64 = 5_000_000_000

/// Downloads chat models from Hugging Face (mlx-community) with progress, then they
/// work offline. Files live in Application Support/ChatModels/models/<org>/<name>.
@MainActor
final class ChatModelStore: ObservableObject {
    static let shared = ChatModelStore()

    enum DownloadState: Equatable {
        case downloading(Double)
        case failed(String)
    }

    @Published private(set) var installed: [InstalledChatModel] = []
    @Published private(set) var states: [String: DownloadState] = [:]
    /// Total download size of a repo (from the Hugging Face file list).
    @Published var remoteSizes: [String: Int64] = [:]
    private var sizeRequests: Set<String> = []
    /// Name of the folder / zip being imported from Files (nil = none).
    @Published var importingName: String?
    /// "Moving 2 of 5 · 1.2 / 3.4 GB" while importing.
    @Published var importProgressText: String?
    @Published var selectedRepo: String? {
        didSet { UserDefaults.standard.set(selectedRepo, forKey: "chat.selectedRepo") }
    }

    private var tasks: [String: Task<Void, Never>] = [:]
    nonisolated static let completeMarker = ".mace-complete"

    private init() {
        selectedRepo = UserDefaults.standard.string(forKey: "chat.selectedRepo")
        resetUnsupportedOnce()
        refresh()
        DownloadManager.shared.register(kind: "chat") { [weak self] (job: DownloadJob) async -> String? in
            await self?.finishDownload(job)
        }
    }

    /// The download manager's id for a repo.
    static func jobID(_ repo: String) -> String { "chat:" + repo }

    /// The character model (the one selected in Models › Chat models).
    var activeModel: InstalledChatModel? {
        if let r = selectedRepo, let m = installed.first(where: { $0.repo == r }), !isUnsupported(r) { return m }
        // Default: a 4B abliterated model (best for roleplay), then any 4B+, then any.
        let usable: [InstalledChatModel] = installed.filter { !isUnsupported($0.repo) }
        let lower: (InstalledChatModel) -> String = { (m: InstalledChatModel) -> String in m.repo.lowercased() }
        if let m = usable.first(where: { lower($0).contains("abliterated") && lower($0).contains("4b") }) { return m }
        if let m = usable.first(where: { lower($0).contains("abliterated") }) { return m }
        if let m = usable.first(where: { !lower($0).contains("3b") && !lower($0).contains("1.5b") }) { return m }
        return usable.first
    }

    /// Settings › Chat › Assistant model (nil = automatic: the official Qwen3.5 4B when
    /// installed, otherwise the character model).
    @Published var assistantRepo: String? = UserDefaults.standard.string(forKey: "chat.assistantRepo") {
        didSet { UserDefaults.standard.set(assistantRepo, forKey: "chat.assistantRepo") }
    }

    static let defaultAssistantRepo: String = "mlx-community/Qwen3.5-4B-MLX-4bit"

    var assistantModel: InstalledChatModel? {
        let usable: (String) -> InstalledChatModel? = { [weak self] (r: String) -> InstalledChatModel? in
            guard let self = self, !self.isUnsupported(r) else { return nil }
            return self.installed.first { $0.repo == r }
        }
        if let r = assistantRepo, let m = usable(r) { return m }
        if let m = usable(ChatModelStore.defaultAssistantRepo) { return m }
        return activeModel
    }

    /// Settings › Chat › Prompt helper model (nil = automatic: the smallest installed
    /// uncensored model, else the smallest model).
    @Published var helperRepo: String? = UserDefaults.standard.string(forKey: "chat.helperRepo") {
        didSet { UserDefaults.standard.set(helperRepo, forKey: "chat.helperRepo") }
    }

    var helperModel: InstalledChatModel? {
        let usable: [InstalledChatModel] = installed.filter { !isUnsupported($0.repo) }
        if let r = helperRepo, let m = usable.first(where: { $0.repo == r }) { return m }
        let uncensored: [InstalledChatModel] = usable.filter { (m: InstalledChatModel) -> Bool in
            let n = m.repo.lowercased()
            return n.contains("abliterated") || n.contains("uncensored") || n.contains("josiefied")
        }
        let pool: [InstalledChatModel] = uncensored.isEmpty ? usable : uncensored
        return pool.min { $0.sizeBytes < $1.sizeBytes }
    }

    /// The model for a chat: Assistant chats use the assistant model, characters theirs.
    func model(assistant: Bool) -> InstalledChatModel? {
        assistant ? assistantModel : activeModel
    }

    func isInstalled(_ repo: String) -> Bool {
        installed.contains { $0.repo.lowercased() == repo.lowercased() }
    }

    func isBusy(_ repo: String) -> Bool {
        if case .downloading? = states[repo] { return true }
        return DownloadManager.shared.has(ChatModelStore.jobID(repo))
    }

    nonisolated static var hub: HubApi { HubApi(downloadBase: AppPaths.chatModelsFolder) }

    nonisolated static func directory(for repo: String) -> URL {
        ModelConfiguration(id: repo).modelDirectory(hub: hub)
    }

    /// "org/name" with simple characters only.
    static func isValidRepo(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return text.unicodeScalars.allSatisfy { $0 == "/" || allowed.contains($0) }
    }

    /// Finds finished downloads (marked complete after a successful download).
    func refresh() {
        let base = AppPaths.chatModelsFolder.appendingPathComponent("models", isDirectory: true)
        let fm = FileManager.default
        var found: [InstalledChatModel] = []
        let orgs = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        for org in orgs {
            let names = (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil)) ?? []
            for dir in names where fm.fileExists(atPath: dir.appendingPathComponent(ChatModelStore.completeMarker).path) {
                let repo = org.lastPathComponent + "/" + dir.lastPathComponent
                let traits = ChatModelTraits.read(directory: dir)
                found.append(InstalledChatModel(repo: repo, directory: dir, sizeBytes: AppPaths.sizeOfItem(at: dir),
                                                modelType: traits.modelType, hasVision: traits.hasVision))
            }
        }
        installed = found.sorted { $0.repo < $1.repo }
    }

    func download(_ repo: String) {
        let trimmed = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ChatModelStore.isValidRepo(trimmed) else {
            states[trimmed] = .failed("Use the form org/name, e.g. mlx-community/Qwen2.5-3B-Instruct-4bit.")
            return
        }
        if DownloadManager.shared.has(ChatModelStore.jobID(trimmed)) {
            DownloadManager.shared.resume(ChatModelStore.jobID(trimmed))
            return
        }
        guard !isBusy(trimmed) else { return }
        states[trimmed] = .downloading(0)
        tasks[trimmed] = Task { [weak self] in
            // Preferred: our own downloader (sizes, speed, pause/resume). It needs the file list.
            if let files = await ChatModelStore.listFiles(trimmed), !files.isEmpty {
                guard let self = self else { return }
                self.tasks[trimmed] = nil
                self.states[trimmed] = nil
                let total: Int64 = files.reduce(0) { $0 + $1.size }
                self.remoteSizes[trimmed] = total
                let job = DownloadJob(id: ChatModelStore.jobID(trimmed), kind: "chat", title: trimmed,
                                      destination: ChatModelStore.directory(for: trimmed).path, items: files)
                if total > chatModelWarningBytes {
                    // Too big for an iPhone: ask first (Cancel is the safe choice).
                    let gb = String(format: "%.1f", Double(total) / 1e9)
                    PopupCenter.shared.choice("This model is \(gb) GB",
                                              message: "This model is \(gb) GB. Models over 5 GB will not run on this iPhone.",
                                              confirmTitle: "Download anyway", cancelTitle: "Cancel", destructive: true,
                                              onConfirm: { DownloadManager.shared.start(job) }, onCancel: {})
                } else {
                    DownloadManager.shared.start(job)
                }
                return
            }
            let result: String? = await ChatModelStore.runDownload(trimmed) { (fraction: Double) in
                Task { @MainActor in
                    guard let self = self, case .downloading? = self.states[trimmed] else { return }
                    self.states[trimmed] = .downloading(fraction)
                }
            }
            guard let self = self else { return }
            self.tasks[trimmed] = nil
            if let error = result {
                if self.states[trimmed] != nil { self.states[trimmed] = .failed(error) }
            } else {
                self.states[trimmed] = nil
                self.refresh()
                if self.selectedRepo == nil || !self.installed.contains(where: { $0.repo == self.selectedRepo }) {
                    self.selectedRepo = trimmed
                }
            }
        }
    }

    /// Downloads *.safetensors and *.json; returns an error message or nil.
    nonisolated static func runDownload(_ repo: String, progress: @escaping @Sendable (Double) -> Void) async -> String? {
        do {
            let dir = try await downloadModel(hub: hub, configuration: ModelConfiguration(id: repo)) { (p: Progress) in
                progress(p.fractionCompleted)
            }
            if Task.isCancelled { return "Cancelled." }
            let fm = FileManager.default
            let files = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            guard files.contains("config.json"), files.contains(where: { $0.hasSuffix(".safetensors") }) else {
                return "Couldn't find an MLX model at “\(repo)”. Check the name (mlx-community models work best)."
            }
            await fetchChatTemplate(repo: repo, into: dir)
            fm.createFile(atPath: dir.appendingPathComponent(completeMarker).path, contents: Data())
            return nil
        } catch is CancellationError {
            return "Cancelled."
        } catch {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorNotConnectedToInternet {
                return "No internet connection. Connect and try again."
            }
            return "Download failed: \(error.localizedDescription)"
        }
    }

    /// Some models keep their chat template in chat_template.jinja (not a .json file):
    /// fetch it too when it exists (the tokenizer reads it from the model folder).
    nonisolated static func fetchChatTemplate(repo: String, into dir: URL) async {
        let dest = dir.appendingPathComponent("chat_template.jinja")
        if FileManager.default.fileExists(atPath: dest.path) { return }
        guard let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/chat_template.jinja") else { return }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty {
                try data.write(to: dest, options: .atomic)
            }
        } catch {
            // Optional file: most models have the template in tokenizer_config.json.
        }
    }

    func cancel(_ repo: String) {
        DownloadManager.shared.cancel(ChatModelStore.jobID(repo))
        tasks[repo]?.cancel()
        tasks[repo] = nil
        states[repo] = nil
        // Remove every partial file of a model that isn't installed.
        if !isInstalled(repo) { try? FileManager.default.removeItem(at: ChatModelStore.directory(for: repo)) }
    }

    /// Real total size of a repo (shown on the card before downloading).
    func fetchSize(_ repo: String) {
        guard remoteSizes[repo] == nil, !sizeRequests.contains(repo) else { return }
        sizeRequests.insert(repo)
        Task { [weak self] in
            let files = await ChatModelStore.listFiles(repo)
            guard let self = self else { return }
            self.sizeRequests.remove(repo)
            if let f = files { self.remoteSizes[repo] = f.reduce(0) { $0 + $1.size } }
        }
    }

    func dismissError(_ repo: String) {
        states[repo] = nil
    }

    /// Files of a Hugging Face repo with their sizes (only what an MLX chat model needs).
    nonisolated static func listFiles(_ repo: String) async -> [DownloadItem]? {
        guard let api = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=true") else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(from: api),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        let wanted: [String] = ["json", "safetensors", "jinja", "txt", "model", "tiktoken"]
        var items: [DownloadItem] = []
        for entry in list {
            guard (entry["type"] as? String) == "file", let path = entry["path"] as? String else { continue }
            let ext = (path as NSString).pathExtension.lowercased()
            guard wanted.contains(ext), !path.hasPrefix(".") else { continue }
            if ext == "txt" && !(path.hasSuffix("merges.txt") || path.hasSuffix("vocab.txt")) { continue }
            let lfs = entry["lfs"] as? [String: Any]
            let size = (lfs?["size"] as? NSNumber)?.int64Value ?? (entry["size"] as? NSNumber)?.int64Value ?? 0
            let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            guard let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(encoded)") else { continue }
            items.append(DownloadItem(url: url, relativePath: path, size: size))
        }
        let hasWeights = items.contains { $0.relativePath.hasSuffix(".safetensors") }
        let hasConfig = items.contains { $0.relativePath == "config.json" }
        return hasWeights && hasConfig ? items : nil
    }

    /// All files are there: mark the model complete and select it.
    private func finishDownload(_ job: DownloadJob) async -> String? {
        let dir = job.destinationURL
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        guard files.contains("config.json"), files.contains(where: { $0.hasSuffix(".safetensors") }) else {
            return "The download is incomplete (config.json or weights are missing)."
        }
        FileManager.default.createFile(atPath: dir.appendingPathComponent(ChatModelStore.completeMarker).path, contents: Data())
        refresh()
        if selectedRepo == nil || !installed.contains(where: { $0.repo == selectedRepo }) {
            selectedRepo = job.title
        }
        return nil
    }

    func delete(_ model: InstalledChatModel) {
        if ChatEngine.shared.loadedRepo == model.repo { ChatEngine.shared.unload() }
        try? FileManager.default.removeItem(at: model.directory)
        refresh()
        if selectedRepo == model.repo { selectedRepo = installed.first?.repo }
    }
}

/// Holds the loaded chat model (at most one, and never together with an image model).
@MainActor
final class ChatEngine: ObservableObject {
    static let shared = ChatEngine()

    @Published private(set) var loadedRepo: String?
    @Published private(set) var loadingRepo: String?
    private var container: ModelContainer?
    /// The model's chat template rejects a "system" message (e.g. Gemma): it goes into
    /// the first user message instead.
    private var systemInUser = false
    /// The loaded model can look at images (loaded through MLXVLM).
    @Published private(set) var visionLoaded = false
    /// Cached prompt prefix of the last reply (see PromptCacheBox).
    private let promptCache = PromptCacheBox()
    /// Whether the last reply's photo really reached the model (Info).
    let lastImageInfo = ChatImageInfo()

    private init() {}

    var isLoaded: Bool { container != nil }

    /// Loads the model from its folder (offline). Reuses it when already loaded.
    func load(_ model: InstalledChatModel) async throws {
        if container != nil && loadedRepo == model.repo { return }
        unload()
        loadingRepo = model.repo
        defer { loadingRepo = nil }
        try ChatEngine.checkMemory(for: model)
        systemInUser = ChatEngine.rejectsSystemRole(directory: model.directory)
        let result = try await ChatEngine.loadContainer(directory: model.directory, vision: model.hasVision)
        container = result.container
        visionLoaded = result.vision
        loadedRepo = model.repo
    }

    /// Vision models (and Qwen3.5) load through MLXVLM; if that fails for a model with a
    /// vision tower, the text-only loader is tried.
    nonisolated private static func loadContainer(directory: URL, vision: Bool) async throws -> (container: ModelContainer, vision: Bool) {
        await Qwen35Support.register()
        let configuration = ModelConfiguration(directory: directory)
        let traits = ChatModelTraits.read(directory: directory)
        Qwen35Support.loadingFormatIsMLX = Qwen35Support.readFormatIsMLX(directory: directory)
        defer { Qwen35Support.loadingFormatIsMLX = nil }
        if vision || Qwen35Support.modelTypes.contains(traits.modelType) {
            do {
                let c = try await VLMModelFactory.shared.loadContainer(hub: ChatModelStore.hub, configuration: configuration)
                return (c, true)
            } catch {
                if Qwen35Support.modelTypes.contains(traits.modelType) { throw error }
            }
        }
        let c = try await LLMModelFactory.shared.loadContainer(hub: ChatModelStore.hub, configuration: configuration)
        return (c, false)
    }

    /// Throws a friendly message instead of letting iOS close the app.
    nonisolated static func checkMemory(for model: InstalledChatModel) throws {
        let available = Double(os_proc_available_memory())
        let needed = memoryNeeded(for: model)
        if available > 0 && available < needed {
            throw ChatEngineError.lowMemory(
                "Not enough free memory to load \(model.name): it needs about \(formatGB(needed)) and only \(formatGB(available)) is free right now. Close other apps, or use a smaller chat model.")
        }
    }

    /// Weights + working memory (KV cache, vision) + a safety margin.
    nonisolated static func memoryNeeded(for model: InstalledChatModel) -> Double {
        Double(model.sizeBytes) * 1.15 + (model.hasVision ? 0.9e9 : 0.6e9)
    }

    nonisolated static func formatGB(_ bytes: Double) -> String {
        String(format: "%.1f GB", bytes / 1e9)
    }

    /// Frees the chat model and gives the memory back to iOS.
    func unload() {
        promptCache.reset()
        container = nil
        loadedRepo = nil
        visionLoaded = false
        Memory.clearCache()
    }

    /// Streams the reply text piece by piece. Breaking out of the loop stops it.
    /// `temperature` nil = the value from Settings › Chat.
    func replyStream(turns: [ChatTurn], maxTokens: Int, temperature: Float? = nil,
                     reuseCache: Bool = true, thinking: Bool = false,
                     settings override: ChatGenerationSettings? = nil) -> AsyncThrowingStream<String, Error> {
        // "Chat on my PC": LM Studio on the person's PC answers instead (same prompts).
        if PCChat.shared.routing {
            var s = override ?? ChatSettingsStore.shared.settings
            if let t = temperature { s.temperature = Double(t) }
            lastImageInfo.reset(expected: false)
            return PCChat.shared.replyStream(turns: ChatEngine.normalized(turns, systemInUser: false), maxTokens: maxTokens,
                                             temperature: s.temperature, topP: s.topP, thinking: thinking)
        }
        guard let container = container else {
            return AsyncThrowingStream { (c: AsyncThrowingStream<String, Error>.Continuation) in
                c.finish(throwing: ChatEngineError.notLoaded)
            }
        }
        let ready = ChatEngine.normalized(turns, systemInUser: systemInUser)
        var settings = override ?? ChatSettingsStore.shared.settings
        if let t = temperature { settings.temperature = Double(t) }
        // Reuse the prompt cache for text models (their caches can be trimmed).
        lastImageInfo.reset(expected: ready.contains { !$0.images.isEmpty })
        let job = ChatGenerationJob(turns: ready, maxTokens: maxTokens, settings: settings,
                                    box: promptCache, reuse: reuseCache && !visionLoaded, thinking: thinking,
                                    imageInfo: lastImageInfo)
        return ChatEngine.stream(container: container, job: job)
    }

    nonisolated private static func stream(container: ModelContainer, job: ChatGenerationJob) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { (continuation: AsyncThrowingStream<String, Error>.Continuation) in
            let task = Task {
                do {
                    let sink = ChatTextSink { (text: String) in continuation.yield(text) }
                    try await ChatEngine.generate(container: container, job: job, sink: sink)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    nonisolated private static func generate(container: ModelContainer, job: ChatGenerationJob,
                                             sink: ChatTextSink) async throws {
        let values = ChatGenerationValues(job: job, sink: sink)
        try await container.perform(values: values) { (context: ModelContext, v: ChatGenerationValues) in
            try await ChatEngine.run(context: context, job: v.job, sink: v.sink)
        }
    }

    /// Runs inside the model container: prepares the prompt, reuses the cached prefix
    /// (system prompt + earlier messages) when possible, and streams the reply.
    nonisolated private static func run(context: ModelContext, job: ChatGenerationJob, sink: ChatTextSink) async throws {
        let userInput = ChatEngine.makeUserInput(job.turns, thinking: job.thinking)
        let input = try await context.processor.prepare(input: userInput)
        // Did the photo really become image tokens for the model?
        if let image = input.image {
            let frames: [THW] = image.frames ?? []
            let patches: Int = frames.reduce(0) { (sum: Int, f: THW) -> Int in sum + f.t * f.h * f.w }
            let size: CGSize = ChatEngine.resizeTarget(job.turns) ?? .zero
            job.imageInfo?.record(width: Int(size.width), height: Int(size.height), tokens: patches / 4)
        }
        let s = job.settings
        let parameters = GenerateParameters(maxTokens: job.maxTokens, temperature: Float(s.temperature),
                                            topP: Float(s.topP), repetitionPenalty: Float(s.repetitionPenalty),
                                            repetitionContextSize: s.repetitionContext)
        let flat: MLXArray = input.text.tokens.asType(.int32).reshaped([-1])
        let promptTokens: [Int32] = flat.asArray(Int32.self)
        var cache: [KVCache] = context.model.newCache(parameters: parameters)
        var feed: LMInput = input
        if job.reuse && input.image == nil, let reused = job.box.take(matching: promptTokens) {
            cache = reused.cache
            let rest: [Int32] = Array(promptTokens[reused.common...])
            let restArray = MLXArray(rest)
            let shaped: MLXArray = input.text.tokens.ndim == 2 ? restArray.reshaped([1, rest.count]) : restArray
            feed = LMInput(tokens: shaped)
        }
        let stream = try MLXLMCommon.generate(input: feed, cache: cache, parameters: parameters, context: context)
        var completed = true
        for await event in stream {
            if Task.isCancelled { completed = false; break }
            if case .chunk(let text) = event { sink.send(text) }
        }
        if completed && job.reuse && input.image == nil {
            job.box.store(cache: cache, promptTokens: promptTokens)
        }
    }

    nonisolated private static func makeUserInput(_ turns: [ChatTurn], thinking: Bool) -> UserInput {
        var messages: [Chat.Message] = []
        for turn in turns {
            switch turn.role {
            case .system: messages.append(.system(turn.content))
            case .user:
                let images: [UserInput.Image] = turn.images.compactMap { (url: URL) -> UserInput.Image? in
                    guard let ci = CIImage(contentsOf: url) else { return nil }
                    return .ciImage(ci)
                }
                messages.append(.user(turn.content, images: images))
            case .assistant: messages.append(.assistant(turn.content))
            }
        }
        // Photos are scaled to at most 448 px (fewer image tokens, less memory). Thinking is
        // only on for the Assistant's Think mode.
        let processing = UserInput.Processing(resize: ChatEngine.resizeTarget(turns))
        return UserInput(chat: messages, processing: processing, additionalContext: ["enable_thinking": thinking])
    }
}

/// Everything one reply needs (crosses into the model container).
struct ChatGenerationJob: Sendable {
    let turns: [ChatTurn]
    let maxTokens: Int
    let settings: ChatGenerationSettings
    let box: PromptCacheBox
    let reuse: Bool
    var thinking: Bool = false
    var imageInfo: ChatImageInfo? = nil
}

/// What happened to the photo of the last reply: sent to the model or not, its size and
/// how many image tokens it became (shown in the reply's … › Info).
final class ChatImageInfo: @unchecked Sendable {
    private let lock = NSLock()
    private var expected = false
    private var sent = false
    private var width = 0, height = 0, tokens = 0

    func reset(expected e: Bool) {
        lock.lock(); defer { lock.unlock() }
        expected = e; sent = false; width = 0; height = 0; tokens = 0
    }

    func record(width w: Int, height h: Int, tokens t: Int) {
        lock.lock(); defer { lock.unlock() }
        sent = true; width = w; height = h; tokens = t
    }

    /// "Image sent to model: yes · 448×336 · 192 image tokens" (nil when there was no photo).
    var text: String? {
        lock.lock(); defer { lock.unlock() }
        guard expected else { return nil }
        if sent { return "Image sent to model: yes · \(width)×\(height) · \(tokens) image tokens" }
        return "Image sent to model: no (the model didn't take the photo as image input)"
    }
}

struct ChatGenerationValues: Sendable {
    let job: ChatGenerationJob
    let sink: ChatTextSink
}

/// Hands streamed text out of the model container.
struct ChatTextSink: Sendable {
    let send: @Sendable (String) -> Void
    init(_ send: @escaping @Sendable (String) -> Void) { self.send = send }
}

/// The KV cache of the last reply's prompt (system prompt + history), so the next reply
/// only processes the new messages. Only used when every cache layer can be trimmed
/// (plain attention models such as Qwen2.5 / Llama; not Qwen3.5's hybrid layers).
final class PromptCacheBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [KVCache]?
    private var tokens: [Int32] = []

    func reset() {
        lock.lock(); defer { lock.unlock() }
        cache = nil
        tokens = []
    }

    /// The saved cache trimmed to the part shared with the new prompt (or nil).
    func take(matching newTokens: [Int32]) -> (cache: [KVCache], common: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let old = cache, !old.isEmpty, old.allSatisfy({ $0.isTrimmable }) else { cache = nil; return nil }
        cache = nil
        var common = 0
        let limit = min(tokens.count, newTokens.count)
        while common < limit && tokens[common] == newTokens[common] { common += 1 }
        // Leave at least one new token to process, and only reuse a real prefix.
        if common >= newTokens.count { common = newTokens.count - 1 }
        guard common >= 16 else { return nil }
        for c in old {
            let extra = c.offset - common
            if extra > 0 { c.trim(extra) }
            if c.offset != common { return nil }
        }
        return (old, common)
    }

    /// Keeps the cache of this prompt (the reply's own tokens are trimmed off).
    func store(cache newCache: [KVCache], promptTokens: [Int32]) {
        lock.lock(); defer { lock.unlock() }
        guard !newCache.isEmpty, newCache.allSatisfy({ $0.isTrimmable }) else { cache = nil; return }
        for c in newCache {
            let extra = c.offset - promptTokens.count
            if extra > 0 { c.trim(extra) }
            if c.offset != promptTokens.count { cache = nil; return }
        }
        cache = newCache
        tokens = promptTokens
    }
}

enum ChatEngineError: LocalizedError {
    case notLoaded
    case lowMemory(String)
    case unsupported(String)
    case garbage
    var errorDescription: String? {
        switch self {
        case .notLoaded: return "The chat model isn't loaded."
        case .lowMemory(let message): return message
        case .unsupported(let name): return "\(name): this model type isn't supported yet (it failed the quick test). Switched back to your previous model."
        case .garbage: return GarbageDetector.message
        }
    }
}

extension ChatEngine {
    /// Reads config.json / the chat template to see if a "system" role is allowed.
    nonisolated static func rejectsSystemRole(directory: URL) -> Bool {
        var text = ""
        for name in ["config.json", "tokenizer_config.json", "chat_template.jinja", "chat_template.json"] {
            if let s = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) { text += s }
        }
        let lower = text.lowercased()
        if lower.contains("system role not supported") { return true }
        return lower.contains("\"model_type\": \"gemma\"") || lower.contains("\"model_type\":\"gemma\"")
            || lower.contains("\"model_type\": \"gemma2\"") || lower.contains("\"model_type\":\"gemma2\"")
    }

    /// Makes the turns valid for strict chat templates (Mistral, Llama, Gemma…):
    /// one system message first (or merged into the first user message), then user and
    /// assistant strictly alternating, starting with the user. Same-role turns are merged.
    nonisolated static func normalized(_ turns: [ChatTurn], systemInUser: Bool) -> [ChatTurn] {
        let system = turns.filter { $0.role == .system }.map { $0.content }.joined(separator: "\n\n")
        var rest: [ChatTurn] = []
        for t in turns where t.role != .system {
            let content = t.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if content.isEmpty { continue }
            if let last = rest.last, last.role == t.role {
                rest[rest.count - 1] = ChatTurn(role: t.role, content: last.content + "\n\n" + content,
                                                images: last.images + t.images)
            } else {
                rest.append(ChatTurn(role: t.role, content: content, images: t.images))
            }
        }
        while let first = rest.first, first.role == .assistant { rest.removeFirst() }
        if rest.isEmpty { rest = [ChatTurn(role: .user, content: "Hi")] }
        if system.isEmpty { return rest }
        if systemInUser {
            rest[0] = ChatTurn(role: .user, content: system + "\n\n" + rest[0].content, images: rest[0].images)
            return rest
        }
        return [ChatTurn(role: .system, content: system)] + rest
    }
}

extension ChatEngine {
    /// Size for the photo sent to a vision model: its own shape, at most 448 px (less memory).
    nonisolated static func resizeTarget(_ turns: [ChatTurn]) -> CGSize? {
        guard let url = turns.last(where: { !$0.images.isEmpty })?.images.last,
              let ci = CIImage(contentsOf: url) else { return nil }
        let w = ci.extent.width, h = ci.extent.height
        guard w > 0, h > 0 else { return nil }
        let k = min(1, 448 / max(w, h))
        return CGSize(width: (w * k).rounded(), height: (h * k).rounded())
    }
}
