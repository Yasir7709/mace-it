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
    @Published var status: String = ""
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
    /// The Gallery (video first frames).
    var chatGallery: GalleryStore? { gallery }
    private var bag: Set<AnyCancellable> = []
    private var replyTask: Task<Void, Never>?
    private var handledTags: Set<String> = []
    /// Pictures stopped while still "taking the pic…".
    private var skippedPictures: Set<UUID> = []
    /// Time and free memory of the reply and prompt steps, per picture (for Info).
    private var stageNotes: [UUID: String] = [:]
    /// The last reply stopped at its token limit.
    private var lastHitLimit = false
    /// Prompt helper (Imagine) running.
    @Published private(set) var helperBusy = false
    /// "Loading helper…" / "Writing prompt…" (shown on the composer).
    @Published private(set) var helperStage: String = ""
    fileprivate var preloadingHelper = false
    /// Character pictures from the reply's own <pic> line: replies that may have one, the
    /// ones that must, the ones already started, pictures waiting for the reply to end
    /// (iPhone chat + iPhone pictures), and when each message was sent.
    var picEnabled: Set<UUID> = []
    var picForced: Set<UUID> = []
    /// Replies made with the built-in prompts (an edited prompt broke them), and the last raw reply.
    var builtInPrompts: Set<UUID> = []
    var lastRawReply: String = ""
    var picHandled: Set<UUID> = []
    var pendingPics: [UUID: () -> Void] = [:]
    /// Avatar options (Gallery ids) per character and how many are still coming.
    @Published var avatarOptions: [UUID: [String]] = [:]
    @Published var avatarOptionsPending: [UUID: Int] = [:]
    /// "4 options in one job: 38 s" under the grid; the batch job each character waits for.
    @Published var avatarOptionsInfo: [UUID: String] = [:]
    private var avatarBatchTag: [UUID: String] = [:]
    /// <pic> lines waiting for their reply to finish.
    var picLines: [UUID: PicLine] = [:]
    /// This reply holds the Ollama gate (released when it finishes).
    var ollamaGateHeld = false
    /// <vid> lines waiting for their reply to finish, and videos waiting for their picture.
    var vidLines: [UUID: VidLine] = [:]
    var videoAfterPicture: [UUID: VidLine] = [:]
    var replyStartedAt: [UUID: Date] = [:]
    /// True while a vision chat model describes a picture for an Extend (the picture job is
    /// waiting for it, so the chat model must not wait for the picture).
    var describingForImage = false
    fileprivate var helperTask: Task<Void, Never>?
    /// Changes when an avatar is added to a character's last-4 list (the editor refreshes).
    @Published private(set) var avatarHistoryVersion: Int = 0

    private var characters: CharacterStore { CharacterStore.shared }
    private var chatModels: ChatModelStore { ChatModelStore.shared }
    private var engine: ChatEngine { ChatEngine.shared }

    /// The current chat model can't see attached images (no vision model yet).
    var canSeeImages: Bool {
        let role: PCChatRole = characters.currentCharacter?.isAssistantChat == true ? .assistant : .character
        return PCChat.shared.usesPC(role) || currentChatModel?.hasVision == true
    }

    /// The model of the open chat: the Assistant model or the character model.
    var currentChatModel: InstalledChatModel? {
        chatModels.model(assistant: characters.currentCharacter?.isAssistantChat == true)
    }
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
        generator.describeForExtend = { [weak self] (image: UIImage) async -> String? in
            await self?.describeForExtend(image)
        }
        ModelMemoryManager.shared.generator = generator
        ModelMemoryManager.shared.unloadChat = { [weak self] in self?.releaseForImage() }
        markCrashedJob()
        generator.$taggedResults
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (results: [String: GalleryItem]) in
                MainActor.assumeIsolated { self?.applyResults(results) }
            }
            .store(in: &bag)
        generator.$taggedBatches
            .receive(on: DispatchQueue.main)
            .sink { [weak self] (batches: [String: [GalleryItem]]) in
                MainActor.assumeIsolated { self?.applyAvatarBatches(batches) }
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
        // A reply streaming from a server keeps going while the picture is made.
        if isReplying && PCChat.shared.routing { return }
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
        // A character chat opened while the Cloud GPU makes pictures: warm it up (background).
        if PCLink.shared.isCloud && characters.currentCharacter?.isAssistantChat != true { warmUpPictures() }
        reloadSoon()
    }

    /// After pictures are done, load the chat model again (only while the chat is open).
    private func reloadSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self = self, self.isVisible, !self.isReplying, !self.engine.isLoaded,
                  !PCChat.shared.usesPC(self.characters.currentCharacter?.isAssistantChat == true ? .assistant : .character),
                  let generator = self.generator, !generator.isGenerating, generator.queue.isEmpty,
                  generator.pendingUpscales.isEmpty, let model = self.currentChatModel else { return }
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
        while generator?.isGenerating == true && !describingForImage {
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
        for try await piece in engine.replyStream(turns: turns, maxTokens: 64, temperature: 0, reuseCache: false) {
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
        if existing.isEmpty && !selectedCharacter.makesRandomPersonas && !selectedCharacter.isAssistantChat
            && PersonaGenerator.hasEmptyFields(selectedCharacter) {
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
        // The Assistant only makes a picture when clearly asked ("create an image of…").
        let asked: Bool = character.isAssistantChat
            ? (photoMode || PictureRequest.assistantAsks(trimmed) || (afterPicture && PictureRequest.isAssistantFollowUp(trimmed)))
            : (photoMode || PictureRequest.asks(trimmed) || (afterPicture && PictureRequest.isFollowUp(trimmed)))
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
        // Characters: the picture comes from the reply's own <pic> line (one request, the
        // picture starts while the text is still streaming). Picture mode per chat.
        if !character.isAssistantChat {
            let picMode: ChatPictureMode = ChatPictureSettings.shared.mode(conversationID)
            let adult: Bool = character.age >= ChatCharacter.minimumAge && !ChatPrompts.mentionsMinor(character.appearance)
                && !ChatPrompts.mentionsMinor(trimmed)
            if picMode != .off && adult && !blocked {
                picEnabled.insert(reply.id)
                if wantsPicture { picForced.insert(reply.id) }
            }
            if wantsPicture {
                wantsPicture = false
                characters.update(reply.id) { (e: inout ChatEntry) in
                    e.imageStatus = nil
                    e.imageNote = nil
                    e.wantsPicture = nil
                }
            }
            replyStartedAt[reply.id] = now
        }
        if wantsPicture { JobBreadcrumb.start(tag: reply.id.uuidString, stage: "Writing the reply") }
        startReply(character: character, userText: trimmed, replyID: reply.id, wantsPicture: wantsPicture)
    }

    private func startReply(character: ChatCharacter, userText: String, replyID: UUID, wantsPicture: Bool) {
        writingID = replyID
        isReplying = true
        Haptics.light()
        replyTask = Task { [weak self] in
            if character.isAssistantChat {
                await self?.runAssistant(character: character, userText: userText, replyID: replyID, wantsPicture: wantsPicture)
                return
            }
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
        if PCLink.shared.isCloud { warmUpPictures(soon: true) }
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
        // A video is recording on the Cloud GPU (the chat model is out): this message waits.
        await waitForVideo(name: character.name)
        // "Chat on my PC" (a PC model picked, or Settings › Engine): LM Studio answers, with the same prompts.
        let route: PCChat.Route = await PCChat.shared.decide(role: .character)
        if route == .unreachable {
            pcChatUnreachable(replyID: replyID)
            return
        }
        let onPC: Bool = route == .pc
        let local: InstalledChatModel? = chatModels.activeModel
        if !onPC && local == nil {
            characters.update(replyID) { (e: inout ChatEntry) in
                e.text = "To chat, download a chat model first: ☰ › Models › Chat models."
            }
            return
        }
        if photoBefore(replyID) != nil && !onPC && local?.hasVision != true {
            refuseBlindPhoto(replyID: replyID)
            return
        }
        do {
            if onPC {
                try await preparePCChat()
            } else if let model = local {
                try await ensureLoaded(model)
            }
            if Task.isCancelled { return }
            status = ""
            let skipThink: Bool = PCChat.shared.takeSkipThink()
            let think: Bool = onPC && !skipThink && PCChat.shared.think(conversation: conversation(containing: replyID)?.id, assistant: false)
            let started = Date()
            // A photo's text is only a short caption. Roleplay, a story, "describe" or an
            // intimate turn may be longer (~120 words Fast, ~250 Detailed).
            let long: Bool = !wantsPicture && ChatPrompts.wantsLongReply(userText)
            let maxTokens: Int = wantsPicture ? min(40, ChatSettingsStore.shared.settings.maxTokens(for: mode))
                : (long ? (mode == .fast ? 170 : 340) : ChatSettingsStore.shared.settings.maxTokens(for: mode))
            var base: [ChatTurn] = history(for: character, before: replyID)
            if long { base = ChatController.appending("\n\n" + ChatPrompts.longReplyHint, toLastUserIn: base) }
            // Reply language: decided by the app from the latest message (or an explicit request).
            base = ChatController.appending("\n\n" + replyLanguage(before: replyID).reminder, toLastUserIn: base)
            // Picture replies aren't streamed live: a refusal must be replaced before it's shown.
            var text: String = try await replyText(turns: base, maxTokens: think ? maxTokens + 1500 : maxTokens,
                                                   liveID: wantsPicture ? nil : replyID, thinking: think)
            // An edited prompt (app fix) that broke the reply (no <pic> line when one was needed, or an
            // empty / out-of-character reply): this message is made again with the built-in prompts.
            var customFailed = false
            if !builtInPrompts.contains(replyID) && !Task.isCancelled {
                let customSys: Bool = RulesStore.shared.isEdited("chat.systemPrompt")
                let customPic: Bool = RulesStore.shared.isEdited("chat.picPrompt") && picEnabled.contains(replyID)
                let noPic: Bool = customPic && picForced.contains(replyID) && ScenePic.parse(lastRawReply) == nil
                let broken: Bool = customSys && ChatController.needsRetry(text, name: character.name)
                if noPic || broken {
                    customFailed = true
                    builtInPrompts.insert(replyID)
                    picHandled.remove(replyID)
                    picLines[replyID] = nil
                    var again: [ChatTurn] = history(for: character, before: replyID)
                    if long { again = ChatController.appending("\n\n" + ChatPrompts.longReplyHint, toLastUserIn: again) }
                    again = ChatController.appending("\n\n" + replyLanguage(before: replyID).reminder, toLastUserIn: again)
                    base = again
                    text = try await replyText(turns: base, maxTokens: think ? maxTokens + 1500 : maxTokens,
                                               liveID: wantsPicture ? nil : replyID, thinking: think)
                }
            }
            let infoBase: String? = chatInfo(onPC: onPC, local: local, replyID: replyID, thinking: think)
            let info: String? = customFailed ? (infoBase.map { $0 + "\n" } ?? "") + "Custom prompt failed — used original" : infoBase
            markRanOut(replyID, onPC: onPC)
            if let info = info {
                characters.update(replyID) { (e: inout ChatEntry) in e.replyInfo = info }
            }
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
            // Same phrase / opening / emoji pattern as one of the last 3 replies: once more.
            let previous: [String] = recentReplies(before: replyID)
            if !wantsPicture && ChatPrompts.isRepetitive(text, previous: previous) && !Task.isCancelled {
                let fresh = ChatController.appending("\n\n" + ChatPrompts.freshReminder, toLastUserIn: base)
                let again = try await replyText(turns: fresh, maxTokens: maxTokens, liveID: nil)
                if !ChatController.needsRetry(again, name: character.name) && !ChatPrompts.isRepetitive(again, previous: previous) {
                    text = again
                }
            }
            // Texting length (a photo caption ~15 words); no "Imagine this…" narration.
            let words: Int = wantsPicture ? 15 : (long ? (mode == .fast ? 120 : 250) : mode.maxWords)
            text = ChatPrompts.shortened(text, maxWords: words)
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
    private func replyText(turns: [ChatTurn], maxTokens: Int, liveID: UUID?, thinking: Bool = false) async throws -> String {
        let raw = try await collect(turns: turns, maxTokens: maxTokens, temperature: nil, liveID: liveID, thinking: thinking)
        let text = ChatPrompts.visibleText(raw)
        // Stopped by the token limit: never a half word or half sentence.
        return lastHitLimit ? ChatPrompts.endAtSentence(text) : text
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
    private func collect(turns: [ChatTurn], maxTokens: Int, temperature: Float?, liveID: UUID?,
                         thinking: Bool = false) async throws -> String {
        var raw = ""
        var loopGuard = RepetitionGuard(limit: ChatSettingsStore.shared.settings.repeatStopLimit)
        var pieces = 0
        lastHitLimit = false
        let started = Date()
        var thinkEnd: Date? = nil
        for try await piece in engine.replyStream(turns: turns, maxTokens: liveID.map { picEnabled.contains($0) ? maxTokens + 80 : maxTokens } ?? maxTokens,
                                                  temperature: temperature,
                                                  thinking: thinking) {
            if thinkEnd == nil && piece.contains("</think>") { thinkEnd = Date() }
            raw += piece
            pieces += 1
            // The <pic> line closed: the picture starts now, while the text keeps streaming.
            if let id = liveID, picEnabled.contains(id), !picHandled.contains(id),
               raw.range(of: "</pic>", options: .caseInsensitive) != nil, let pic = ScenePic.parse(raw) {
                picHandled.insert(id)
                // The picture starts when the reply is written, so it can match what the reply says.
                picLines[id] = pic
            }
            // The <vid> line (a video): started when the reply is written.
            if let id = liveID, vidLines[id] == nil, raw.range(of: "</vid>", options: .caseInsensitive) != nil,
               let vid = ChatVideo.parse(raw) {
                vidLines[id] = vid
            }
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
        // PC thinking (reasoning_content): shown in the "Thought for Xs" row, never in the reply.
        if let id = liveID, raw.contains("<think>") {
            let split = ChatPrompts.splitThinking(raw, thinkingOn: true, finished: true)
            if let thought = split.thinking, !thought.isEmpty {
                let seconds: Double = (thinkEnd ?? Date()).timeIntervalSince(started)
                characters.update(id) { (e: inout ChatEntry) in
                    e.thinking = thought
                    e.thinkSeconds = seconds
                }
            }
        }
        // Stopped by the token limit (not by the model): the end may be a half sentence.
        lastHitLimit = pieces >= maxTokens - 1
        lastRawReply = raw
        return raw
    }

    /// Always ends the typing state, and never leaves an empty reply bubble.
    private func finishReply(_ replyID: UUID, wantsPicture: Bool, assistant: Bool = false) {
        releaseOllamaGate()
        PCLink.shared.warming = false
        // The <pic> line's picture starts now, matched to what the reply says.
        if let line = picLines.removeValue(forKey: replyID) {
            let replyText: String = characters.entry(tag: replyID.uuidString)?.entry.text ?? ""
            startScenePicture(replyID: replyID, pic: line, reply: ChatPrompts.visibleText(replyText))
        } else if picForced.contains(replyID), characters.entry(tag: replyID.uuidString)?.entry.imageStatus == nil {
            // The user asked for a picture but the reply has no picture line: never a refusal —
            // the picture is made anyway from the reply and the scene.
            let replyText: String = characters.entry(tag: replyID.uuidString)?.entry.text ?? ""
            startScenePicture(replyID: replyID, pic: PicLine(mode: .new, text: "looking at viewer, smile"),
                              reply: ChatPrompts.visibleText(replyText))
        }
        // The <vid> line's video (after its picture when the reply makes one).
        if let vid = vidLines.removeValue(forKey: replyID) { startVideo(replyID: replyID, line: vid) }
        // A <pic> picture that waited for the reply (iPhone chat + iPhone pictures) starts now.
        if let pending = pendingPics.removeValue(forKey: replyID) {
            isReplying = false
            pending()
        }
        picEnabled.remove(replyID)
        picForced.remove(replyID)
        builtInPrompts.remove(replyID)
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
            if trimmed.isEmpty || (!assistant && ChatPrompts.looksLikePromptText(trimmed)) {
                e.text = assistant ? "…" : ChatPrompts.fallbackLine(withPicture: wantsPicture || e.imageStatus != nil)
            }
        }
        isReplying = false
        writingID = nil
        status = ""
        replyTask = nil
        PCChat.shared.routing = false
    }

    /// The messages before this reply (last 20), plus the chat's memory notes. Pictures are
    /// never described in the history, so the model doesn't learn to write prompts itself.
    private func history(for character: ChatCharacter, before replyID: UUID) -> [ChatTurn] {
        if character.isAssistantChat { return assistantHistory(before: replyID) }
        let memory: String? = conversation(containing: replyID)?.memory
        var turns: [ChatTurn] = [ChatTurn(role: .system, content: ChatPrompts.system(for: character, mode: mode,
                                                                                     canSeeImages: canSeeImages,
                                                                                     memory: memory,
                                                                                     builtIn: builtInPrompts.contains(replyID)) + picInstruction(replyID)
                                                                                     + videoInstruction(replyID))]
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
        // The reply language is always the LAST line of the system prompt.
        turns[0] = ChatTurn(role: .system, content: turns[0].content + "\n\n" + replyLanguage(before: replyID).instruction)
        return vision ? ChatController.trimmed(turns, maxCharacters: ChatController.visionContextCharacters) : turns
    }

    /// The reply language: the latest user message decides (or an explicit request);
    /// older messages, memory and the character card never do.
    func replyLanguage(before replyID: UUID) -> ChatLanguage {
        let entries: [ChatEntry] = conversationEntries(containing: replyID)
        let before: [ChatEntry] = entries.firstIndex(where: { $0.id == replyID }).map { Array(entries[..<$0]) } ?? entries
        return ChatLanguage.forReply(userMessages: before.filter { $0.role == .user }.map { $0.text })
    }

    /// Her last 3 replies before this one (to catch repeated phrases).
    private func recentReplies(before replyID: UUID) -> [String] {
        let entries: [ChatEntry] = conversationEntries(containing: replyID)
        let before: [ChatEntry] = entries.firstIndex(where: { $0.id == replyID }).map { Array(entries[..<$0]) } ?? entries
        return before.filter { $0.role == .assistant && !$0.text.isEmpty }.suffix(3).map { $0.text }
    }

    /// Vision models read the whole chat in one go: keep it to about this many characters.
    nonisolated static var visionContextCharacters: Int { RulesStore.shared.int("num.chat.visionContext") }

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
    func requestPicture(replyID: UUID, character: ChatCharacter, scene: String, userText: String, newSeed: Bool,
                        extraNotes: String = "", pose overridePose: PoseState? = nil, leadingTags: [String] = []) {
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
        if character.isAssistantChat {
            // The Assistant's own prompt with Imagine's model and settings (no look, outfit
            // or pose state).
            let built: BuiltPrompt = PromptBuilder.assistantPicture(scene: scene, style: style, settings: base)
            var settings = base
            settings.batchSize = 1
            settings.negativePrompt = built.negative
            if newSeed { settings.seed = -1 }
            enqueuePicture(replyID: replyID, character: character, scene: scene, prompt: built.positive,
                           settings: settings, model: model, loras: models.enabledLoRAs, notes: "")
            return
        }
        // Chat pictures always use the chat > character > Imagine values (also Retry /
        // Regenerate, which don't come through the <pic> line).
        if let conv = conversation(containing: replyID)?.id {
            let resolved: ResolvedPictureConfig = ChatPictureSettings.shared.resolved(conv, character: character)
            var x: ChatPictureExtra = generator.chatExtras[replyID.uuidString] ?? ChatPictureExtra()
            if !x.isChat {
                x.isChat = true
                x.fast = false
                x.picMode = .new
                x.modeReason = "regenerate"
                x.size = (resolved.config.sdxl.width, resolved.config.sdxl.height)
                if resolved.config.sdxl.faceRef, let avatar = character.avatarURL { x.faceRef = avatar }
            }
            x.config = resolved.config
            x.configSources = resolved.sources
            x.serverModel = PCLink.shared.characterModel(character)
            generator.chatExtras[replyID.uuidString] = x
        }
        // Same builder as Imagine: outfit from the app, nudity words, Safe mode, negatives.
        let poses = poseBefore(replyID)
        RulesStore.shared.beginTracking()
        let convID: UUID? = conversation(containing: replyID)?.id
        let hair: String? = convID.flatMap { (id: UUID) -> String? in ChatPictureSettings.shared.state(id).hairstyle }
        let outfitNow: OutfitState = outfitBefore(replyID)
        let built: BuiltPrompt = PromptBuilder.chatPicture(character: character, scene: scene,
                                                           outfit: outfitNow, pose: overridePose ?? poses.now,
                                                           style: style, settings: base, leading: leadingTags,
                                                           hairstyle: hair)
        // The last pass on the server: look, the outfit actually worn, the requested pose / view.
        if var x = generator.chatExtras[replyID.uuidString] {
            var facts = ChatPromptFacts()
            facts.look = CharacterLook.withHairstyle(CharacterLook.tags(character.lookText), hair)
            let worn: OutfitState = built.outfit ?? outfitNow
            facts.outfit = worn.pieces
            facts.nude = worn.nude
            facts.male = character.isMale
            facts.requested = ChatPromptFinal.requestedTags(self.userText(before: replyID))
            facts.outfitChange = outfitChangeLine(replyID, now: worn)
            x.facts = facts
            let custom: [String] = RulesStore.shared.endTracking()
            if !custom.isEmpty { x.customRules = custom }
            generator.chatExtras[replyID.uuidString] = x
        } else {
            _ = RulesStore.shared.endTracking()
        }
        // Every tag once (the first one is kept).
        let prompt = ScenePic.dedupeTags(built.positive)
        var settings = ChatController.pictureSettings(base: base, character: character, model: model)
        settings.negativePrompt = built.negative
        // A fixed seed keeps the same composition: a new pose or view gets a new seed.
        let poseChanged: Bool = poses.lastPicture.map { (p: PoseState) -> Bool in p != poses.now } ?? false
        if newSeed || poseChanged { settings.seed = -1 }
        // <pic> chat pictures: the pose comes from the tags.
        if generator.chatExtras[replyID.uuidString] != nil {
            // "Same seed for the first picture": the character's seed only for the first picture of
            // a chat; after that a new seed each time (the look comes from the appearance tags).
            let first: Bool = conversation(containing: replyID).map { (c: ChatConversation) -> Bool in
                ChatPictureSettings.shared.state(c.id).lastPictureID == nil
            } ?? true
            settings.seed = (first && character.useFixedSeed) ? max(0, character.fixedSeed) : -1
        }
        var notes: String = built.notes ?? ""
        if !extraNotes.isEmpty { notes = extraNotes + (notes.isEmpty ? "" : "\n" + notes) }
        if poseChanged && character.useFixedSeed { notes += "\nNew seed: the pose or view changed" }
        var loras = ChatController.pictureLoRAs(models: models, character: character)
        // <pic> chat pictures: the fast preset (a DMD2 / Hyper speed LoRA with its steps / CFG).
        if generator.chatExtras[replyID.uuidString]?.fast == true, model?.isSDXL == true {
            ChatController.applyFastPreset(settings: &settings, loras: &loras, models: models)
        }
        // Chat picture settings: every value exactly as set (nothing forced by a preset).
        if let c = generator.chatExtras[replyID.uuidString]?.config {
            settings.steps = c.sdxl.steps
            settings.cfgScale = c.sdxl.cfg
            settings.sampler = ComfyNames.appSampler(c.sdxl.sampler, scheduler: c.sdxl.scheduler)
            settings.clipSkip = c.sdxl.clipSkip
            settings.hiresFix = c.sdxl.hires
            settings.hiresSteps = c.sdxl.hiresSteps
            settings.hiresStrength = c.sdxl.hiresDenoise
            let extraNeg: String = [c.sdxl.negative, generator.chatExtras[replyID.uuidString]?.extraNegative ?? ""]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            if !extraNeg.isEmpty { settings.negativePrompt = PromptHelper.mergeTags(settings.negativePrompt, extra: PromptHelper.tags(extraNeg)) }
        }
        // edit / remix: SDXL img2img from the previous picture (its seed, the character's denoise).
        if let x = generator.chatExtras[replyID.uuidString], let src = x.sdxlSource,
           let source = UIImage(contentsOfFile: src.path) {
            settings.strength = x.denoise ?? character.chatEditDenoise
            if let prev = gallery.items.first(where: { $0.imageURL == src }) { settings.seed = Int(prev.metadata.seed) }
            enqueuePicture(replyID: replyID, character: character, scene: scene, prompt: prompt,
                           settings: settings, model: model, loras: loras, notes: notes, source: source)
            return
        }
        enqueuePicture(replyID: replyID, character: character, scene: scene, prompt: prompt,
                       settings: settings, model: model, loras: loras, notes: notes)
    }

    /// Puts a chat picture in the generation queue (the chat model goes out of memory first).
    private func enqueuePicture(replyID: UUID, character: ChatCharacter, scene: String, prompt: String,
                                settings: GenerationSettings, model: ImportedModel?, loras: [ImportedLoRA], notes: String,
                                source: UIImage? = nil) {
        guard let generator = generator, let gallery = gallery else { return }
        characters.update(replyID) { (e: inout ChatEntry) in
            e.imageStatus = .queued
            e.imagePrompt = prompt
            e.scenePrompt = scene
            e.imageNote = VideoController.shared.isBusy && PCLink.shared.isCloud ? "Waiting for the video to finish…" : nil
            e.imageFile = nil
        }
        clearTag(replyID.uuidString)
        // Never stop a reply that is still streaming on this iPhone.
        if !(isReplying && !PCChat.shared.routing) { engine.unload() }
        let ok = generator.enqueue(prompt: prompt, mode: source == nil ? .generate : .edit, inputImage: source, mask: nil,
                                   settings: settings,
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
        // Every chat starts in the character's default outfit; the outfit state replaces it.
        var start = OutfitState()
        if let c = characterOwning(replyID) { start.pieces = PromptBuilder.defaultPieces(c, removed: []) }
        guard let i = entries.firstIndex(where: { $0.id == replyID }) else {
            return PromptBuilder.outfit(replaying: entries, start: start)
        }
        return PromptBuilder.outfit(replaying: Array(entries[..<i]), start: start)
    }

    /// "Outfit before → after": the outfit at the previous picture and now.
    func outfitChangeLine(_ replyID: UUID, now: OutfitState) -> String {
        let entries: [ChatEntry] = conversationEntries(containing: replyID)
        guard let i = entries.firstIndex(where: { $0.id == replyID }) else { return now.summary }
        let earlier: [ChatEntry] = Array(entries[..<i])
        let lastPic: Int? = earlier.lastIndex { (e: ChatEntry) -> Bool in e.role == .assistant && e.scenePrompt != nil }
        var start = OutfitState()
        if let c = characterOwning(replyID) { start.pieces = PromptBuilder.defaultPieces(c, removed: []) }
        let before: OutfitState = lastPic.map { (k: Int) -> OutfitState in
            PromptBuilder.outfit(replaying: Array(earlier[...k]), start: start)
        } ?? start
        return before.summary + " → " + now.summary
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
    /// Makes the character's avatar (portrait, 1:1) and returns an error or the seed used.
    /// Each call is a new "version": avatars of older versions still waiting or running are
    /// cancelled first (finished ones stay in the Gallery and the last-4 row). Avatars go to
    /// the front of the queue. With Fixed seed on, the avatar's seed becomes the character's
    /// seed, so chat pictures start from the same look.
    func generateAvatar(for character: ChatCharacter) -> (error: String?, seed: Int) {
        guard let generator = generator, let models = models, let settingsStore = settingsStore,
              let gallery = gallery else { return ("Not ready yet.", character.fixedSeed) }
        if character.age < ChatCharacter.minimumAge || ChatPrompts.mentionsMinor(character.appearance) {
            return ("Characters must be adults (18+).", character.fixedSeed)
        }
        let model: ImportedModel? = pictureModel(for: character)
        let style = ChatPromptStyle.forModel(model)
        let built: BuiltPrompt = PromptBuilder.avatarPrompt(character: character, style: style, settings: settingsStore.settings)
        var settings = ChatController.pictureSettings(base: settingsStore.settings, character: character, model: model)
        settings.negativePrompt = built.negative
        // 4 options at the base size, no hires (the chosen one gets the hires fix after).
        settings.hiresFix = false
        settings.batchSize = 1
        let onServer: Bool = PCLink.shared.isActive
        let side: Int = onServer || model?.isSDXL == true ? 1024 : 512
        settings.width = side
        settings.height = side
        let prefix = "avatarpick:" + character.id.uuidString
        generator.cancelTags(prefix: prefix, except: nil)
        avatarOptions[character.id] = []
        avatarOptionsPending[character.id] = 4
        avatarOptionsInfo[character.id] = nil
        generator.cancelTags(prefix: "avatarbatch:" + character.id.uuidString, except: nil)
        if onServer {
            // ONE job: batch_size 4, one prompt, one seed; "More" = a new job with a new seed.
            let seed: Int = Int(UInt32.random(in: 0...999_999_999))
            var s = settings
            s.seed = seed
            s.batchSize = 4
            let tag = "avatarbatch:" + character.id.uuidString + ":" + UUID().uuidString
            clearTag(tag)
            avatarBatchTag[character.id] = tag
            var x = ChatPictureExtra()
            x.fast = false
            x.size = (side, side)
            x.serverModel = PCLink.shared.characterModel(character)
            x.avatarBatch = true
            generator.chatExtras[tag] = x
            let ok = generator.enqueue(prompt: built.positive, mode: .generate, inputImage: nil, mask: nil, settings: s,
                                       model: model,
                                       loras: ChatController.pictureLoRAs(models: models, character: character),
                                       gallery: gallery, tag: tag, characterName: "Avatar · \(character.name)", first: true)
            guard ok else { return ("The picture queue is full.", character.fixedSeed) }
            return (nil, seed)
        }
        var firstSeed: Int = character.fixedSeed
        for n in 0..<4 {
            let seed: Int = Int(UInt32.random(in: 0...999_999_999))
            if n == 0 { firstSeed = seed }
            var s = settings
            s.seed = seed
            let tag = prefix + ":" + UUID().uuidString
            clearTag(tag)
            // The character's own model on the server; never a face reference.
            var x = ChatPictureExtra()
            x.fast = false
            x.size = (side, side)
            x.serverModel = PCLink.shared.characterModel(character)
            generator.chatExtras[tag] = x
            let ok = generator.enqueue(prompt: built.positive, mode: .generate, inputImage: nil, mask: nil, settings: s,
                                       model: model,
                                       loras: ChatController.pictureLoRAs(models: models, character: character),
                                       gallery: gallery, tag: tag, characterName: "Avatar · \(character.name)", first: n == 0)
            guard ok else { return ("The picture queue is full.", character.fixedSeed) }
        }
        return (nil, firstSeed)
    }

    /// The person tapped one of the 4 avatar options: it becomes the avatar now, and on the
    /// server it gets the hires fix (the sharper version replaces it when ready).
    func chooseAvatar(_ item: GalleryItem, for character: ChatCharacter) {
        if let image = UIImage(contentsOfFile: item.imageURL.path) {
            characters.setAvatar(image, for: character.id)
            rememberAvatar(item.id, for: character.id)
        }
        avatarOptions[character.id] = nil
        avatarOptionsPending[character.id] = nil
        avatarBatchTag[character.id] = nil
        if character.useFixedSeed, var saved = characters.character(character.id) {
            saved.fixedSeed = Int(item.metadata.seed)
            characters.save(saved)
        }
        if PCLink.shared.isActive, let gallery = gallery {
            generator?.hiresAvatar(item, character: character, tag: "avatar:" + character.id.uuidString + ":hires", gallery: gallery)
        }
    }

    // MARK: Avatars

    /// The last 4 generated avatars of a character (Gallery file names), newest first.
    func avatarHistory(for id: UUID) -> [String] {
        let all = UserDefaults.standard.dictionary(forKey: "chat.avatarHistory") as? [String: [String]] ?? [:]
        return all[id.uuidString] ?? []
    }

    private func rememberAvatar(_ file: String, for id: UUID) {
        var all = UserDefaults.standard.dictionary(forKey: "chat.avatarHistory") as? [String: [String]] ?? [:]
        var list: [String] = all[id.uuidString] ?? []
        list.removeAll { $0 == file }
        list.insert(file, at: 0)
        all[id.uuidString] = Array(list.prefix(4))
        UserDefaults.standard.set(all, forKey: "chat.avatarHistory")
        avatarHistoryVersion += 1
    }

    // MARK: Results

    private func applyResults(_ results: [String: GalleryItem]) {
        for (tag, item) in results where !handledTags.contains(tag) {
            handledTags.insert(tag)
            JobBreadcrumb.finish(tag: tag)
            if tag.hasPrefix("avatarbatch:") { continue }  // all 4 at once via taggedBatches
            if tag.hasPrefix("avatarpick:") {
                // One of the 4 avatar options (the person picks one).
                let idText = String(String(tag.dropFirst("avatarpick:".count)).prefix(36))
                if let id = UUID(uuidString: idText) {
                    avatarOptions[id, default: []].append(item.id)
                    avatarOptionsPending[id] = max(0, (avatarOptionsPending[id] ?? 1) - 1)
                }
                continue
            }
            if tag.hasPrefix("avatar:") {
                // "avatar:<character id>:<version>"
                let idText = String(String(tag.dropFirst("avatar:".count)).prefix(36))
                if let id = UUID(uuidString: idText), let image = UIImage(contentsOfFile: item.imageURL.path) {
                    characters.setAvatar(image, for: id)
                    rememberAvatar(item.id, for: id)
                }
                continue
            }
            if let found = characters.entry(tag: tag), let image = UIImage(contentsOfFile: item.imageURL.path) {
                characters.setPersonaAvatarIfNeeded(conversationID: found.conversationID, image: image)
            }
            guard let found = characters.entry(tag: tag) else { continue }
            // The chat's scene state remembers its last picture (the Qwen edit source).
            var sceneState: SceneState = ChatPictureSettings.shared.state(found.conversationID)
            sceneState.lastPictureID = item.id
            if generator?.chatExtras[tag]?.picMode == .new { sceneState.lastNewPictureID = item.id }
            // A video waiting for this picture (first frame) starts now.
            if let vid = videoAfterPicture.removeValue(forKey: found.entry.id) {
                startVideo(replyID: found.entry.id, line: vid, frame: item)
            }
            ChatPictureSettings.shared.setState(sceneState, found.conversationID)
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

    /// The 4 avatar options of one job: all shown in the grid at once.
    private func applyAvatarBatches(_ batches: [String: [GalleryItem]]) {
        for (id, tag) in avatarBatchTag {
            guard let items = batches[tag] else { continue }
            avatarOptions[id] = items.map { (i: GalleryItem) -> String in i.id }
            avatarOptionsPending[id] = 0
            if let s = generator?.taggedBatchSeconds[tag] {
                avatarOptionsInfo[id] = String(format: "%d options in one job: %.0f s", items.count, s)
            }
        }
    }

    private func applyFailures(_ failures: [String: String]) {
        for (tag, message) in failures where !handledTags.contains(tag) {
            handledTags.insert(tag)
            if tag.hasPrefix("avatarpick:"), let id = UUID(uuidString: String(String(tag.dropFirst("avatarpick:".count)).prefix(36))) {
                avatarOptionsPending[id] = max(0, (avatarOptionsPending[id] ?? 1) - 1)
            }
            if tag.hasPrefix("avatarbatch:"), let id = UUID(uuidString: String(String(tag.dropFirst("avatarbatch:".count)).prefix(36))),
               avatarBatchTag[id] == tag {
                avatarOptionsPending[id] = 0
                avatarOptionsInfo[id] = "Couldn't make the options: " + message
            }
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

// MARK: - Assistant chats

extension ChatController {
    /// Assistant chats: a normal AI assistant (no roleplay wrapper, no look). Fast, Smart or
    /// Think; pictures only when clearly asked, with a prompt it writes itself.
    fileprivate func runAssistant(character: ChatCharacter, userText: String, replyID: UUID, wantsPicture: Bool) async {
        defer { finishReply(replyID, wantsPicture: wantsPicture, assistant: true) }
        await waitForVideo(name: character.name)
        let route: PCChat.Route = await PCChat.shared.decide(role: .assistant)
        if route == .unreachable {
            pcChatUnreachable(replyID: replyID)
            return
        }
        let onPC: Bool = route == .pc
        let local: InstalledChatModel? = chatModels.model(assistant: true)
        if !onPC && local == nil {
            characters.update(replyID) { (e: inout ChatEntry) in
                e.text = "To chat, download a chat model first: ☰ › Models › Chat models."
            }
            return
        }
        let photo: URL? = photoBefore(replyID)
        if photo != nil && !onPC && local?.hasVision != true {
            refuseBlindPhoto(replyID: replyID)
            return
        }
        do {
            // "Turn this into a prompt" with a photo: the Prompt helper's format, no thinking.
            if !onPC, let p = photo, PromptHelper.asksForPrompt(userText) {
                try await assistantPhotoPrompt(userText: userText, photo: p, replyID: replyID)
                return
            }
            if onPC {
                try await preparePCChat()
            } else if let model = local {
                try await ensureLoaded(model)
            }
            if Task.isCancelled { return }
            status = ""
            if wantsPicture {
                try await assistantPicture(character: character, userText: userText, replyID: replyID)
                return
            }
            let started = Date()
            // A photo is looked at without thinking (thinking about pixels is slow and useless).
            let chosen: AssistantMode = AssistantSettings.shared.mode
            let mode: AssistantMode = (photo != nil && chosen == .think) ? .smart : chosen
            var turns: [ChatTurn] = history(for: character, before: replyID)
            // Casual chat / flirting / roleplay: a texting reply, no Markdown structure.
            let casual: Bool = ChatPrompts.isCasual(userText)
            if casual {
                turns = ChatController.appending("\n\n[This is casual chat: reply like a person texting, with no headings, bold or lists.]",
                                                 toLastUserIn: turns)
            }
            turns = ChatController.appending("\n\n" + replyLanguage(before: replyID).reminder, toLastUserIn: turns)
            let skipThink: Bool = PCChat.shared.takeSkipThink()
            let pcThink: Bool? = onPC ? (!skipThink && PCChat.shared.think(conversation: conversation(containing: replyID)?.id, assistant: true)) : nil
            let result = try await assistantAnswer(turns: turns, mode: mode, replyID: replyID, think: pcThink)
            let imageInfo: String? = chatInfo(onPC: onPC, local: local, replyID: replyID, thinking: pcThink ?? false)
            markRanOut(replyID, onPC: onPC)
            let seconds = Date().timeIntervalSince(started)
            let answer: String = casual ? ChatPrompts.plainText(result.answer) : result.answer
            characters.update(replyID) { (e: inout ChatEntry) in
                e.text = answer.isEmpty ? "…" : answer
                e.replyInfo = imageInfo
                e.thinking = result.thinking
                e.thinkSeconds = result.thinkSeconds
                e.replySeconds = seconds
            }
            if Task.isCancelled { return }
            // Follow-up chips only after informational answers.
            if !casual { await assistantSuggestions(question: userText, answer: answer, replyID: replyID) }
            if Task.isCancelled { return }
            await updateAssistantMemoryIfDue(replyID: replyID)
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

    /// Streams the answer (Think: the thinking first, shown in its own row). Thinking is
    /// capped; at the cap the model is asked to answer now.
    fileprivate func assistantAnswer(turns: [ChatTurn], mode: AssistantMode, replyID: UUID,
                                     think: Bool? = nil) async throws -> (answer: String, thinking: String?, thinkSeconds: Double?) {
        // On the PC the chat's Think toggle decides; on the iPhone the Assistant mode.
        let thinkingOn: Bool = think ?? (mode == .think)
        let settings: ChatGenerationSettings = AssistantSettings.generation
        let maxTokens: Int = thinkingOn ? AssistantMode.thinkingCap + mode.answerTokens : mode.answerTokens
        var raw = ""
        var pieces = 0
        var thinkPieces = 0
        let thinkStart = Date()
        var thinkEnd: Date? = nil
        var capped = false
        var loopGuard = RepetitionGuard(limit: settings.repeatStopLimit)
        for try await piece in engine.replyStream(turns: turns, maxTokens: maxTokens, temperature: nil,
                                                  thinking: thinkingOn, settings: settings) {
            raw += piece
            pieces += 1
            if pieces <= 40 && pieces % 8 == 0 && GarbageDetector.isGarbage(raw) { throw ChatEngineError.garbage }
            if loopGuard.add(piece, total: raw) {
                raw = RepetitionGuard.trimmed(raw, lastPiece: piece)
                break
            }
            let split = ChatPrompts.splitThinking(raw, thinkingOn: thinkingOn, finished: false)
            if thinkingOn && !split.done {
                thinkPieces += 1
                if thinkPieces >= AssistantMode.thinkingCap { capped = true; break }
            } else if thinkingOn && thinkEnd == nil {
                thinkEnd = Date()
            }
            if pieces % 3 == 0 || split.done {
                let answer: String = ChatPrompts.stripThinking(split.answer)
                characters.update(replyID, persist: false) { (e: inout ChatEntry) in
                    e.thinking = split.thinking
                    e.text = answer
                }
            }
            if Task.isCancelled { break }
        }
        let final = ChatPrompts.splitThinking(raw, thinkingOn: thinkingOn, finished: !capped)
        var answer: String = ChatPrompts.stripThinking(final.answer)
        if !capped && pieces >= maxTokens - 1 { answer = ChatPrompts.endAtSentence(answer) }
        if capped && !Task.isCancelled {
            // Thought long enough: answer now (without thinking).
            thinkEnd = Date()
            let now = ChatController.appending("\n\n(Stop thinking. Give your final answer now.)", toLastUserIn: turns)
            answer = ""
            var count = 0
            for try await piece in engine.replyStream(turns: now, maxTokens: mode.answerTokens, temperature: nil,
                                                      thinking: false, settings: settings) {
                answer += piece
                count += 1
                if count % 3 == 0 {
                    let shown: String = ChatPrompts.stripThinking(answer)
                    characters.update(replyID, persist: false) { (e: inout ChatEntry) in e.text = shown }
                }
                if Task.isCancelled { break }
            }
            answer = ChatPrompts.stripThinking(answer)
            if count >= mode.answerTokens - 1 { answer = ChatPrompts.endAtSentence(answer) }
        }
        let thought: String? = final.thinking.flatMap { (t: String) -> String? in t.isEmpty ? nil : t }
        let seconds: Double? = thought == nil ? nil : (thinkEnd ?? Date()).timeIntervalSince(thinkStart)
        return (answer.trimmingCharacters(in: .whitespacesAndNewlines), thought, seconds)
    }

    /// Two short follow-up questions under the answer (one quick extra pass).
    fileprivate func assistantSuggestions(question: String, answer: String, replyID: UUID) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !answer.isEmpty else { return }
        let turns: [ChatTurn] = [
            ChatTurn(role: .system, content: "You suggest short follow-up questions."),
            ChatTurn(role: .user, content: ChatPrompts.suggestionsRequest(question: q, answer: answer))
        ]
        guard let raw = try? await collect(turns: turns, maxTokens: 48, temperature: 0.5, liveID: nil) else { return }
        let list: [String] = ChatPrompts.parseSuggestions(raw)
        guard !list.isEmpty else { return }
        characters.update(replyID) { (e: inout ChatEntry) in e.suggestions = list }
    }

    /// Every 6 messages in an Assistant chat: facts the user shared go into the memory
    /// (Settings › Chat › Memory).
    fileprivate func updateAssistantMemoryIfDue(replyID: UUID) async {
        guard let conv = conversation(containing: replyID) else { return }
        let userCount = conv.messages.filter { $0.role == .user }.count
        guard userCount > 0, userCount % 6 == 0 else { return }
        let transcript: [(role: ChatRole, text: String)] = conv.messages.map { (e: ChatEntry) -> (role: ChatRole, text: String) in
            (role: e.role, text: e.text)
        }
        let previous: String = AssistantSettings.shared.memory
        let turns: [ChatTurn] = [
            ChatTurn(role: .system, content: ChatPrompts.memorySystem),
            ChatTurn(role: .user, content: ChatPrompts.memoryRequest(previous: previous.isEmpty ? nil : previous,
                                                                     transcript: transcript))
        ]
        guard let raw = try? await collect(turns: turns, maxTokens: 120, temperature: 0.3, liveID: nil),
              let notes = ChatPrompts.cleanMemory(raw) else { return }
        AssistantSettings.shared.memory = notes
    }

    /// "Create an image of…": one short caption, then the Assistant writes the prompt.
    fileprivate func assistantPicture(character: ChatCharacter, userText: String, replyID: UUID) async throws {
        let caption = ChatPrompts.assistantCaption(for: userText)
        characters.update(replyID) { (e: inout ChatEntry) in e.text = caption }
        status = "Writing the picture…"
        JobBreadcrumb.update(stage: "Writing prompt")
        characters.update(replyID, persist: false) { (e: inout ChatEntry) in e.imageNote = "Writing prompt…" }
        let started = Date()
        let entries: [ChatEntry] = conversationEntries(containing: replyID)
        let before: [ChatEntry] = entries.firstIndex(where: { $0.id == replyID }).map { Array(entries[..<$0]) } ?? entries
        let transcript: [(role: ChatRole, text: String)] = before.map { (e: ChatEntry) -> (role: ChatRole, text: String) in
            (role: e.role, text: e.text)
        }
        let style = ChatPromptStyle.forModel(pictureModel(for: character))
        let safe: Bool = settingsStore?.settings.safeMode ?? false
        let turns: [ChatTurn] = [
            ChatTurn(role: .system, content: ChatPrompts.assistantSceneSystem(style: style, safeMode: safe)),
            ChatTurn(role: .user, content: ChatPrompts.assistantSceneRequest(transcript: transcript))
        ]
        let raw = try await collect(turns: turns, maxTokens: 90, temperature: 0.4, liveID: nil)
        guard let scene = ChatPrompts.cleanScene(raw), !skippedPictures.contains(replyID) else {
            JobBreadcrumb.finish(tag: replyID.uuidString)
            characters.update(replyID) { (e: inout ChatEntry) in
                if e.imageStatus == .queued {
                    e.imageStatus = .failed
                    e.imageNote = "Couldn't describe the picture. Ask again or tap Retry."
                }
            }
            return
        }
        stageNotes[replyID] = GenerationController.stageLine("Prompt", Date().timeIntervalSince(started),
                                                             ModelMemoryManager.freeBytes())
        requestPicture(replyID: replyID, character: character, scene: scene, userText: userText, newSeed: false)
    }

    /// Assistant history: its own system prompt (instructions, date, memory), up to ~8k
    /// tokens of chat (oldest messages dropped first). Pictures are a short note.
    fileprivate func assistantHistory(before replyID: UUID) -> [ChatTurn] {
        let model: InstalledChatModel? = chatModels.model(assistant: true)
        let vision: Bool = model?.hasVision == true
        let mode: AssistantMode = AssistantSettings.shared.mode
        var turns: [ChatTurn] = [ChatTurn(role: .system,
                                          content: AssistantSettings.shared.systemPrompt(canSeeImages: vision, mode: mode))]
        let all: [ChatEntry] = conversationEntries(containing: replyID)
        let upTo: ArraySlice<ChatEntry>
        if let i = all.firstIndex(where: { $0.id == replyID }) { upTo = all[..<i] } else { upTo = all[...] }
        let recent = upTo.suffix(80)
        let lastUserID: UUID? = recent.last(where: { $0.role == .user })?.id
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
                        text = "(I sent you a photo earlier.)"
                    }
                }
                if !text.isEmpty || !images.isEmpty { turns.append(ChatTurn(role: .user, content: text, images: images)) }
            case .assistant:
                var text = e.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if e.imageStatus == .done, let scene = e.scenePrompt {
                    let words: String = scene.split(separator: " ").prefix(12).joined(separator: " ")
                    text = "[Made an image: \(words)]"
                }
                if !text.isEmpty && text != "…" { turns.append(ChatTurn(role: .assistant, content: text)) }
            }
        }
        // Qwen3.5 reads long chats in chunks; other vision models read them in one go.
        let budget: Int = (vision && model?.modelType != "qwen3_5")
            ? ChatController.visionContextCharacters : AssistantSettings.contextCharacters
        turns[0] = ChatTurn(role: .system, content: turns[0].content + "\n\n" + replyLanguage(before: replyID).instruction)
        return ChatController.trimmed(turns, maxCharacters: budget)
    }

    /// A suggestion chip was tapped: sent like a typed message.
    func sendSuggestion(_ text: String) {
        guard !isReplying else { return }
        send(text)
    }
}

// MARK: - Prompt helper (Imagine) and photo → prompt (Assistant)

enum PromptHelperError: LocalizedError {
    case noModel, noVision
    var errorDescription: String? {
        switch self {
        case .noModel: return "Download a chat model first (☰ › Models › Chat models)."
        case .noVision: return "No installed chat model can see images. Download a vision model (e.g. Qwen3.5 4B) to turn photos into prompts."
        }
    }
}

extension ChatController {
    /// Chat on the PC: wait for a picture to finish, then (right after a picture) ComfyUI
    /// frees the GPU before the chat model loads. Only one is in the 8 GB at a time.
    func preparePCChat() async throws {
        while generator?.isGenerating == true && !describingForImage {
            status = "Waiting for the picture to finish…"
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        if PCChat.shared.imageRanSinceChat {
            status = "Switching to chat model…"
            await PCChat.shared.prepareForChat()
        }
        // Cloud GPU (Ollama): one request at a time, the chat model fully on the GPU.
        if PCChat.shared.activeCloudServer != nil && !ollamaGateHeld {
            status = "Loading chat…"
            await OllamaGate.shared.acquire()
            ollamaGateHeld = true
            await OllamaGate.shared.prepare()
        }
        status = ""
        PCChat.shared.routing = true
    }

    /// The PC chat server can't be reached (engine is My PC): one tap to use the iPhone.
    func pcChatUnreachable(replyID: UUID) {
        if let cloud = PCChat.shared.activeCloudServer {
            cloudChatOffline(replyID: replyID, name: cloud.name)
            return
        }
        characters.update(replyID) { (e: inout ChatEntry) in
            e.text = "⚠️ PC chat not reachable (" + PCChat.shared.serverLabel + ")."
            if e.imageStatus == .queued { e.imageStatus = nil; e.imageNote = nil }
        }
        PopupCenter.shared.choice("PC chat not reachable",
                                  message: "Tried " + PCChat.shared.serverLabel + ". Is the PC on, LM Studio's server running and Tailscale connected?",
                                  confirmTitle: "Use iPhone model", cancelTitle: "Cancel",
                                  onConfirm: { [weak self] in
            guard let self = self else { return }
            PCChat.shared.forceLocal = true
            if let found = self.characters.entry(tag: replyID.uuidString) { self.regenerate(found.entry) }
        }, onCancel: {})
    }

    /// The Cloud GPU chat server doesn't answer: Use My PC / Edit address / Use iPhone.
    func cloudChatOffline(replyID: UUID, name: String) {
        characters.update(replyID) { (e: inout ChatEntry) in
            e.text = "⚠️ \(name) offline."
            if e.imageStatus == .queued { e.imageStatus = nil; e.imageNote = nil }
        }
        PopupCenter.shared.choice3("\(name) offline",
                                   message: "The chat server on \(name) (" + PCChat.shared.address + ") didn't answer. It may have been stopped or destroyed.",
                                   confirmTitle: "Use My PC", secondaryTitle: "Edit address", cancelTitle: "Use iPhone",
                                   onConfirm: { [weak self] in
            PCChat.shared.chatServerKey = "mypc"
            // The picked Cloud models would send it back there: My PC's own model instead.
            PCChat.shared.choose(nil, for: .character)
            PCChat.shared.choose(nil, for: .assistant)
            PCChat.shared.requestKey = nil
            self?.regenerateReply(replyID)
        }, onSecondary: { [weak self] in
            self?.generator?.onOpenServers?()
        }, onCancel: { [weak self] in
            PCChat.shared.forceLocal = true
            self?.regenerateReply(replyID)
        })
    }

    private func regenerateReply(_ replyID: UUID) {
        if let found = characters.entry(tag: replyID.uuidString) { regenerate(found.entry) }
    }

    /// Info under a reply: engine, model, speed (PC) and whether the photo was seen.
    /// Extend: a short tag description of the ORIGINAL picture (person, clothing with
    /// colours, room, lighting) from the PC LM Studio model or the iPhone vision model.
    /// nil when no vision model is available or it fails.
    func describeForExtend(_ image: UIImage) async -> String? {
        guard !isReplying, let data = image.jpegData(compressionQuality: 0.9) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("extend-\(UUID().uuidString).jpg")
        guard (try? data.write(to: url)) != nil else { return nil }
        describingForImage = true
        defer {
            describingForImage = false
            releaseOllamaGate()
            PCChat.shared.routing = false
            try? FileManager.default.removeItem(at: url)
        }
        let pc = PCChat.shared
        var onPC = false
        if pc.baseURL != nil && (pc.usesPC(.assistant) || pc.usesPC(.character) || pc.pcModel(for: .helper) != nil) {
            let role: PCChatRole = pc.pcModel(for: .helper) != nil ? .helper : (pc.usesPC(.assistant) ? .assistant : .character)
            onPC = await pc.decide(role: role) == .pc
        }
        do {
            if onPC {
                try await preparePCChat()
            } else {
                guard let v = visionModel else { return nil }
                try await ensureLoaded(v)
            }
            let turns: [ChatTurn] = [
                ChatTurn(role: .system, content: "You describe photos as short English tags for an image model."),
                ChatTurn(role: .user,
                         content: "Describe this picture as comma-separated tags (at most 25): the person (gender, hair), clothing with colours, the background / room, the lighting. Only the tags, one line.",
                         images: [url])
            ]
            let raw = try await collect(turns: turns, maxTokens: 90, temperature: 0.2, liveID: nil)
            var text = ChatPrompts.stripThinking(raw).replacingOccurrences(of: "\n", with: " ")
            for prefix in ["POSITIVE:", "Tags:", "tags:"] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: " .\"'`"))
            if !onPC { engine.unload() }
            return text.isEmpty ? nil : String(text.prefix(320))
        } catch {
            if !onPC { engine.unload() }
            return nil
        }
    }

    /// PC reply that ended while still thinking: a note with "Retry without thinking".
    func markRanOut(_ replyID: UUID, onPC: Bool) {
        let ran: Bool = onPC && PCChat.shared.stats.ranOut
        characters.update(replyID) { (e: inout ChatEntry) in
            if ran { e.note = PCChat.ranOutNote } else if e.note == PCChat.ranOutNote { e.note = nil }
        }
    }

    /// "Retry without thinking" under a reply that ran out of space while thinking.
    func retryWithoutThinking(_ entry: ChatEntry) {
        guard !isReplying else { return }
        characters.update(entry.id) { (e: inout ChatEntry) in e.note = nil }
        PCChat.shared.skipThinkOnce = true
        if let fresh = characters.entry(tag: entry.tag)?.entry { regenerate(fresh) } else { regenerate(entry) }
    }

    func chatInfo(onPC: Bool, local: InstalledChatModel?, replyID: UUID, thinking: Bool = false) -> String? {
        var lines: [String] = []
        if onPC {
            var line = "Engine: \(PCChat.shared.serverName)\(PCChat.shared.activeCloudServer == nil ? " (LM Studio)" : "")\(ChatController.serverGPU) · \(PCChat.shared.activeModel ?? PCChat.shared.effectiveModel ?? "?")"
            if let s = PCChat.shared.stats.text { line += " · " + s }
            lines.append(line)
            lines.append("Chat server: " + (PCChat.shared.activeCloudServer == nil ? "PC" : PCChat.shared.serverName) + " · " + PCChat.shared.address)
            lines.append("Think: " + (thinking ? "on" : "off (reasoning_effort: none)"))
            if PCChat.shared.activeCloudServer != nil {
                let gate = OllamaGate.shared
                if !gate.lastNote.isEmpty { lines.append("Chat model: " + gate.lastNote) }
                if let w = gate.lastWarning { lines.append("⚠️ " + w) }
                // Ollama /api/chat: load time, prompt tokens, reading / writing speed, split, total.
                lines.append(contentsOf: PCChat.shared.stats.nativeLines)
            }
            if photoBefore(replyID) != nil { lines.append("Image sent to model: yes (JPEG, ≤ 1024 px)") }
        } else {
            if let m = local { lines.append("Engine: iPhone · \(m.name)") }
            if let image = engine.lastImageInfo.text { lines.append(image) }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// The user message right before this reply had a photo (its file URL).
    func photoBefore(_ replyID: UUID) -> URL? {
        let entries: [ChatEntry] = conversationEntries(containing: replyID)
        let before: [ChatEntry] = entries.firstIndex(where: { $0.id == replyID }).map { Array(entries[..<$0]) } ?? entries
        guard let user = before.last(where: { $0.role == .user }), let file = user.photoFile else { return nil }
        return CharacterStore.attachmentsFolder.appendingPathComponent(file)
    }

    /// A chat model that can see images: the Assistant model, the Character model, then any.
    var visionModel: InstalledChatModel? {
        let candidates: [InstalledChatModel?] = [chatModels.assistantModel, chatModels.activeModel]
        if let m = candidates.compactMap({ $0 }).first(where: { $0.hasVision }) { return m }
        return chatModels.installed.first { $0.hasVision && !chatModels.isUnsupported($0.repo) }
    }

    /// The photo can't be seen by this model: say so instead of answering blindly.
    fileprivate func refuseBlindPhoto(replyID: UUID) {
        characters.update(replyID) { (e: inout ChatEntry) in
            e.text = "This chat model can't see images — switch to a vision model (Settings › Chat)."
            e.replyInfo = "Image sent to model: no (this chat model has no vision part)"
        }
    }

    /// Runs the Prompt helper with the chat model (the Character model; a vision model for
    /// photos): no thinking, temperature 0.3, ~200 tokens. The chat model is loaded through
    /// the memory manager and must be unloaded by the caller before images are made.
    fileprivate func helperRun(text: String, photo: URL?, choice: HelperStyle) async throws -> HelperResult {
        // A PC model picked for the Prompt helper: LM Studio writes it.
        let route: PCChat.Route = await PCChat.shared.decide(role: .helper)
        if route == .unreachable { throw PCChatError.unreachable("Prompt helper model") }
        defer { if route == .pc && !isReplying { PCChat.shared.routing = false } }
        if route == .pc {
            helperStage = "Writing prompt…"
            try await preparePCChat()
        } else {
            let model: InstalledChatModel?
            if photo != nil {
                guard let v = visionModel else { throw PromptHelperError.noVision }
                model = v
            } else {
                model = chatModels.helperModel ?? chatModels.activeModel
            }
            guard let m = model else { throw PromptHelperError.noModel }
            helperStage = engine.loadedRepo == m.repo ? "Writing prompt…" : "Loading helper…"
            try await ensureLoaded(m)
        }
        helperStage = "Writing prompt…"
        let imageModel: ImportedModel? = models?.selectedModel
        let style = PromptHelper.style(model: imageModel, choice: choice, text: text)
        let system = PromptHelper.systemPrompt(instructions: AssistantSettings.shared.helperInstructions, style: style)
        var request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if request.isEmpty { request = "Turn this photo into a prompt." }
        if choice == .improve { request = "Improve and clean up this prompt: " + request }
        request += "\n\n[Answer with only the two lines POSITIVE: and NEGATIVE:, in English.]"
        let turns: [ChatTurn] = [
            ChatTurn(role: .system, content: system),
            ChatTurn(role: .user, content: request, images: photo.map { [$0] } ?? [])
        ]
        // Only the two lists, no thinking, ≤ 120 tokens; stop as soon as NEGATIVE is written.
        var raw = ""
        for try await piece in engine.replyStream(turns: turns, maxTokens: 120, temperature: 0.3, reuseCache: false) {
            raw += piece
            if let r = raw.range(of: "NEGATIVE:", options: .caseInsensitive), raw[r.upperBound...].contains("\n") { break }
            if Task.isCancelled { break }
        }
        return PromptHelper.parse(raw, original: text, style: style, sdxl: imageModel?.isSDXL == true)
    }

    /// Imagine's Prompt helper button. Calls back on the main actor; the chat model is
    /// unloaded right after (before any picture is made).
    func improvePrompt(text: String, photo: UIImage?, choice: HelperStyle,
                       completion: @escaping (Result<HelperResult, Error>) -> Void) {
        guard !isReplying, !helperBusy else { return }
        helperBusy = true
        helperTask = Task { [weak self] in
            guard let self = self else { return }
            let url: URL? = photo.flatMap { ChatController.savePhoto($0) }
                .map { CharacterStore.attachmentsFolder.appendingPathComponent($0) }
            do {
                let result = try await self.helperRun(text: text, photo: url, choice: choice)
                // Kept loaded for "Try again" / a style switch; unloaded before any picture.
                self.helperBusy = false
                self.helperStage = ""
                self.status = ""
                if !Task.isCancelled { completion(.success(result)) }
            } catch {
                self.engine.unload()
                self.helperBusy = false
                self.helperStage = ""
                self.status = ""
                if !(error is CancellationError) && !Task.isCancelled { completion(.failure(error)) }
            }
        }
    }

    func stopPromptHelper() {
        helperTask?.cancel()
        helperBusy = false
        helperStage = ""
    }

    /// While the person types in Imagine: load the Prompt helper model in the background, so
    /// the wand answers faster. Only when nothing else runs and memory allows; it's unloaded
    /// automatically before any picture is made.
    func preloadPromptHelper() {
        guard !isReplying, !helperBusy, !preloadingHelper, let generator = generator, !generator.isGenerating,
              PCChat.shared.pcModel(for: .helper) == nil,
              generator.queue.isEmpty, let m = chatModels.helperModel, engine.loadedRepo != m.repo,
              chatModels.verified.contains(m.repo) else { return }
        let free = ModelMemoryManager.freeBytes()
        guard free <= 0 || free > Double(m.sizeBytes) * 1.2 + 1.5e9 else { return }
        preloadingHelper = true
        Task { [weak self] in
            guard let self = self else { return }
            try? await self.engine.load(m)
            self.preloadingHelper = false
        }
    }

    /// Assistant chat: "turn this photo into a prompt" → two code blocks + size, no thinking.
    fileprivate func assistantPhotoPrompt(userText: String, photo: URL, replyID: UUID) async throws {
        let result = try await helperRun(text: userText, photo: photo, choice: .auto)
        let info: String? = engine.lastImageInfo.text
        let sdxl: Bool = models?.selectedModel?.isSDXL == true
        characters.update(replyID) { (e: inout ChatEntry) in
            e.text = PromptHelper.chatReply(result, sdxl: sdxl)
            e.helperPositive = result.positive
            e.helperNegative = result.negative
            e.helperSize = result.sizeID
            e.replyInfo = info
        }
    }
}

// MARK: - Character pictures from the reply's <pic> line

extension ChatController {
    /// The picture rule for this reply's system prompt ("" = pictures off).
    fileprivate func picInstruction(_ replyID: UUID) -> String {
        guard picEnabled.contains(replyID), let conv = conversation(containing: replyID)?.id else { return "" }
        let s = ChatPictureSettings.shared
        let qwenEdits: Bool = s.engine(conv) == .sdxlQwen && PCLink.shared.isActive && PCLink.shared.lists(for: PCLink.shared.activeKey).qwenReady
        guard let rule = ScenePic.instruction(mode: s.mode(conv), forced: picForced.contains(replyID),
                                              hasPrevious: s.state(conv).lastPictureID != nil,
                                              lastView: s.state(conv).lastView, qwenEdits: qwenEdits,
                                              builtIn: builtInPrompts.contains(replyID)) else { return "" }
        return "\n\n" + rule
    }

    /// The person's message this reply answers ("" if none).
    fileprivate func userText(before replyID: UUID) -> String {
        let entries: [ChatEntry] = conversationEntries(containing: replyID)
        guard let i = entries.firstIndex(where: { $0.id == replyID }) else { return "" }
        return entries[..<i].last { $0.role == .user }?.text ?? ""
    }

    /// One chat picture at a time per chat: older pictures of this chat that haven't started
    /// yet leave the queue (a newer message needs a picture).
    fileprivate func dropOlderWaitingPictures(conversation conv: UUID, newer replyID: UUID) {
        guard let generator = generator else { return }
        let entries: [ChatEntry] = characters.entries(conversation: conv)
        for e in entries where e.id != replyID && e.imageStatus == .queued {
            let tag: String = e.id.uuidString
            if generator.isQueued(tag: tag) {
                generator.cancelTagged(tag)
                characters.update(e.id) { (x: inout ChatEntry) in
                    x.imageStatus = .failed
                    x.imageNote = "Skipped: a newer picture replaced it."
                }
                JobBreadcrumb.finish(tag: tag)
            } else if generator.activeTag == tag {
                generator.dropIfNotStartedOnServer(tag: tag)
            }
        }
    }

    /// The <pic> line closed while the reply streams: the picture job starts right away (on
    /// the active picture server), with the same look (appearance + outfit + scene state).
    func startScenePicture(replyID: UUID, pic line: PicLine, reply: String = "") {
        guard let character = characterOwning(replyID), let conv = conversation(containing: replyID)?.id else { return }
        let said: String = userText(before: replyID)
        if character.age < ChatCharacter.minimumAge || ChatPrompts.mentionsMinor(line.text) || ChatPrompts.mentionsMinor(said)
            || ChatPrompts.mentionsMinor(reply) {
            characters.update(replyID) { (e: inout ChatEntry) in
                e.imageStatus = .refused
                e.imageNote = "No picture: images of anyone under 18 are never made."
            }
            return
        }
        let store = ChatPictureSettings.shared
        var state: SceneState = store.state(conv)
        // A hairstyle change only when the person asks for it; then it's remembered.
        if let h = CharacterLook.requestedHairstyle(said) { state.hairstyle = h }
        let engineChoice: ChatPictureEngine = store.engine(conv)
        let resolvedConfig: ResolvedPictureConfig = store.resolved(conv, character: character)
        let config: ChatPictureConfig = resolvedConfig.config
        // "Edit from": the previous picture, or the last one made with "new".
        let sourceID: String? = config.sdxl.editFrom == .lastNew ? (state.lastNewPictureID ?? state.lastPictureID) : state.lastPictureID
        let previous: URL? = sourceID.flatMap { (id: String) -> URL? in
            gallery?.items.first { $0.id == id }?.imageURL
        }
        // The picture matches the reply (place, clothes; no nudity the reply doesn't describe).
        let matched = ScenePic.reconcile(line, reply: reply, userText: said, state: state)
        // The app's own check: act or position / pose change / fully nude → new; undressing in
        // the same pose → remix; otherwise the model's choice.
        let decided = ScenePic.decide(matched.pic, userText: said, hasPrevious: previous != nil)
        var pic = matched.pic
        pic.mode = decided.mode
        // Never the character's name or nickname as a tag.
        pic = PicLine(mode: pic.mode, text: ScenePic.withoutName(pic.text, name: character.name))
        if decided.reason.contains("fully nude") && !pic.text.lowercased().contains("nude") {
            pic = PicLine(mode: pic.mode, text: pic.text + ", nude, completely nude")
        }
        let qwenReady: Bool = PCLink.shared.isActive && PCLink.shared.lists.qwenReady
        let explicit: Bool = ScenePic.isExplicit(pic.text) || ScenePic.isExplicit(said)
        // Explicit content never goes to Qwen.
        let useQwen: Bool = pic.mode == .edit && engineChoice == .sdxlQwen && previous != nil && qwenReady && !explicit
        let made = ScenePic.sceneTags(pic, state: state)
        state = made.state
        state.lastTags = made.scene
        store.setState(state, conv)
        var notes: [String] = [line.raw]
        notes.append(contentsOf: matched.notes)
        notes.append("Picture mode: \(pic.mode.rawValue) · chosen by: \(decided.reason)")
        if engineChoice == .sdxlQwen && pic.mode == .edit && !useQwen {
            notes.append(explicit ? "Qwen not used: explicit content never goes to Qwen" : "Qwen not used: not available on this server")
        }
        notes.append("Scene: " + state.summary)
        if let t = replyStartedAt[replyID] {
            notes.append(String(format: "Picture started %.1f s after the message", Date().timeIntervalSince(t)))
        }
        var extra = ChatPictureExtra()
        extra.isChat = true
        extra.picMode = pic.mode
        extra.modeReason = decided.reason
        extra.config = config
        extra.configSources = resolvedConfig.sources
        extra.serverModel = PCLink.shared.characterModel(character)
        extra.fast = false
        extra.outfitState = state.outfit
        extra.location = state.location
        extra.extraNegative = ScenePic.removedClothesNegative(state.outfit)
        extra.size = (config.sdxl.width, config.sdxl.height)
        if useQwen {
            extra.qwenInstruction = RulesStore.shared.text("chat.qwenEditTemplate")
                .replacingOccurrences(of: "{change}", with: ScenePic.naturalSentence(pic.text))
            extra.previousImage = previous
            extra.faceRef = character.avatarURL
        } else if pic.mode != .new, let prev = previous {
            // SDXL img2img from the full-quality previous picture (scaled to the base size).
            extra.sdxlSource = prev
            extra.denoise = pic.mode == .edit ? config.sdxl.editDenoise : config.sdxl.remixDenoise
            if let s = PCImages.pixelSize(prev) { extra.size = PCImages.nearestTableSize(width: s.0, height: s.1, sdxl: true) }
            notes.append(String(format: "Denoise: %.2f", extra.denoise ?? 0))
        }
        // Every SDXL chat picture: the avatar's face crop as the IP-Adapter face reference.
        if !useQwen, config.sdxl.faceRef, let avatar = character.avatarURL {
            extra.faceRef = avatar
        }
        dropOlderWaitingPictures(conversation: conv, newer: replyID)
        generator?.chatExtras[replyID.uuidString] = extra
        warnSamePCOnce()
        characters.update(replyID) { (e: inout ChatEntry) in
            e.imageStatus = .queued
            e.imageNote = "Taking picture…"
            e.wantsPicture = true
        }
        let notesText: String = notes.joined(separator: "\n")
        let scene: String = made.scene
        let leading: [String] = made.leading
        let go: () -> Void = { [weak self] in
            self?.requestPicture(replyID: replyID, character: character, scene: scene, userText: "", newSeed: false,
                                 extraNotes: notesText, pose: PosePrompt.apply(message: scene, to: PoseState()),
                                 leadingTags: leading)
        }
        // A server makes it at once; iPhone chat + iPhone pictures share the memory, so the
        // picture starts when the reply is done.
        if PCChat.shared.routing || PCLink.shared.isActive { go() } else { pendingPics[replyID] = go }
    }

    /// Chat and pictures both on the same 8 GB PC: a one-time note.
    fileprivate func warnSamePCOnce() {
        let key = "chatpic.samePCWarned"
        guard PCChat.shared.routing, PCChat.shared.activeCloudServer == nil, PCLink.shared.isActive, !PCLink.shared.isCloud,
              !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        PopupCenter.shared.notice("Chat and pictures on one PC",
                                  message: "Chat and pictures on the same 8 GB PC will be slow (models swap). Use Cloud GPU, or make pictures on iPhone.")
    }

    /// Character pictures: a DMD2 / Hyper speed LoRA with its recommended steps / CFG.
    static func applyFastPreset(settings: inout GenerationSettings, loras: inout [ImportedLoRA], models: ModelStore) {
        var speed: ImportedLoRA? = loras.first { $0.speed != nil }
        if speed == nil {
            let available: [ImportedLoRA] = models.availableSpeedLoRAs
            speed = available.first { $0.speed?.kind == .dmd2 } ?? available.first { $0.speed?.kind == .hyper }
            if var s = speed {
                s.enabled = true
                s.weight = s.speed?.weight ?? 1.0
                loras.append(s)
                speed = s
            }
        }
        guard let sp = speed?.speed else { return }
        settings.steps = sp.steps
        settings.cfgScale = sp.cfg
        settings.sampler = sp.sampler
    }
}

extension ChatController {
    /// The same seed for a character on every launch (from its id).
    static func stableSeed(_ id: UUID) -> Int {
        var h: UInt32 = 2166136261
        for b in id.uuidString.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Int(h % 2_000_000_000)
    }
}

extension ChatController {
    /// Warm up only the engines this chat's "Pictures in chat" setting uses.
    func warmUpPictures(soon: Bool = false) {
        guard PCLink.shared.isCloud else { return }
        let run: () -> Void = { [weak self] in
            guard let self = self, self.characters.currentCharacter?.isAssistantChat != true else { return }
            PCLink.shared.warmUpForChat(ChatPictureSettings.shared.engine(self.characters.currentConversationID))
        }
        // After a character switch the new chat is open a moment later.
        if soon { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: run) } else { run() }
    }
}

/// Chat pictures the person saved (Save → Photos): kept when their chat is deleted.
enum ChatPictureKeep {
    private static let key = "chatpic.kept"

    static func mark(_ fileName: String) {
        var list: [String] = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !list.contains(fileName) else { return }
        list.append(fileName)
        UserDefaults.standard.set(list, forKey: key)
    }

    static func isKept(_ fileName: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(fileName)
    }
}

extension ChatController {
    /// Deletes chats (one confirmation in the history drawer) and their chat pictures that
    /// weren't saved (Save → Photos); a picture another chat still shows stays.
    func deleteConversations(_ ids: [UUID]) {
        let gone: Set<UUID> = Set(ids)
        var files: Set<String> = []
        for id in ids {
            for e in characters.entries(conversation: id) {
                if let f = e.imageFile { files.insert(f) }
            }
        }
        for id in ids { deleteConversation(id) }
        var stillUsed: Set<String> = []
        for c in characters.conversations where !gone.contains(c.id) {
            for e in c.messages { if let f = e.imageFile { stillUsed.insert(f) } }
        }
        guard let gallery = gallery else { return }
        for f in files where !stillUsed.contains(f) && !ChatPictureKeep.isKept(f) {
            if let item = gallery.items.first(where: { $0.id == f }) {
                gallery.delete(item)
                PCFileCache.shared.files[f] = nil
            }
        }
    }
}

extension ChatController {
    /// app fix › Preview and Info › Edit & resend: the same stores real jobs use.
    var previewGenerator: GenerationController? { generator }
    var previewSettings: GenerationSettings? { settingsStore?.settings }
    var previewGallery: GalleryStore? { gallery }
}
