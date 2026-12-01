import Foundation
import MLX
import MLXLMCommon
import MLXLLM
import Hub

// The only file that talks to mlx-swift-lm (MLXLLM / MLXLMCommon), so its type names
// (Chat, Message, ModelContainer, …) never clash with the app's own types.

/// One turn sent to the chat model.
struct ChatTurn: Sendable {
    enum Role: Sendable { case system, user, assistant }
    let role: Role
    let content: String
}

/// A chat model downloaded into the app.
struct InstalledChatModel: Identifiable, Hashable {
    var id: String { repo }
    /// Hugging Face repo, e.g. "mlx-community/Qwen2.5-3B-Instruct-4bit".
    let repo: String
    let directory: URL
    let sizeBytes: Int64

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
                found.append(InstalledChatModel(repo: repo, directory: dir, sizeBytes: AppPaths.sizeOfItem(at: dir)))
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

    private init() {}

    var isLoaded: Bool { container != nil }

    /// Loads the model from its folder (offline). Reuses it when already loaded.
    func load(_ model: InstalledChatModel) async throws {
        if container != nil && loadedRepo == model.repo { return }
        unload()
        loadingRepo = model.repo
        defer { loadingRepo = nil }
        systemInUser = ChatEngine.rejectsSystemRole(directory: model.directory)
        let loaded: ModelContainer = try await ChatEngine.loadContainer(directory: model.directory)
        container = loaded
        loadedRepo = model.repo
    }

    nonisolated private static func loadContainer(directory: URL) async throws -> ModelContainer {
        let configuration = ModelConfiguration(directory: directory)
        return try await LLMModelFactory.shared.loadContainer(hub: ChatModelStore.hub, configuration: configuration)
    }

    /// Frees the chat model and gives the memory back to iOS.
    func unload() {
        container = nil
        loadedRepo = nil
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
            case .user: messages.append(.user(turn.content))
            case .assistant: messages.append(.assistant(turn.content))
            }
        }
        let input = try await container.prepare(input: UserInput(chat: messages))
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
    var errorDescription: String? { "The chat model isn't loaded." }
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
                rest[rest.count - 1] = ChatTurn(role: t.role, content: last.content + "\n\n" + content)
            } else {
                rest.append(ChatTurn(role: t.role, content: content))
            }
        }
        while let first = rest.first, first.role == .assistant { rest.removeFirst() }
        if rest.isEmpty { rest = [ChatTurn(role: .user, content: "Hi")] }
        if system.isEmpty { return rest }
        if systemInUser {
            rest[0] = ChatTurn(role: .user, content: system + "\n\n" + rest[0].content)
            return rest
        }
        return [ChatTurn(role: .system, content: system)] + rest
    }
}
