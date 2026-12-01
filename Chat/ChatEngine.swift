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
    @Published var selectedRepo: String? {
        didSet { UserDefaults.standard.set(selectedRepo, forKey: "chat.selectedRepo") }
    }

    private var tasks: [String: Task<Void, Never>] = [:]
    nonisolated private static let completeMarker = ".mace-complete"

    private init() {
        selectedRepo = UserDefaults.standard.string(forKey: "chat.selectedRepo")
        refresh()
    }

    var activeModel: InstalledChatModel? {
        if let r = selectedRepo, let m = installed.first(where: { $0.repo == r }) { return m }
        return installed.first
    }

    func isInstalled(_ repo: String) -> Bool {
        installed.contains { $0.repo.lowercased() == repo.lowercased() }
    }

    func isBusy(_ repo: String) -> Bool {
        if case .downloading? = states[repo] { return true }
        return false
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
        guard !isBusy(trimmed) else { return }
        states[trimmed] = .downloading(0)
        tasks[trimmed] = Task { [weak self] in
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
        tasks[repo]?.cancel()
        tasks[repo] = nil
        states[repo] = nil
    }

    func dismissError(_ repo: String) {
        states[repo] = nil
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
        container = nil
        loadedRepo = nil
        visionLoaded = false
        Memory.clearCache()
    }

    /// Streams the reply text piece by piece. Breaking out of the loop stops it.
    func replyStream(turns: [ChatTurn], maxTokens: Int, temperature: Float) -> AsyncThrowingStream<String, Error> {
        guard let container = container else {
            return AsyncThrowingStream { (c: AsyncThrowingStream<String, Error>.Continuation) in
                c.finish(throwing: ChatEngineError.notLoaded)
            }
        }
        let ready = ChatEngine.normalized(turns, systemInUser: systemInUser)
        return ChatEngine.stream(container: container, turns: ready, maxTokens: maxTokens, temperature: temperature)
    }

    nonisolated private static func stream(container: ModelContainer, turns: [ChatTurn], maxTokens: Int,
                                           temperature: Float) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { (continuation: AsyncThrowingStream<String, Error>.Continuation) in
            let task = Task {
                do {
                    try await ChatEngine.generate(container: container, turns: turns, maxTokens: maxTokens,
                                                  temperature: temperature) { (text: String) in
                        continuation.yield(text)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    nonisolated private static func generate(container: ModelContainer, turns: [ChatTurn], maxTokens: Int,
                                             temperature: Float, onText: (String) -> Void) async throws {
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
        // Photos are scaled to at most 768 px (fewer image tokens, less memory). Thinking is off.
        let processing = UserInput.Processing(resize: ChatEngine.resizeTarget(turns))
        let userInput = UserInput(chat: messages, processing: processing,
                                  additionalContext: ["enable_thinking": false])
        let input = try await container.prepare(input: userInput)
        let parameters = GenerateParameters(maxTokens: maxTokens, temperature: temperature, topP: 0.9,
                                            repetitionPenalty: 1.1, repetitionContextSize: 64)
        let stream = try await container.generate(input: input, parameters: parameters)
        for await event in stream {
            if Task.isCancelled { break }
            if case .chunk(let text) = event { onText(text) }
        }
    }
}

enum ChatEngineError: LocalizedError {
    case notLoaded
    case lowMemory(String)
    var errorDescription: String? {
        switch self {
        case .notLoaded: return "The chat model isn't loaded."
        case .lowMemory(let message): return message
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
    /// Size for the photo sent to a vision model: its own shape, at most 768 px.
    nonisolated static func resizeTarget(_ turns: [ChatTurn]) -> CGSize? {
        guard let url = turns.last(where: { !$0.images.isEmpty })?.images.last,
              let ci = CIImage(contentsOf: url) else { return nil }
        let w = ci.extent.width, h = ci.extent.height
        guard w > 0, h > 0 else { return nil }
        let k = min(1, 768 / max(w, h))
        return CGSize(width: (w * k).rounded(), height: (h * k).rounded())
    }
}
