import SwiftUI
import Combine
import UIKit

/// Runs the Chat tab: streams replies from the on-device model, turns <image> lines
/// into pictures through the normal generation queue, and makes sure the chat model
/// and an image model are never in memory at the same time.
@MainActor
final class ChatController: ObservableObject {
    static let shared = ChatController()

    @Published private(set) var isReplying = false
    /// The reply being written (shows the typing indicator while it's empty).
    @Published private(set) var writingID: UUID?
    /// "Loading Qwen…", "Waiting for the picture to finish…" (empty when idle).
    @Published private(set) var status: String = ""
    @Published var mode: ChatReplyMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "chat.replyMode") }
    }
    /// Photo attached in the composer (kept with the message for later use).
    @Published var attachedPhoto: UIImage?
    /// True while the Chat tab is on screen (the model reloads after pictures then).
    var isVisible = false

    private weak var generator: GenerationController?
    private weak var models: ModelStore?
    private weak var settingsStore: SettingsStore?
    private weak var gallery: GalleryStore?
    private var bag: Set<AnyCancellable> = []
    private var replyTask: Task<Void, Never>?
    private var handledTags: Set<String> = []

    private var characters: CharacterStore { CharacterStore.shared }
    private var chatModels: ChatModelStore { ChatModelStore.shared }
    private var engine: ChatEngine { ChatEngine.shared }

    private init() {
        mode = ChatReplyMode(rawValue: UserDefaults.standard.string(forKey: "chat.replyMode") ?? "") ?? .fast
    }

    /// Called once from the root view with the app's shared stores.
    func connect(generator: GenerationController, models: ModelStore, settings: SettingsStore, gallery: GalleryStore) {
        guard self.generator == nil else { return }
        self.generator = generator
        self.models = models
        self.settingsStore = settings
        self.gallery = gallery
        generator.onWillUseGPU = { [weak self] in self?.releaseForImage() }
        generator.$taggedResults
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (results: [String: GalleryItem]) in
                MainActor.assumeIsolated { self?.applyResults(results) }
            }
            .store(in: &bag)
        generator.$taggedFailures
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (failures: [String: String]) in
                MainActor.assumeIsolated { self?.applyFailures(failures) }
            }
            .store(in: &bag)
        generator.$isGenerating
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (busy: Bool) in
                MainActor.assumeIsolated { if !busy { self?.reloadSoon() } }
            }
            .store(in: &bag)
    }

    // MARK: Memory

    /// An image is about to be made: stop any reply and free the chat model.
    func releaseForImage() {
        if isReplying { replyTask?.cancel() }
        engine.unload()
    }

    /// Leaving the chat (e.g. to Imagine): free the chat model.
    func leaveChat() {
        isVisible = false
        if isReplying { replyTask?.cancel() }
        engine.unload()
    }

    /// After pictures are done, load the chat model again (only while the chat is open).
    private func reloadSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self = self, self.isVisible, !self.isReplying, !self.engine.isLoaded,
                  let generator = self.generator, !generator.isGenerating, generator.queue.isEmpty,
                  generator.pendingUpscales.isEmpty, let model = self.chatModels.activeModel else { return }
            Task { [weak self] in
                guard let self = self else { return }
                do { try await self.ensureLoaded(model) } catch {}
                if !self.isReplying { self.status = "" }
            }
        }
    }

    /// Waits for image work to finish, frees the image model, then loads the chat model.
    private func ensureLoaded(_ model: InstalledChatModel) async throws {
        if engine.isLoaded && engine.loadedRepo == model.repo { return }
        while generator?.isGenerating == true {
            status = "Waiting for the picture to finish…"
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        status = "Loading \(model.name)…"
        _ = await generator?.freeImageModelForChat()
        try await engine.load(model)
    }

    // MARK: Sending

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isReplying, let character = characters.selected else { return }
        guard !trimmed.isEmpty || attachedPhoto != nil else { return }
        var user = ChatEntry(id: UUID(), role: .user, text: trimmed, createdAt: Date())
        if let photo = attachedPhoto { user.photoFile = ChatController.savePhoto(photo) }
        attachedPhoto = nil
        characters.append(user, to: character.id)
        let reply = ChatEntry(id: UUID(), role: .assistant, text: "", createdAt: Date())
        characters.append(reply, to: character.id)
        writingID = reply.id
        isReplying = true
        Haptics.light()
        replyTask = Task { [weak self] in
            await self?.runReply(character: character, userText: trimmed, replyID: reply.id)
        }
    }

    func stop() {
        replyTask?.cancel()
    }

    /// The Chat tab appeared: load the chat model in the background when idle.
    func appeared() {
        isVisible = true
        reloadSoon()
    }

    func newChat() {
        guard let id = characters.selectedID else { return }
        if isReplying { replyTask?.cancel() }
        characters.newChat(for: id)
    }

    private func runReply(character: ChatCharacter, userText: String, replyID: UUID) async {
        defer { finishReply(replyID) }
        guard let model = chatModels.activeModel else {
            characters.update(replyID) { (e: inout ChatEntry) in
                e.text = "To chat, download a chat model first: ☰ › Models › Chat models."
            }
            return
        }
        do {
            try await ensureLoaded(model)
            if Task.isCancelled { return }
            status = ""
            let style = ChatPromptStyle.forModel(models?.selectedModel)
            var turns: [ChatTurn] = history(for: character, replyID: replyID, style: style)
            var raw = ""
            for try await piece in engine.replyStream(turns: turns, maxTokens: mode.maxTokens, temperature: 0.8) {
                raw += piece
                let shown = ChatPrompts.visibleText(raw)
                characters.update(replyID, persist: false) { (e: inout ChatEntry) in e.text = shown }
                if Task.isCancelled { break }
            }
            let visible = ChatPrompts.visibleText(raw)
            var scene: String? = ChatPrompts.scenePrompt(in: raw)
            characters.update(replyID) { (e: inout ChatEntry) in e.text = visible }
            if scene == nil && !Task.isCancelled && ChatPrompts.asksForPicture(userText) {
                // The model forgot the picture line: ask once more just for the prompt.
                status = "Writing the picture…"
                turns.append(ChatTurn(role: .assistant, content: visible))
                turns.append(ChatTurn(role: .user, content: ChatPrompts.fallbackRequest(style: style)))
                var extra = ""
                for try await piece in engine.replyStream(turns: turns, maxTokens: 160, temperature: 0.6) {
                    extra += piece
                    if Task.isCancelled { break }
                }
                scene = ChatPrompts.scenePrompt(in: extra) ?? ChatController.firstLine(extra)
            }
            if let scene = scene, !Task.isCancelled {
                requestPicture(replyID: replyID, character: character, scene: scene, userText: userText)
            }
        } catch is CancellationError {
            // Stopped: keep what was written.
        } catch {
            let message = error.localizedDescription
            characters.update(replyID) { (e: inout ChatEntry) in
                e.text = e.text.isEmpty ? "⚠️ \(message)" : e.text
            }
        }
    }

    private func finishReply(_ replyID: UUID) {
        characters.update(replyID) { (e: inout ChatEntry) in
            if e.text.isEmpty && e.imageStatus == nil { e.text = "…" }
        }
        isReplying = false
        writingID = nil
        status = ""
        replyTask = nil
    }

    /// The last messages, with earlier pictures shown in the same <image> format.
    private func history(for character: ChatCharacter, replyID: UUID, style: ChatPromptStyle) -> [ChatTurn] {
        var turns: [ChatTurn] = [ChatTurn(role: .system, content: ChatPrompts.system(for: character, mode: mode, style: style))]
        let recent = characters.entries(for: character.id).filter { (e: ChatEntry) -> Bool in e.id != replyID }.suffix(20)
        for e in recent {
            switch e.role {
            case .user:
                var text = e.text
                if e.photoFile != nil { text += text.isEmpty ? "[sent you a photo]" : " [attached a photo]" }
                if !text.isEmpty { turns.append(ChatTurn(role: .user, content: text)) }
            case .assistant:
                var text = e.text
                if let scene = e.scenePrompt, e.imageStatus == .done || e.imageStatus == .queued {
                    text += "\n\(ChatPrompts.openTag)\(scene)\(ChatPrompts.closeTag)"
                }
                if !text.isEmpty && text != "…" { turns.append(ChatTurn(role: .assistant, content: text)) }
            }
        }
        return turns
    }

    nonisolated static func firstLine(_ text: String) -> String? {
        let line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let cleaned = line.replacingOccurrences(of: ChatPrompts.openTag, with: "")
            .replacingOccurrences(of: ChatPrompts.closeTag, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count >= 8 ? cleaned : nil
    }

    nonisolated static func savePhoto(_ image: UIImage) -> String? {
        let file = UUID().uuidString + ".jpg"
        guard let data = image.jpegData(compressionQuality: 0.85) else { return nil }
        do {
            try data.write(to: CharacterStore.attachmentsFolder.appendingPathComponent(file), options: .atomic)
            return file
        } catch {
            return nil
        }
    }

    // MARK: Pictures

    /// Queues the picture for a reply (the generation queue does the rest).
    func requestPicture(replyID: UUID, character: ChatCharacter, scene: String, userText: String) {
        guard let generator = generator, let models = models, let settingsStore = settingsStore,
              let gallery = gallery else { return }
        if character.age < ChatCharacter.minimumAge || ChatPrompts.mentionsMinor(scene)
            || ChatPrompts.mentionsMinor(userText) || ChatPrompts.mentionsMinor(character.appearance) {
            characters.update(replyID) { (e: inout ChatEntry) in
                e.imageStatus = .refused
                e.imageNote = "No picture: images of anyone under 18 are never made."
            }
            return
        }
        let style = ChatPromptStyle.forModel(models.selectedModel)
        let prompt = ChatPrompts.finalPrompt(character: character, scene: scene, style: style)
        let settings = ChatController.pictureSettings(base: settingsStore.settings, character: character)
        let loras = ChatController.pictureLoRAs(models: models, character: character)
        characters.update(replyID) { (e: inout ChatEntry) in
            e.imageStatus = .queued
            e.imagePrompt = prompt
            e.scenePrompt = scene
            e.imageNote = nil
            e.imageFile = nil
        }
        handledTags.remove(replyID.uuidString)
        generator.taggedResults[replyID.uuidString] = nil
        generator.taggedFailures[replyID.uuidString] = nil
        engine.unload()
        let ok = generator.enqueue(prompt: prompt, mode: .generate, inputImage: nil, mask: nil, settings: settings,
                                   model: models.selectedModel, loras: loras, gallery: gallery,
                                   tag: replyID.uuidString, characterName: character.name)
        if !ok {
            characters.update(replyID) { (e: inout ChatEntry) in
                e.imageStatus = .failed
                e.imageNote = "The picture queue is full. Try again in a moment."
            }
        }
    }

    func retryPicture(_ entry: ChatEntry) {
        guard let scene = entry.scenePrompt, let character = characterOwning(entry.id) else { return }
        requestPicture(replyID: entry.id, character: character, scene: scene, userText: "")
    }

    private func characterOwning(_ entryID: UUID) -> ChatCharacter? {
        guard let found = characters.entry(tag: entryID.uuidString) else { return nil }
        return characters.characters.first { $0.id == found.characterID }
    }

    /// Imagine's current settings, one image, the character's fixed seed, safety words.
    static func pictureSettings(base: GenerationSettings, character: ChatCharacter) -> GenerationSettings {
        var s = base
        s.batchSize = 1
        s.seed = character.useFixedSeed ? max(0, character.fixedSeed) : -1
        s.negativePrompt = s.negativePrompt.isEmpty ? ChatPrompts.safetyNegative : s.negativePrompt + ", " + ChatPrompts.safetyNegative
        return s
    }

    /// The LoRAs on in Imagine, plus the character's own LoRA at its weight.
    static func pictureLoRAs(models: ModelStore, character: ChatCharacter) -> [ImportedLoRA] {
        var loras: [ImportedLoRA] = models.enabledLoRAs
        if let id = character.loraID, let lora = models.loras.first(where: { $0.id == id }),
           models.compatibility(lora).isUsable {
            var copy = lora
            copy.enabled = true
            copy.weight = character.loraWeight
            loras.removeAll { $0.id == id }
            loras.append(copy)
        }
        return loras
    }

    /// Makes a portrait for the character's avatar (from its appearance).
    func generateAvatar(for character: ChatCharacter) -> String? {
        guard let generator = generator, let models = models, let settingsStore = settingsStore,
              let gallery = gallery else { return "Not ready yet." }
        if character.age < ChatCharacter.minimumAge || ChatPrompts.mentionsMinor(character.appearance) {
            return "Characters must be adults (18+)."
        }
        let style = ChatPromptStyle.forModel(models.selectedModel)
        let scene = style.isTags
            ? "solo, portrait, upper body, looking at viewer, smile, simple background, soft lighting"
            : "head and shoulders portrait photo, looking at the camera, friendly smile, soft window light, simple background"
        let prompt = ChatPrompts.finalPrompt(character: character, scene: scene, style: style)
        var settings = ChatController.pictureSettings(base: settingsStore.settings, character: character)
        settings.width = 512
        settings.height = 512
        if models.selectedModel?.isSDXL == true {
            settings.width = 1024
            settings.height = 1024
        }
        let tag = "avatar:" + character.id.uuidString
        handledTags.remove(tag)
        generator.taggedResults[tag] = nil
        generator.taggedFailures[tag] = nil
        let ok = generator.enqueue(prompt: prompt, mode: .generate, inputImage: nil, mask: nil, settings: settings,
                                   model: models.selectedModel,
                                   loras: ChatController.pictureLoRAs(models: models, character: character),
                                   gallery: gallery, tag: tag, characterName: character.name)
        return ok ? nil : "The picture queue is full."
    }

    // MARK: Results

    private func applyResults(_ results: [String: GalleryItem]) {
        for (tag, item) in results where !handledTags.contains(tag) {
            handledTags.insert(tag)
            if tag.hasPrefix("avatar:") {
                let idText = String(tag.dropFirst("avatar:".count))
                if let id = UUID(uuidString: idText), let image = UIImage(contentsOfFile: item.imageURL.path) {
                    characters.setAvatar(image, for: id)
                }
                continue
            }
            guard let found = characters.entry(tag: tag) else { continue }
            characters.update(found.entry.id) { (e: inout ChatEntry) in
                e.imageFile = item.imageURL.lastPathComponent
                e.imageStatus = .done
                e.imageNote = nil
            }
        }
    }

    private func applyFailures(_ failures: [String: String]) {
        for (tag, message) in failures where !handledTags.contains(tag) {
            handledTags.insert(tag)
            guard let found = characters.entry(tag: tag), found.entry.imageStatus == .queued else { continue }
            characters.update(found.entry.id) { (e: inout ChatEntry) in
                e.imageStatus = .failed
                e.imageNote = message
            }
        }
    }
}
