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
    /// Small toast for the Chat screen (e.g. auto-filled details, saved character).
    @Published var notice: ChatNotice?
    /// True while the Chat tab is on screen (the model reloads after pictures then).
    var isVisible = false

    private weak var generator: GenerationController?
    private weak var models: ModelStore?
    private weak var settingsStore: SettingsStore?
    private weak var gallery: GalleryStore?
    private var bag: Set<AnyCancellable> = []
    private var replyTask: Task<Void, Never>?
    private var handledTags: Set<String> = []
    /// Pictures stopped while still "taking the pic…".
    private var skippedPictures: Set<UUID> = []
    /// Time and free memory of the reply and prompt steps, per picture (for Info).
    private var stageNotes: [UUID: String] = [:]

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
        ModelMemoryManager.shared.generator = generator
        ModelMemoryManager.shared.unloadChat = { [weak self] in self?.releaseForImage() }
        markCrashedJob()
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

    /// The app was closed during a chat picture (usually out of memory): that card says so
    /// and offers Retry. It is never started again by itself.
    private func markCrashedJob() {
        guard let left = JobBreadcrumb.takeLeftover(), let id = UUID(uuidString: left.tag) else { return }
        characters.update(id) { (e: inout ChatEntry) in
            guard e.imageStatus == .queued || e.imageStatus == .failed else { return }
            e.imageStatus = .failed
            e.imageNote = "Stopped — the app ran out of memory (\(left.stage), \(left.freeMB) MB free)."
            if e.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                e.text = ChatPrompts.fallbackLine(withPicture: true)
            }
        }
    }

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
        // One big model at a time: the image model goes out first, then memory is checked.
        let needed: Double = Double(model.sizeBytes) * 1.05 + (model.hasVision ? 0.4e9 : 0.2e9)
        guard await ModelMemoryManager.shared.prepare(for: .chat, needed: needed, showMessage: false) else {
            throw ChatEngineError.lowMemory(ModelMemoryManager.lowMemoryMessage)
        }
        try await engine.load(model)
        if !chatModels.verified.contains(model.repo) {
            try await selfTest(model)
        }
    }

    /// First load of a chat model: greedy "The capital of France is" must say "Paris".
    /// If not, the model is not used (marked unsupported) and the previous one is chosen.
    private func selfTest(_ model: InstalledChatModel) async throws {
        status = "Checking \(model.name)…"
        let turns: [ChatTurn] = [ChatTurn(role: .user, content: ChatSelfTest.prompt)]
        var output = ""
        for try await piece in engine.replyStream(turns: turns, maxTokens: 16, temperature: 0, reuseCache: false) {
            output += piece
            if Task.isCancelled { throw CancellationError() }
        }
        if ChatSelfTest.passed(output) {
            chatModels.markVerified(model.repo)
            return
        }
        engine.unload()
        chatModels.markUnsupported(model.repo)
        PopupCenter.shared.notice("This model type isn't supported yet",
                                  message: "\(model.name) gave unreadable output in a quick test, so it won't be used. Your previous chat model is selected again.")
        throw ChatEngineError.unsupported(model.name)
    }

    // MARK: Sending

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isReplying, let selectedCharacter = characters.selected else { return }
        guard !trimmed.isEmpty || attachedPhoto != nil else { return }
        if let editing = editingEntry {
            cancelPictures(from: editing.id)
            characters.truncate(from: editing.id)
            editingEntry = nil
        }
        let conversationID = characters.ensureCurrentConversation()
        let existing = characters.entries(conversation: conversationID)
        // A character saved with empty fields gets them filled from its name on the first chat.
        if existing.isEmpty && !selectedCharacter.makesRandomPersonas && PersonaGenerator.hasEmptyFields(selectedCharacter) {
            let filled = PersonaGenerator.fill(selectedCharacter)
            characters.save(filled)
            notice = ChatNotice(text: "Filled in \(filled.name)'s details — tap to edit", editCharacterID: filled.id)
        }
        // Mia chats use this chat's random girl.
        let character: ChatCharacter = characters.effectiveCharacter(conversation: conversationID) ?? selectedCharacter
        let hasPhoto = attachedPhoto != nil
        // The app decides when a picture is made: the latest message asks for one, the 📷 chip
        // is on, or it's a follow-up ("turn around", "closer"…) right after a picture.
        let lastReply = existing.last(where: { $0.role == .assistant })
        let afterPicture = lastReply?.imageStatus == .done || lastReply?.imageStatus == .queued
        let asked = photoMode || PictureRequest.asks(trimmed) || (afterPicture && PictureRequest.isFollowUp(trimmed))
        var wantsPicture = !(hasPhoto && !canSeeImages) && asked
        // Never for anyone under 18: decided now, so the reply text doesn't promise a picture.
        let blocked: Bool = wantsPicture && (character.age < ChatCharacter.minimumAge || ChatPrompts.mentionsMinor(trimmed)
                                             || ChatPrompts.mentionsMinor(character.appearance))
        if blocked { wantsPicture = false }
        photoMode = false
        let now = Date()
        // A new chat starts with the character's greeting.
        if existing.isEmpty, let greeting = character.greeting?.trimmingCharacters(in: .whitespacesAndNewlines),
           !greeting.isEmpty {
            let hello = ChatEntry(id: UUID(), role: .assistant, text: greeting, createdAt: now.addingTimeInterval(-0.01))
            characters.append(hello, to: conversationID)
        }
        var user = ChatEntry(id: UUID(), role: .user, text: trimmed, createdAt: now)
        if let photo = attachedPhoto {
            user.photoFile = ChatController.savePhoto(photo)
            if !canSeeImages { user.note = ChatController.cantSeeImagesNote }
        }
        attachedPhoto = nil
        draft = ""
        characters.append(user, to: conversationID)
        // A moment later than the user message, so the order is always user → reply.
        var reply = ChatEntry(id: UUID(), role: .assistant, text: "", createdAt: now.addingTimeInterval(0.001))
        reply.wantsPicture = wantsPicture
        if wantsPicture {
            // The Imagine card appears right away, so there's never a dead gap.
            reply.imageStatus = .queued
            reply.imageNote = "taking the pic…"
        } else if blocked {
            reply.imageStatus = .refused
            reply.imageNote = "No picture: images of anyone under 18 are never made."
        }
        characters.append(reply, to: conversationID)
        if wantsPicture { JobBreadcrumb.start(tag: reply.id.uuidString, stage: "Writing the reply") }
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

    /// "Save as character": asks for a name (a fitting one is suggested), then copies this
    /// chat's random girl into a normal character that keeps her look in every new chat.
    func savePersonaAsCharacter(conversationID: UUID) {
        guard let persona = characters.conversations.first(where: { $0.id == conversationID })?.persona else { return }
        PopupCenter.shared.prompt("Save as character", message: "She keeps this look and personality in every new chat. Mia keeps making new girls.",
                                  text: persona.suggestedName, placeholder: "Name", confirmTitle: "Save") { [weak self] (name: String) in
            guard let self = self, let saved = self.characters.saveAsCharacter(conversationID: conversationID, name: name) else { return }
            Haptics.success()
            self.notice = ChatNotice(text: "Saved \(saved.name) as a character", editCharacterID: saved.id)
        }
    }

    /// The chat a message belongs to (for "Save as character" on pictures).
    func conversationID(of entry: ChatEntry) -> UUID? {
        characters.entry(tag: entry.tag)?.conversationID
    }

    /// Deletes a chat for good (its pictures stay in the Gallery).
    func deleteConversation(_ id: UUID) {
        let messages: [ChatEntry] = characters.entries(conversation: id)
        if let w = writingID, messages.contains(where: { $0.id == w }) { replyTask?.cancel() }
        if let e = editingEntry, messages.contains(where: { $0.id == e.id }) { cancelEdit() }
        for e in messages where e.imageStatus == .queued { generator?.cancelTagged(e.tag) }
        characters.deleteConversation(id)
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

    private func conversation(containing entryID: UUID) -> ChatConversation? {
        guard let found = characters.entry(tag: entryID.uuidString) else { return nil }
        return characters.conversations.first { $0.id == found.conversationID }
    }

    /// Step 1 writes the reply only; step 2 (a separate hidden call) writes the picture
    /// prompt, and only when the app decided a picture is allowed.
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
            // A photo's text is only a short caption.
            let maxTokens: Int = wantsPicture ? min(40, ChatSettingsStore.shared.settings.maxTokens(for: mode))
                : ChatSettingsStore.shared.settings.maxTokens(for: mode)
            let base: [ChatTurn] = history(for: character, before: replyID)
            // Picture replies aren't streamed live: a refusal must be replaced before it's shown.
            var text: String = try await replyText(turns: base, maxTokens: maxTokens, liveID: wantsPicture ? nil : replyID)
            if ChatController.needsRetry(text, name: character.name) && !Task.isCancelled {
                // Empty, a prompt instead of a message, or out of character: write it once more.
                let retryTurns = ChatController.appending("\n\n" + ChatPrompts.plainReplyReminder, toLastUserIn: base)
                let again = try await replyText(turns: retryTurns, maxTokens: maxTokens, liveID: nil)
                if !ChatController.needsRetry(again, name: character.name) {
                    text = again
                } else if text.isEmpty || ChatPrompts.looksLikePromptText(text) {
                    text = ""
                }
            }
            if wantsPicture && ChatPrompts.isRefusal(text) && !Task.isCancelled {
                // The picture wins: it will be made, so the text must not refuse it.
                let agree = ChatController.appending("\n\n" + ChatPrompts.agreeInstruction, toLastUserIn: base)
                let again = try await replyText(turns: agree, maxTokens: maxTokens, liveID: nil)
                text = (ChatPrompts.isRefusal(again) || ChatController.needsRetry(again, name: character.name))
                    ? ChatPrompts.agreeFallback : again
            }
            // Texting length (a photo caption ~15 words); no "Imagine this…" narration.
            text = ChatPrompts.shortened(text, maxWords: wantsPicture ? 15 : mode.maxWords)
            if text.isEmpty { text = ChatPrompts.fallbackLine(withPicture: wantsPicture) }
            let finalText = text
            let seconds = Date().timeIntervalSince(started)
            characters.update(replyID) { (e: inout ChatEntry) in
                e.text = finalText
                e.replySeconds = seconds
            }
            let replyLine: String = GenerationController.stageLine("Reply", seconds, ModelMemoryManager.freeBytes())
            // Memory notes only on text turns (a picture turn goes straight to the picture).
            if !wantsPicture && !Task.isCancelled { await updateMemoryIfDue(replyID: replyID) }
            if wantsPicture && !Task.isCancelled && !skippedPictures.contains(replyID) {
                status = "Writing the picture…"
                JobBreadcrumb.update(stage: "Writing prompt")
                characters.update(replyID, persist: false) { (e: inout ChatEntry) in e.imageNote = "Writing prompt…" }
                let promptStarted = Date()
                if let scene = try await writeScene(character: character, replyID: replyID) {
                    let promptLine: String = GenerationController.stageLine("Prompt", Date().timeIntervalSince(promptStarted),
                                                                            ModelMemoryManager.freeBytes())
                    stageNotes[replyID] = replyLine + "\n" + promptLine
                    requestPicture(replyID: replyID, character: character, scene: scene, userText: userText, newSeed: false)
                } else {
                    JobBreadcrumb.finish(tag: replyID.uuidString)
                    characters.update(replyID) { (e: inout ChatEntry) in
                        e.imageStatus = .failed
                        e.imageNote = "Couldn't describe the picture. Ask again or tap Retry."
                    }
                }
            }
        } catch is CancellationError {
            // Stopped: keep what was written.
        } catch ChatEngineError.garbage {
            characters.update(replyID) { (e: inout ChatEntry) in e.text = GarbageDetector.message }
        } catch {
            let message = error.localizedDescription
            characters.update(replyID) { (e: inout ChatEntry) in
                if e.text.isEmpty || e.text.count < 2 { e.text = "⚠️ \(message)" }
            }
        }
    }

    /// Empty, prompt-like, or breaking character ("as an AI", calling the user by her name).
    static func needsRetry(_ text: String, name: String) -> Bool {
        text.isEmpty || ChatPrompts.looksLikePromptText(text) || ChatPrompts.breaksCharacter(text, name: name)
    }

    /// Streams a reply and returns only what may be shown (no thinking, tags or brackets).
    private func replyText(turns: [ChatTurn], maxTokens: Int, liveID: UUID?) async throws -> String {
        let raw = try await collect(turns: turns, maxTokens: maxTokens, temperature: nil, liveID: liveID)
        return ChatPrompts.visibleText(raw)
    }

    /// Step 2: a separate hidden call with its own system prompt. Never shown in the chat.
    private func writeScene(character: ChatCharacter, replyID: UUID) async throws -> String? {
        let entries = conversationEntries(containing: replyID)
        let upTo: [ChatEntry]
        if let i = entries.firstIndex(where: { $0.id == replyID }) { upTo = Array(entries[...i]) } else { upTo = entries }
        let transcript: [(role: ChatRole, text: String)] = upTo.map { (e: ChatEntry) -> (role: ChatRole, text: String) in
            (role: e.role, text: e.text)
        }
        let style = ChatPromptStyle.forModel(pictureModel(for: character))
        let safe: Bool = settingsStore?.settings.safeMode ?? false
        // The app's outfit (from what the user wrote), so removed clothes aren't carried over.
        let outfit: OutfitState = outfitBefore(replyID)
        let pose: PoseState = poseBefore(replyID).now
        let parts: [String] = [PromptBuilder.outfitInstruction(outfit, safeMode: safe), PosePrompt.instruction(pose)]
            .compactMap { $0 }
        let outfitText: String? = parts.isEmpty ? nil : parts.joined(separator: " ")
        let turns: [ChatTurn] = [
            ChatTurn(role: .system, content: ChatPrompts.sceneSystem(style: style, safeMode: safe)),
            ChatTurn(role: .user, content: ChatPrompts.sceneRequest(characterName: character.name,
                                                                    transcript: Array(transcript.suffix(4)),
                                                                    outfit: outfitText, appearance: character.appearance))
        ]
        // Short and focused: last 4 messages + the app's outfit / pose, 70 tokens, low temperature.
        let raw = try await collect(turns: turns, maxTokens: 70, temperature: 0.3, liveID: nil)
        return ChatPrompts.cleanScene(raw)
    }

    /// Every ~10 user messages: short hidden notes of what the user told (for the system prompt).
    private func updateMemoryIfDue(replyID: UUID) async {
        guard let conv = conversation(containing: replyID) else { return }
        let userCount = conv.messages.filter { $0.role == .user }.count
        guard userCount >= (conv.memoryAt ?? 0) + 10 else { return }
        let transcript: [(role: ChatRole, text: String)] = conv.messages.map { (e: ChatEntry) -> (role: ChatRole, text: String) in
            (role: e.role, text: e.text)
        }
        let turns: [ChatTurn] = [
            ChatTurn(role: .system, content: ChatPrompts.memorySystem),
            ChatTurn(role: .user, content: ChatPrompts.memoryRequest(previous: conv.memory, transcript: transcript))
        ]
        guard let raw = try? await collect(turns: turns, maxTokens: 120, temperature: 0.3, liveID: nil) else { return }
        let notes = ChatPrompts.cleanMemory(raw) ?? (conv.memory ?? "")
        characters.setMemory(conv.id, notes, at: userCount)
    }

    /// Streams text. With `liveID` it appears as it's written (prompt-like text is never
    /// shown; the typing dots stay instead). Stops a loop such as "لا||||||||" and trims it.
    private func collect(turns: [ChatTurn], maxTokens: Int, temperature: Float?, liveID: UUID?) async throws -> String {
        var raw = ""
        var loopGuard = RepetitionGuard(limit: ChatSettingsStore.shared.settings.repeatStopLimit)
        var pieces = 0
        for try await piece in engine.replyStream(turns: turns, maxTokens: maxTokens, temperature: temperature) {
            raw += piece
            pieces += 1
            // Unreadable output in the first ~40 tokens: stop and never show it.
            if liveID != nil && pieces <= 40 && pieces % 8 == 0 && GarbageDetector.isGarbage(raw) {
                throw ChatEngineError.garbage
            }
            if loopGuard.add(piece, total: raw) {
                raw = RepetitionGuard.trimmed(raw, lastPiece: piece)
                break
            }
            // The first few pieces stay hidden (typing dots) until the garbage check has run once.
            if let id = liveID, pieces >= 8 {
                let shown = ChatPrompts.visibleText(raw)
                let safe = ChatPrompts.looksLikePromptText(shown) ? "" : shown
                characters.update(id, persist: false) { (e: inout ChatEntry) in e.text = safe }
            }
            if Task.isCancelled { break }
        }
        if liveID != nil && pieces <= 40 && GarbageDetector.isGarbage(raw) { throw ChatEngineError.garbage }
        return raw
    }

    /// Always ends the typing state, and never leaves an empty reply bubble.
    private func finishReply(_ replyID: UUID, wantsPicture: Bool) {
        let tag: String = replyID.uuidString
        let pictureStarted: Bool = generator.map { (g: GenerationController) -> Bool in
            g.activeTag == tag || g.isQueued(tag: tag) || g.taggedResults[tag] != nil || g.taggedFailures[tag] != nil
        } ?? false
        if !pictureStarted {
            JobBreadcrumb.finish(tag: tag)
            characters.update(replyID) { (e: inout ChatEntry) in
                if e.imageStatus == .queued {
                    e.imageStatus = .failed
                    e.imageNote = "The picture was stopped."
                }
            }
        }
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

    /// The messages before this reply (last 20), plus the chat's memory notes. Pictures are
    /// never described in the history, so the model doesn't learn to write prompts itself.
    private func history(for character: ChatCharacter, before replyID: UUID) -> [ChatTurn] {
        let memory: String? = conversation(containing: replyID)?.memory
        var turns: [ChatTurn] = [ChatTurn(role: .system, content: ChatPrompts.system(for: character, mode: mode,
                                                                                     canSeeImages: canSeeImages,
                                                                                     memory: memory))]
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
                    } else if text.isEmpty {
                        text = vision ? "(I sent you a photo earlier.)" : "(I sent you a photo you can't see.)"
                    }
                }
                if !text.isEmpty || !images.isEmpty {
                    turns.append(ChatTurn(role: .user, content: text, images: images))
                }
            case .assistant:
                // Old replies that were really prompts would teach the model to write them again.
                var text = ChatPrompts.looksLikePromptText(e.text) ? "" : ChatPrompts.cleanReply(e.text)
                // Pictures are never sent to the model: a short note says one was sent.
                if e.imageStatus == .done, let note = ChatController.photoNote(e) {
                    text = text.isEmpty ? note : text + " " + note
                }
                if !text.isEmpty && text != "…" { turns.append(ChatTurn(role: .assistant, content: text)) }
            }
        }
        return vision ? ChatController.trimmed(turns, maxCharacters: ChatController.visionContextCharacters) : turns
    }

    /// Vision models read the whole chat in one go: keep it to about this many characters.
    nonisolated static let visionContextCharacters: Int = 6000

    /// "[she sent a photo: mirror selfie in her bedroom]" (a few words of its prompt).
    nonisolated static func photoNote(_ e: ChatEntry) -> String? {
        let words: [Substring] = (e.scenePrompt ?? "").split(separator: " ").prefix(8).map { $0 }
        let summary: String = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.;"))
        return summary.isEmpty ? "[sent a photo]" : "[sent a photo: \(summary)]"
    }

    /// Drops the oldest messages (never the system prompt or the latest message) until the
    /// chat fits in `maxCharacters`.
    nonisolated static func trimmed(_ turns: [ChatTurn], maxCharacters: Int) -> [ChatTurn] {
        var list = turns
        func total(_ l: [ChatTurn]) -> Int { l.reduce(0) { (sum: Int, t: ChatTurn) -> Int in sum + t.content.count } }
        while total(list) > maxCharacters, list.count > 2 {
            if let i = list.firstIndex(where: { $0.role != .system }), i < list.count - 1 {
                list.remove(at: i)
            } else {
                break
            }
        }
        return list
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
            e.imageStatus = wants ? .queued : nil
            e.imageFile = nil
            e.imageNote = wants ? "taking the pic…" : nil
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
        guard let g = generator else { return }
        if g.activeTag == entry.tag || g.isQueued(tag: entry.tag) {
            g.cancelTagged(entry.tag)
            return
        }
        // Still "taking the pic…" (not queued yet): don't make it.
        skippedPictures.insert(entry.id)
        JobBreadcrumb.finish(tag: entry.tag)
        characters.update(entry.id) { (e: inout ChatEntry) in
            e.imageStatus = .failed
            e.imageNote = "The picture was stopped."
        }
    }

    /// Retry: everything out of memory first. Without a picture prompt yet (stopped while
    /// writing), the reply and its picture are written again.
    func retryPicture(_ entry: ChatEntry) {
        guard let character = characterOwning(entry.id) else { return }
        guard let scene = entry.scenePrompt else {
            Task { [weak self] in
                await ModelMemoryManager.shared.unloadEverything()
                self?.regenerate(entry)
            }
            return
        }
        Task { [weak self] in
            await ModelMemoryManager.shared.unloadEverything()
            self?.requestPicture(replyID: entry.id, character: character, scene: scene, userText: "", newSeed: false)
        }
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
        return characters.effectiveCharacter(conversation: found.conversationID)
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
        let model: ImportedModel? = pictureModel(for: character)
        let style = ChatPromptStyle.forModel(model)
        let base = settingsStore.settings
        // Same builder as Imagine: outfit from the app, nudity words, Safe mode, negatives.
        let poses = poseBefore(replyID)
        let built: BuiltPrompt = PromptBuilder.chatPicture(character: character, scene: scene,
                                                           outfit: outfitBefore(replyID), pose: poses.now,
                                                           style: style, settings: base)
        let prompt = built.positive
        var settings = ChatController.pictureSettings(base: base, character: character, model: model)
        settings.negativePrompt = built.negative
        // A fixed seed keeps the same composition: a new pose or view gets a new seed.
        let poseChanged: Bool = poses.lastPicture.map { (p: PoseState) -> Bool in p != poses.now } ?? false
        if newSeed || poseChanged { settings.seed = -1 }
        var notes: String = built.notes ?? ""
        if poseChanged && character.useFixedSeed { notes += "\nNew seed: the pose or view changed" }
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
                                   model: model, loras: loras, gallery: gallery,
                                   tag: replyID.uuidString, characterName: character.name,
                                   promptNotes: notes.isEmpty ? nil : notes,
                                   stageNotes: stageNotes.removeValue(forKey: replyID))
        if !ok {
            characters.update(replyID) { (e: inout ChatEntry) in
                e.imageStatus = .failed
                e.imageNote = "The picture queue is full. Try again in a moment."
            }
            JobBreadcrumb.finish(tag: replyID.uuidString)
        } else if JobBreadcrumb.current?.tag != replyID.uuidString {
            JobBreadcrumb.start(tag: replyID.uuidString, stage: "Waiting for the picture")
        }
    }

    /// The outfit for this reply's picture: every earlier message and picture of the chat,
    /// replayed by the app (so edits, deletes and regenerates always stay right).
    private func outfitBefore(_ replyID: UUID) -> OutfitState {
        let entries: [ChatEntry] = conversationEntries(containing: replyID)
        guard let i = entries.firstIndex(where: { $0.id == replyID }) else {
            return PromptBuilder.outfit(replaying: entries)
        }
        return PromptBuilder.outfit(replaying: Array(entries[..<i]))
    }

    /// The pose / camera for this reply's picture, and the one of the picture before it.
    private func poseBefore(_ replyID: UUID) -> (now: PoseState, lastPicture: PoseState?) {
        let entries: [ChatEntry] = conversationEntries(containing: replyID)
        guard let i = entries.firstIndex(where: { $0.id == replyID }) else { return PosePrompt.history(entries) }
        return PosePrompt.history(Array(entries[..<i]))
    }

    /// Settings › About › Test chat prompt: the final prompts a message would give in the
    /// current chat, without generating anything.
    /// `messages`: 1–3 test messages in a row (yours and hers), added after the open chat's
    /// messages (or on their own when `useOpenChat` is off), so follow-ups can be tested.
    func previewPicturePrompt(messages: [(role: ChatRole, text: String)], scene: String,
                              useOpenChat: Bool = true) -> ChatPromptPreview {
        guard let settingsStore = settingsStore else {
            return ChatPromptPreview(positive: "", negative: "", outfit: "", pose: "", sceneNote: "", note: "Not ready yet.")
        }
        let conversationID: UUID? = characters.currentConversationID
        let earlier: [ChatEntry] = useOpenChat
            ? (conversationID.map { (id: UUID) -> [ChatEntry] in characters.entries(conversation: id) } ?? []) : []
        let added: [ChatEntry] = messages.map { (m: (role: ChatRole, text: String)) -> ChatEntry in
            ChatEntry(id: UUID(), role: m.role, text: m.text, createdAt: Date())
        }
        let entries: [ChatEntry] = earlier + added
        let userText: String = messages.filter { $0.role == .user }.map { $0.text }.joined(separator: "\n")
        let effective: ChatCharacter? = conversationID.flatMap { (id: UUID) -> ChatCharacter? in characters.effectiveCharacter(conversation: id) }
        guard let character = effective ?? characters.selected else {
            return ChatPromptPreview(positive: "", negative: "", outfit: "", pose: "", sceneNote: "", note: "Pick a character in Chat first.")
        }
        if character.age < ChatCharacter.minimumAge || ChatPrompts.mentionsMinor(userText)
            || ChatPrompts.mentionsMinor(scene) || ChatPrompts.mentionsMinor(character.appearance) {
            return ChatPromptPreview(positive: "", negative: "", outfit: "", pose: "", sceneNote: "",
                                     note: "No picture: images of anyone under 18 are never made.")
        }
        let base: GenerationSettings = settingsStore.settings
        let outfit: OutfitState = PromptBuilder.outfit(replaying: entries)
        let poses = PosePrompt.history(entries)
        let pose: PoseState = poses.now
        let style = ChatPromptStyle.forModel(pictureModel(for: character))
        let built: BuiltPrompt = PromptBuilder.chatPicture(character: character, scene: scene, outfit: outfit, pose: pose,
                                                           style: style, settings: base)
        var s = base
        s.negativePrompt = built.negative
        let final: BuiltPrompt = PromptBuilder.engine(prompt: built.positive, hiddenSuffix: nil, settings: s,
                                                      addGlobalPositive: false)
        let sceneParts: [String] = [PromptBuilder.outfitInstruction(outfit, safeMode: base.safeMode), PosePrompt.instruction(pose)]
            .compactMap { $0 }
        let sceneNote: String = sceneParts.isEmpty ? "None" : sceneParts.joined(separator: " ")
        let changed: Bool = poses.lastPicture.map { (p: PoseState) -> Bool in p != pose } ?? false
        var note: String = "\(character.name) · Safe mode \(base.safeMode ? "on" : "off") · \(earlier.count) earlier + \(added.count) test messages"
        if changed && character.useFixedSeed { note += " · new seed (pose or view changed)" }
        return ChatPromptPreview(positive: final.positive, negative: final.negative,
                                 outfit: (built.outfit ?? outfit).summary, pose: pose.summary,
                                 sceneNote: sceneNote, note: note)
    }

    /// The character's preferred image model, or the one selected in Imagine.
    func pictureModel(for character: ChatCharacter) -> ImportedModel? {
        if let id = character.preferredModelID, let m = models?.models.first(where: { $0.id == id }) { return m }
        return models?.selectedModel
    }

    /// Imagine's quality settings (and Safe mode), one image, the character's fixed seed and
    /// aspect ratio. The negative prompt comes from PromptBuilder.chatPicture.
    static func pictureSettings(base: GenerationSettings, character: ChatCharacter,
                                model: ImportedModel?) -> GenerationSettings {
        var s = base
        s.batchSize = 1
        s.seed = character.useFixedSeed ? max(0, character.fixedSeed) : -1
        if model?.lockedSize == nil {
            // THE size table (same as Imagine), for this model type (Fast only for SDXL).
            let size: SizeChoice = SizeTable.choice(id: character.sizeID, sdxl: model?.isSDXL == true)
            s.width = size.width
            s.height = size.height
        }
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
        let model: ImportedModel? = pictureModel(for: character)
        let style = ChatPromptStyle.forModel(model)
        let scene = style.isTags
            ? "solo, portrait, upper body, looking at viewer, smile, simple background, soft lighting"
            : "head and shoulders portrait photo, looking at the camera, friendly smile, soft window light, simple background"
        let built: BuiltPrompt = PromptBuilder.chatPicture(character: character, scene: scene, outfit: OutfitState(),
                                                           style: style, settings: settingsStore.settings)
        let prompt = built.positive
        var settings = ChatController.pictureSettings(base: settingsStore.settings, character: character, model: model)
        settings.negativePrompt = built.negative
        settings.width = 512
        settings.height = 512
        if model?.isSDXL == true {
            settings.width = 1024
            settings.height = 1024
        }
        let tag = "avatar:" + character.id.uuidString
        clearTag(tag)
        let ok = generator.enqueue(prompt: prompt, mode: .generate, inputImage: nil, mask: nil, settings: settings,
                                   model: model,
                                   loras: ChatController.pictureLoRAs(models: models, character: character),
                                   gallery: gallery, tag: tag, characterName: character.name)
        return ok ? nil : "The picture queue is full."
    }

    // MARK: Results

    private func applyResults(_ results: [String: GalleryItem]) {
        for (tag, item) in results where !handledTags.contains(tag) {
            handledTags.insert(tag)
            JobBreadcrumb.finish(tag: tag)
            if tag.hasPrefix("avatar:") {
                let idText = String(tag.dropFirst("avatar:".count))
                if let id = UUID(uuidString: idText), let image = UIImage(contentsOfFile: item.imageURL.path) {
                    characters.setAvatar(image, for: id)
                }
                continue
            }
            if let found = characters.entry(tag: tag), let image = UIImage(contentsOfFile: item.imageURL.path) {
                characters.setPersonaAvatarIfNeeded(conversationID: found.conversationID, image: image)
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
            JobBreadcrumb.finish(tag: tag)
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

/// A toast from the chat (with an optional "Edit" that opens a character).
struct ChatNotice: Equatable, Identifiable {
    let id = UUID()
    let text: String
    var editCharacterID: UUID? = nil
}
