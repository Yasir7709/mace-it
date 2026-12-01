import SwiftUI
import Combine
import UIKit

/// Runs the Chat tab: streams replies from the on-device model, turns <image> lines
/// into pictures through the normal generation queue, and makes sure the chat model
/// and an image model are never in memory at the same time.
///
/// The APP decides when a picture is made (PictureRequest / the 📷 chip), never the model.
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
    /// 📷 chip: the next message always gets a picture.
    @Published var photoMode = false
    /// Text in the composer (shared so "Edit" can fill it in).
    @Published var draft: String = ""
    /// "Edit message" mode: sending replaces this message and everything after it.
    @Published private(set) var editingEntry: ChatEntry?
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

    /// The current chat model can't see attached images (no vision model yet).
    var canSeeImages: Bool { chatModels.activeModel?.hasVision == true }
    static let cantSeeImagesNote: String = "This chat model can't see images yet."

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

    /// The Chat tab appeared: load the chat model in the background when idle.
    func appeared() {
        isVisible = true
        reloadSoon()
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

    /// Waits for image work to finish, frees the image model (and any other chat
    /// model), then loads this chat model.
    private func ensureLoaded(_ model: InstalledChatModel) async throws {
        if engine.isLoaded && engine.loadedRepo == model.repo { return }
        while generator?.isGenerating == true {
            status = "Waiting for the picture to finish…"
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        status = "Loading \(model.name)…"
        engine.unload()
        _ = await generator?.freeImageModelForChat()
        try await engine.load(model)
    }

    // MARK: Sending

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isReplying, let character = characters.selected else { return }
        guard !trimmed.isEmpty || attachedPhoto != nil else { return }
        if let editing = editingEntry {
            cancelPictures(from: editing.id)
            characters.truncate(from: editing.id)
            editingEntry = nil
        }
        let hasPhoto = attachedPhoto != nil
        // The app decides: a picture only when the latest message clearly asks (or 📷 is on),
        // and never for an attached image the model can't see.
        let wantsPicture = !(hasPhoto && !canSeeImages) && (photoMode || PictureRequest.asks(trimmed))
        photoMode = false
        var user = ChatEntry(id: UUID(), role: .user, text: trimmed, createdAt: Date())
        if let photo = attachedPhoto {
            user.photoFile = ChatController.savePhoto(photo)
            if !canSeeImages { user.note = ChatController.cantSeeImagesNote }
        }
        attachedPhoto = nil
        draft = ""
        let conversationID = characters.ensureCurrentConversation()
        characters.append(user, to: conversationID)
        // A moment later than the user message, so the order is always user → reply.
        var reply = ChatEntry(id: UUID(), role: .assistant, text: "", createdAt: user.createdAt.addingTimeInterval(0.001))
        reply.wantsPicture = wantsPicture
        characters.append(reply, to: conversationID)
        startReply(character: character, userText: trimmed, replyID: reply.id, wantsPicture: wantsPicture)
    }

    private func startReply(character: ChatCharacter, userText: String, replyID: UUID, wantsPicture: Bool) {
        writingID = replyID
        isReplying = true
        Haptics.light()
        replyTask = Task { [weak self] in
            await self?.runReply(character: character, userText: userText, replyID: replyID, wantsPicture: wantsPicture)
        }
    }

    func stop() {
        replyTask?.cancel()
    }

    /// "New chat": the old chat is kept in the history (its pictures keep coming).
    func newChat() {
        if isReplying { replyTask?.cancel() }
        cancelEdit()
        characters.startNewChat()
    }

    /// Opens a chat from the history drawer.
    func openConversation(_ id: UUID) {
        if isReplying { replyTask?.cancel() }
        cancelEdit()
        characters.open(id)
    }

    /// Character picker: opens that character's most recent chat (or a new one).
    func selectCharacter(_ id: UUID) {
        if isReplying { replyTask?.cancel() }
        cancelEdit()
        characters.selectCharacter(id)
    }

    /// All messages of the chat that holds this message.
    private func conversationEntries(containing entryID: UUID) -> [ChatEntry] {
        guard let found = characters.entry(tag: entryID.uuidString) else { return [] }
        return characters.entries(conversation: found.conversationID)
    }

    private func runReply(character: ChatCharacter, userText: String, replyID: UUID, wantsPicture: Bool) async {
        defer { finishReply(replyID, wantsPicture: wantsPicture) }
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
            let started = Date()
            let style = ChatPromptStyle.forModel(models?.selectedModel)
            let base: [ChatTurn] = history(for: character, before: replyID)
            let turns: [ChatTurn] = wantsPicture
                ? ChatController.appending(ChatPrompts.pictureInstruction(style: style), toLastUserIn: base) : base
            let raw = try await collect(turns: turns, maxTokens: mode.maxTokens, temperature: 0.8, liveID: replyID)
            var visible = ChatPrompts.visibleText(raw)
            // Pictures only when the app asked for one: otherwise any <image> line is dropped.
            var scene: String? = wantsPicture ? ChatPrompts.scenePrompt(in: raw) : nil
            if visible.isEmpty || ChatPrompts.looksLikePromptText(visible) {
                // The model wrote a prompt instead of a message: use it as the scene if a
                // picture was asked for, and ask once more for a normal reply.
                if wantsPicture && scene == nil && !visible.isEmpty { scene = visible }
                visible = ""
                if !Task.isCancelled {
                    let retryTurns = ChatController.appending("\n\n" + ChatPrompts.plainReplyReminder, toLastUserIn: base)
                    let again = try await collect(turns: retryTurns, maxTokens: 160, temperature: 0.7, liveID: nil)
                    let againText = ChatPrompts.visibleText(again)
                    if !againText.isEmpty && !ChatPrompts.looksLikePromptText(againText) { visible = againText }
                }
                if visible.isEmpty { visible = ChatPrompts.fallbackLine(withPicture: wantsPicture) }
            }
            let finalText = visible
            let seconds = Date().timeIntervalSince(started)
            characters.update(replyID) { (e: inout ChatEntry) in
                e.text = finalText
                e.replySeconds = seconds
            }
            if wantsPicture && scene == nil && !Task.isCancelled {
                // A picture was asked for but the line is missing: ask once more just for the prompt.
                status = "Writing the picture…"
                var extraTurns = base
                extraTurns.append(ChatTurn(role: .assistant, content: finalText))
                extraTurns.append(ChatTurn(role: .user, content: ChatPrompts.fallbackRequest(style: style)))
                let extra = try await collect(turns: extraTurns, maxTokens: 160, temperature: 0.6, liveID: nil)
                scene = ChatPrompts.scenePrompt(in: extra) ?? ChatController.firstLine(extra)
            }
            if wantsPicture, let scene = scene, !Task.isCancelled {
                requestPicture(replyID: replyID, character: character, scene: scene, userText: userText, newSeed: false)
            }
        } catch is CancellationError {
            // Stopped: keep what was written.
        } catch {
            let message = error.localizedDescription
            characters.update(replyID) { (e: inout ChatEntry) in
                if e.text.isEmpty { e.text = "⚠️ \(message)" }
            }
        }
    }

    /// Streams a reply. With `liveID` the text appears as it's written (prompt-like text
    /// is never shown; the typing dots stay instead).
    private func collect(turns: [ChatTurn], maxTokens: Int, temperature: Float, liveID: UUID?) async throws -> String {
        var raw = ""
        for try await piece in engine.replyStream(turns: turns, maxTokens: maxTokens, temperature: temperature) {
            raw += piece
            if let id = liveID {
                let shown = ChatPrompts.visibleText(raw)
                let safe = ChatPrompts.looksLikePromptText(shown) ? "" : shown
                characters.update(id, persist: false) { (e: inout ChatEntry) in e.text = safe }
            }
            if Task.isCancelled { break }
        }
        return raw
    }

    /// Always ends the typing state, and never leaves an empty reply bubble.
    private func finishReply(_ replyID: UUID, wantsPicture: Bool) {
        characters.update(replyID) { (e: inout ChatEntry) in
            let trimmed = e.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || ChatPrompts.looksLikePromptText(trimmed) {
                e.text = ChatPrompts.fallbackLine(withPicture: wantsPicture || e.imageStatus != nil)
            }
        }
        isReplying = false
        writingID = nil
        status = ""
        replyTask = nil
    }

    /// The messages before this reply (last 20). Earlier pictures appear only as
    /// "[sent a photo]" so the model never learns to write prompts on its own.
    private func history(for character: ChatCharacter, before replyID: UUID) -> [ChatTurn] {
        var turns: [ChatTurn] = [ChatTurn(role: .system, content: ChatPrompts.system(for: character, mode: mode, canSeeImages: canSeeImages))]
        let all = conversationEntries(containing: replyID)
        let upTo: ArraySlice<ChatEntry>
        if let i = all.firstIndex(where: { $0.id == replyID }) { upTo = all[..<i] } else { upTo = all[...] }
        let recent = upTo.suffix(20)
        // Vision models get the photo of the latest message itself; older photos are a note.
        let lastUserID: UUID? = recent.last(where: { $0.role == .user })?.id
        let vision: Bool = canSeeImages
        for e in recent {
            switch e.role {
            case .user:
                var text = e.text
                var images: [URL] = []
                if let file = e.photoFile {
                    if vision && e.id == lastUserID {
                        images = [CharacterStore.attachmentsFolder.appendingPathComponent(file)]
                        if text.isEmpty { text = "What do you see in this photo?" }
                    } else if vision {
                        text += text.isEmpty ? "[sent you an earlier photo]" : " [with an earlier photo]"
                    } else {
                        text += text.isEmpty ? "[sent you a photo you can't see]" : " [attached a photo you can't see]"
                    }
                }
                if !text.isEmpty || !images.isEmpty {
                    turns.append(ChatTurn(role: .user, content: text, images: images))
                }
            case .assistant:
                // Old replies that were really prompts would teach the model to write them again.
                var text = ChatPrompts.looksLikePromptText(e.text) ? "" : e.text
                if e.imageStatus == .done { text += text.isEmpty ? "[sent a photo]" : " [sent a photo]" }
                if !text.isEmpty && text != "…" { turns.append(ChatTurn(role: .assistant, content: text)) }
            }
        }
        return turns
    }

    nonisolated static func appending(_ extra: String, toLastUserIn turns: [ChatTurn]) -> [ChatTurn] {
        var copy = turns
        if let i = copy.lastIndex(where: { $0.role == .user }) {
            copy[i] = ChatTurn(role: .user, content: copy[i].content + extra)
        } else {
            copy.append(ChatTurn(role: .user, content: extra.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return copy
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

    // MARK: Message actions

    /// Writes a new reply in place of this one (with a new picture if it had one).
    func regenerate(_ entry: ChatEntry) {
        guard !isReplying, entry.role == .assistant, let character = characterOwning(entry.id) else { return }
        if entry.imageStatus == .queued { generator?.cancelTagged(entry.tag) }
        let list = conversationEntries(containing: entry.id)
        guard let i = list.firstIndex(where: { $0.id == entry.id }) else { return }
        let userText = list[..<i].last(where: { $0.role == .user })?.text ?? ""
        let wants = entry.imageStatus != nil || entry.wantsPicture == true
        clearTag(entry.tag)
        characters.update(entry.id) { (e: inout ChatEntry) in
            e.text = ""
            e.imageStatus = nil
            e.imageFile = nil
            e.imageNote = nil
            e.imagePrompt = nil
            e.scenePrompt = nil
            e.replySeconds = nil
            e.wantsPicture = wants
        }
        startReply(character: character, userText: userText, replyID: entry.id, wantsPicture: wants)
    }

    func delete(_ entry: ChatEntry) {
        if entry.imageStatus == .queued { generator?.cancelTagged(entry.tag) }
        if writingID == entry.id { replyTask?.cancel() }
        if editingEntry?.id == entry.id { cancelEdit() }
        characters.deleteEntry(entry.id)
    }

    func copy(_ entry: ChatEntry) {
        UIPasteboard.general.string = entry.text
        Haptics.light()
    }

    /// "Edit message": the composer shows the text; sending continues from there.
    func startEdit(_ entry: ChatEntry) {
        guard entry.role == .user, !isReplying else { return }
        editingEntry = entry
        draft = entry.text
    }

    func cancelEdit() {
        if editingEntry != nil { draft = "" }
        editingEntry = nil
    }

    private func cancelPictures(from entryID: UUID) {
        let list = conversationEntries(containing: entryID)
        guard let i = list.firstIndex(where: { $0.id == entryID }) else { return }
        for e in list[i...] where e.imageStatus == .queued {
            generator?.cancelTagged(e.tag)
        }
    }

    // MARK: Picture actions

    /// Stop button on the Imagine card (running or waiting in the queue).
    func stopPicture(_ entry: ChatEntry) {
        generator?.cancelTagged(entry.tag)
    }

    func retryPicture(_ entry: ChatEntry) {
        guard let scene = entry.scenePrompt, let character = characterOwning(entry.id) else { return }
        requestPicture(replyID: entry.id, character: character, scene: scene, userText: "", newSeed: false)
    }

    /// A new picture of the same scene (a different seed, so it really changes).
    func regeneratePicture(_ entry: ChatEntry) {
        guard let scene = entry.scenePrompt, let character = characterOwning(entry.id) else { return }
        if entry.imageStatus == .queued { generator?.cancelTagged(entry.tag) }
        requestPicture(replyID: entry.id, character: character, scene: scene, userText: "", newSeed: true)
    }

    /// Removes the picture from the chat and from the Gallery.
    func deletePicture(_ entry: ChatEntry) {
        if entry.imageStatus == .queued { generator?.cancelTagged(entry.tag) }
        if let file = entry.imageFile, let gallery = gallery, let item = gallery.items.first(where: { $0.id == file }) {
            gallery.delete(item)
        }
        characters.update(entry.id) { (e: inout ChatEntry) in
            e.imageStatus = nil
            e.imageFile = nil
            e.imageNote = nil
        }
    }

    func galleryItem(for entry: ChatEntry) -> GalleryItem? {
        guard let f = entry.imageFile else { return nil }
        return gallery?.items.first { $0.id == f }
    }

    private func characterOwning(_ entryID: UUID) -> ChatCharacter? {
        guard let found = characters.entry(tag: entryID.uuidString) else { return nil }
        return characters.characters.first { $0.id == found.characterID }
    }

    private func clearTag(_ tag: String) {
        handledTags.remove(tag)
        generator?.taggedResults[tag] = nil
        generator?.taggedFailures[tag] = nil
    }

    // MARK: Pictures

    /// Queues the picture for a reply (the generation queue does the rest).
    func requestPicture(replyID: UUID, character: ChatCharacter, scene: String, userText: String, newSeed: Bool) {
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
        var settings = ChatController.pictureSettings(base: settingsStore.settings, character: character)
        if newSeed { settings.seed = -1 }
        let loras = ChatController.pictureLoRAs(models: models, character: character)
        characters.update(replyID) { (e: inout ChatEntry) in
            e.imageStatus = .queued
            e.imagePrompt = prompt
            e.scenePrompt = scene
            e.imageNote = nil
            e.imageFile = nil
        }
        clearTag(replyID.uuidString)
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
        clearTag(tag)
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
                if e.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    e.text = ChatPrompts.fallbackLine(withPicture: true)
                }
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
                if e.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    e.text = ChatPrompts.fallbackLine(withPicture: true)
                }
            }
        }
    }
}
