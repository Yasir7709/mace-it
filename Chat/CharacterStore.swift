import Foundation
import UIKit

/// A chat character (always an adult).
struct ChatCharacter: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    /// 18 or older (default 25).
    var age: Int
    /// PNG inside Chat/avatars.
    var avatarFile: String?
    /// Personality and how they talk (goes into the system prompt).
    var personality: String
    /// Fixed look used in every picture (hair, eyes, face, body type…).
    var appearance: String
    /// The default outfit (clothes and shoes); nil = an old character not split yet.
    var outfit: String? = nil
    var useFixedSeed: Bool
    var fixedSeed: Int
    /// Optional LoRA (from Models) and its trigger words.
    var loraID: UUID?
    var loraWeight: Double
    var triggerWords: String
    var createdAt: Date
    /// First message sent automatically when a new chat starts.
    var greeting: String? = nil
    /// Character positive prompt ("realistic iPhone photo, natural skin texture…"); used
    /// instead of the global positive prompt for this character's pictures.
    var photoStyle: String? = nil
    /// Size of this character's pictures: a SizeTable id ("2:3 Fast" by default, "9:16"…).
    var aspectRatio: String? = nil
    /// Image model for this character's pictures (nil = the one selected in Imagine).
    var preferredModelID: UUID? = nil
    /// Built-in Mia: every new chat is a different random girl (see ChatPersona).
    var isRandomPersona: Bool? = nil
    /// The built-in Assistant (a normal AI assistant: no roleplay, no look).
    var isAssistant: Bool? = nil
    /// "female" (default) or "male".
    var gender: String? = nil
    /// Chat pictures: SDXL img2img strength for "edit" (0.3–0.6) and "remix" (0.4–0.8).
    var editDenoise: Double? = nil
    var remixDenoise: Double? = nil
    /// "Chat picture settings" (nil = the defaults).
    var pictureConfig: ChatPictureConfig? = nil
    /// Video settings (nil = the global default in Settings › Video).
    var videoSettings: VideoSettings? = nil
    /// "realistic" (default) or "anime"; age "number" / "auto" / "off"; the server picture model
    /// picked by hand (nil = the style's model); details from the character writer.
    var styleRaw: String? = nil
    var ageModeRaw: String? = nil
    var serverModel: String? = nil
    var ethnicity: String? = nil
    var favoritePlaces: String? = nil
    var job: String? = nil
    var webIdeasUsed: Bool? = nil

    var chatEditDenoise: Double { min(0.6, max(0.3, editDenoise ?? 0.45)) }
    var chatRemixDenoise: Double { min(0.8, max(0.4, remixDenoise ?? 0.6)) }

    var makesRandomPersonas: Bool { isRandomPersona == true }
    var isAssistantChat: Bool { isAssistant == true }
    var isMale: Bool { gender == "male" }

    static let assistantID: UUID = UUID(uuidString: "00000000-0000-0000-0000-0000000A5515")!

    /// The built-in Assistant (first in the character list, default for new installs).
    static func assistant() -> ChatCharacter {
        ChatCharacter(id: assistantID, name: "Assistant", age: 30, avatarFile: nil, personality: "", appearance: "",
                      useFixedSeed: false, fixedSeed: 0, loraID: nil, loraWeight: 0.8, triggerWords: "",
                      createdAt: Date(timeIntervalSince1970: 0), isAssistant: true)
    }

    /// The saved size id (SizeTable), "2:3 Fast" when none was chosen.
    var sizeID: String { aspectRatio ?? SizeTable.defaultID }

    var aspect: AspectRatio { SizeTable.choice(id: sizeID, sdxl: true).ratio }

    static let minimumAge: Int = 18

    var avatarURL: URL? {
        guard let f = avatarFile else { return nil }
        return CharacterStore.avatarsFolder.appendingPathComponent(f)
    }

    static func blank() -> ChatCharacter {
        ChatCharacter(id: UUID(), name: "", age: 19, avatarFile: nil, personality: "", appearance: "",
                      useFixedSeed: true, fixedSeed: Int(UInt32.random(in: 0...999_999)), loraID: nil,
                      loraWeight: 0.8, triggerWords: "", createdAt: Date(), aspectRatio: SizeTable.defaultID)
    }

    /// The default example character.
    static func example() -> ChatCharacter {
        ChatCharacter(
            id: UUID(), name: "Mia", age: 25, avatarFile: nil,
            personality: "Warm, playful and curious travel photographer. Talks casually like a close friend, uses short messages, light humour and the odd emoji. Loves coffee, beaches and old film cameras. Asks questions back and remembers what you told her.",
            appearance: "25-year-old woman, shoulder-length wavy auburn hair, green eyes, light freckles, warm smile, slim athletic build",
            useFixedSeed: true, fixedSeed: 424242, loraID: nil, loraWeight: 0.8, triggerWords: "", createdAt: Date(),
            greeting: "hey you 😊 just got back from the beach, my hair is still full of sand. what are you up to?",
            photoStyle: "realistic iPhone photo, natural skin texture, soft natural light, slight film grain",
            aspectRatio: SizeTable.defaultID, preferredModelID: nil, isRandomPersona: true)
    }
}

enum ChatRole: String, Codable {
    case user, assistant
}

/// State of a picture attached to a reply.
enum ChatImageStatus: String, Codable {
    case queued, done, failed, refused
}

/// One message in a conversation.
struct ChatEntry: Codable, Identifiable, Hashable {
    var id: UUID
    var role: ChatRole
    var text: String
    var createdAt: Date
    /// Photo the user attached (file inside Chat/attachments).
    var photoFile: String? = nil
    /// The full prompt used for the picture.
    var imagePrompt: String? = nil
    /// The scene part the model wrote (kept for Retry).
    var scenePrompt: String? = nil
    /// The saved Gallery PNG (file name inside Documents/Generated).
    var imageFile: String? = nil
    var imageStatus: ChatImageStatus? = nil
    var imageNote: String? = nil
    /// Small grey note under a message (e.g. "This chat model can't see images yet.").
    var note: String? = nil
    /// How long the reply took to write (seconds).
    var replySeconds: Double? = nil
    /// The app decided this reply comes with a picture.
    var wantsPicture: Bool? = nil
    /// Assistant Think mode: what it thought (shown collapsed) and for how long.
    var thinking: String? = nil
    var thinkSeconds: Double? = nil
    /// Assistant: two short follow-up questions shown as chips.
    var suggestions: [String]? = nil
    /// Reply … › Info (e.g. "Image sent to model: yes · 448×336 · 192 image tokens").
    var replyInfo: String? = nil
    /// Photo → prompt answers: the prompt, negative and size id ("Use in Imagine").
    var helperPositive: String? = nil
    var helperNegative: String? = nil
    var helperSize: String? = nil
    /// A video made for this message (VideoStore id) and its state ("queued", "failed", note).
    var videoID: String? = nil
    var videoPending: Bool? = nil
    var videoNote: String? = nil

    var tag: String { id.uuidString }
}

/// One saved chat. Kept on the device until the person deletes it; deleting a chat
/// never deletes its pictures from the Gallery.
struct ChatConversation: Codable, Identifiable, Hashable {
    var id: UUID
    var characterID: UUID
    var title: String
    /// The person renamed it (the automatic title no longer changes).
    var customTitle: Bool
    var createdAt: Date
    var updatedAt: Date
    var pinned: Bool
    var messages: [ChatEntry]
    /// Short hidden notes of important things the user said (name, plans, likes).
    var memory: String? = nil
    /// Number of user messages when the memory was last updated.
    var memoryAt: Int? = nil
    /// Mia chats: the random girl of this chat (same look, seed and personality all chat).
    var persona: ChatPersona? = nil

    static let untitled = "New chat"

    static func empty(for characterID: UUID) -> ChatConversation {
        ChatConversation(id: UUID(), characterID: characterID, title: untitled, customTitle: false,
                         createdAt: Date(), updatedAt: Date(), pinned: false, messages: [])
    }

    /// Last message text for the history list.
    var preview: String {
        guard let last = messages.last else { return "" }
        if !last.text.isEmpty { return last.text }
        if last.imageStatus == .done { return "📷 Picture" }
        if last.photoFile != nil { return "📎 Photo" }
        return ""
    }

    /// "Beach selfie at sunset please" from the first user message (max ~5 words).
    static func autoTitle(from text: String, hasPhoto: Bool) -> String {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).prefix(5).map(String.init)
        if words.isEmpty { return hasPhoto ? "Photo" : untitled }
        var title = words.joined(separator: " ")
        if title.count > 40 { title = String(title.prefix(39)) + "…" }
        return title.prefix(1).uppercased() + title.dropFirst()
    }
}

/// Characters and their saved chats (Application Support/Chat), as small JSON files.
@MainActor
final class CharacterStore: ObservableObject {
    static let shared = CharacterStore()

    @Published private(set) var characters: [ChatCharacter] = []
    /// Goes up whenever an avatar changes (list, chat header and editor refresh).
    @Published private(set) var avatarVersion: Int = 0
    @Published var selectedID: UUID? {
        didSet { if oldValue != selectedID { saveCharacters() } }
    }
    /// Every chat (newest activity first is computed by `sortedConversations`).
    @Published private(set) var conversations: [ChatConversation] = []
    @Published var currentConversationID: UUID? {
        didSet { if oldValue != currentConversationID { saveCharacters() } }
    }

    nonisolated static var avatarsFolder: URL {
        let url = AppPaths.chatFolder.appendingPathComponent("avatars", isDirectory: true)
        AppPaths.ensureDirectory(url)
        return url
    }

    nonisolated static var attachmentsFolder: URL {
        let url = AppPaths.chatFolder.appendingPathComponent("attachments", isDirectory: true)
        AppPaths.ensureDirectory(url)
        return url
    }

    nonisolated private static var conversationsFolder: URL {
        let url = AppPaths.chatFolder.appendingPathComponent("conversations", isDirectory: true)
        AppPaths.ensureDirectory(url)
        return url
    }

    nonisolated private static var charactersURL: URL { AppPaths.chatFolder.appendingPathComponent("characters.json") }

    private struct CharactersFile: Codable {
        var characters: [ChatCharacter]
        var selectedID: UUID?
        var currentConversationID: UUID? = nil
    }

    private init() {
        let decoder = CharacterStore.makeDecoder()
        var savedCurrent: UUID? = nil
        if let data = try? Data(contentsOf: CharacterStore.charactersURL),
           let file = try? decoder.decode(CharactersFile.self, from: data) {
            characters = file.characters
            selectedID = file.selectedID
            savedCurrent = file.currentConversationID
        }
        if characters.isEmpty {
            let mia = ChatCharacter.example()
            characters = [mia]
            selectedID = mia.id
        }
        if selectedID == nil || !characters.contains(where: { $0.id == selectedID }) {
            selectedID = characters.first?.id
        }
        // The built-in Assistant is always first; the first time, it becomes the default chat.
        if !characters.contains(where: { $0.id == ChatCharacter.assistantID }) {
            characters.insert(ChatCharacter.assistant(), at: 0)
        }
        if !UserDefaults.standard.bool(forKey: "chat.assistantDefaultSet") {
            UserDefaults.standard.set(true, forKey: "chat.assistantDefaultSet")
            selectedID = ChatCharacter.assistantID
            savedCurrent = nil
        }
        // Older installs: the built-in Mia becomes the random-girl character.
        for i in characters.indices where characters[i].name == "Mia" && characters[i].isRandomPersona == nil
            && characters[i].appearance.contains("wavy auburn hair") {
            characters[i].isRandomPersona = true
        }
        // Look / Default outfit split (once): clothes and shoes leave the look; one hairstyle.
        for i in characters.indices where characters[i].outfit == nil && !characters[i].isAssistantChat {
            characters[i].splitLookAndOutfit()
        }
        conversations = CharacterStore.loadAll(characterIDs: Set(characters.map { $0.id }))
        if let c = savedCurrent, conversations.contains(where: { $0.id == c }) {
            currentConversationID = c
        } else if let sel = selectedID {
            currentConversationID = latestConversation(for: sel)?.id
        }
        saveCharacters()
    }

    var selected: ChatCharacter? {
        guard let id = selectedID else { return characters.first }
        return characters.first { $0.id == id }
    }

    // MARK: Conversations (reading)

    var currentConversation: ChatConversation? {
        guard let id = currentConversationID else { return nil }
        return conversations.first { $0.id == id }
    }

    /// Messages of the open chat, always in the order they were written.
    var currentEntries: [ChatEntry] { currentConversation?.messages ?? [] }

    func entries(conversation id: UUID) -> [ChatEntry] {
        conversations.first { $0.id == id }?.messages ?? []
    }

    /// Saved chats with messages, newest activity first.
    var sortedConversations: [ChatConversation] {
        conversations.filter { !$0.messages.isEmpty }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func latestConversation(for characterID: UUID) -> ChatConversation? {
        conversations.filter { $0.characterID == characterID && !$0.messages.isEmpty }
            .max { $0.updatedAt < $1.updatedAt }
    }

    func character(_ id: UUID) -> ChatCharacter? {
        characters.first { $0.id == id }
    }

    // MARK: Personas (Mia)

    /// A new empty chat; Mia chats get a fresh random girl.
    func newConversation(for characterID: UUID) -> ChatConversation {
        var c = ChatConversation.empty(for: characterID)
        if character(characterID)?.makesRandomPersonas == true { c.persona = PersonaGenerator.random() }
        return c
    }

    /// The character as used in a chat: Mia + this chat's random girl, or the character itself.
    func effectiveCharacter(conversation id: UUID) -> ChatCharacter? {
        guard let conv = conversations.first(where: { $0.id == id }), let base = character(conv.characterID) else { return nil }
        return CharacterStore.merge(base, conv.persona)
    }

    /// The character of the open chat (with its persona).
    var currentCharacter: ChatCharacter? {
        if let id = currentConversationID, let c = effectiveCharacter(conversation: id) { return c }
        return selected
    }

    var currentPersona: ChatPersona? { currentConversation?.persona }

    static func merge(_ base: ChatCharacter, _ persona: ChatPersona?) -> ChatCharacter {
        guard let p = persona else { return base }
        var c = base
        c.age = max(ChatCharacter.minimumAge, p.age)
        c.appearance = p.appearance
        c.personality = p.personality
        c.greeting = p.greeting
        c.photoStyle = p.photoStyle
        c.useFixedSeed = true
        c.fixedSeed = p.seed
        // Random Mia girls use 2:3 Fast unless another size was picked for Mia
        // ("9:16" was the old built-in default).
        if c.aspectRatio == nil || c.aspectRatio == "9:16" { c.aspectRatio = SizeTable.defaultID }
        c.avatarFile = p.avatarFile
        if let g = p.gender { c.gender = g }
        return c
    }

    /// The first picture of a Mia chat becomes her avatar in that chat.
    func setPersonaAvatarIfNeeded(conversationID: UUID, image: UIImage) {
        guard let i = conversations.firstIndex(where: { $0.id == conversationID }),
              var p = conversations[i].persona, p.avatarFile == nil else { return }
        let file = "persona-\(conversationID.uuidString).png"
        guard let data = CharacterStore.squareThumbnail(image, side: 512)?.pngData() else { return }
        try? data.write(to: CharacterStore.avatarsFolder.appendingPathComponent(file), options: .atomic)
        p.avatarFile = file
        conversations[i].persona = p
        saveConversation(conversations[i])
    }

    /// "Save as character": this chat's random girl becomes a normal character.
    @discardableResult
    func saveAsCharacter(conversationID: UUID, name: String) -> ChatCharacter? {
        guard let conv = conversations.first(where: { $0.id == conversationID }), let p = conv.persona,
              let base = character(conv.characterID) else { return nil }
        var c = CharacterStore.merge(base, p)
        c.id = UUID()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.name = trimmed.isEmpty ? p.suggestedName : String(trimmed.prefix(40))
        c.personality = p.personality.replacingOccurrences(of: "You are \(p.suggestedName),", with: "You are \(c.name),")
        c.isRandomPersona = nil
        c.createdAt = Date()
        c.avatarFile = nil
        characters.append(c)
        if let file = p.avatarFile, let image = UIImage(contentsOfFile: CharacterStore.avatarsFolder.appendingPathComponent(file).path) {
            setAvatar(image, for: c.id)
        }
        saveCharacters()
        return c
    }

    // MARK: Conversations (changing)

    /// The open chat for the selected character (a new one when there is none).
    func ensureCurrentConversation() -> UUID {
        guard let sel = selectedID ?? characters.first?.id else { return UUID() }
        if let cur = currentConversation, cur.characterID == sel { return cur.id }
        let fresh = newConversation(for: sel)
        conversations.append(fresh)
        currentConversationID = fresh.id
        return fresh.id
    }

    /// "New chat": keeps the old one, opens an empty one (reuses an empty open chat).
    func startNewChat() {
        guard let sel = selectedID ?? characters.first?.id else { return }
        if let cur = currentConversation, cur.characterID == sel, cur.messages.isEmpty { return }
        dropEmptyConversations()
        let fresh = newConversation(for: sel)
        conversations.append(fresh)
        currentConversationID = fresh.id
    }

    /// Opens a saved chat and selects its character.
    func open(_ id: UUID) {
        guard let conv = conversations.first(where: { $0.id == id }) else { return }
        dropEmptyConversations(except: id)
        if selectedID != conv.characterID { selectedID = conv.characterID }
        currentConversationID = id
    }

    /// Switching characters opens that character's most recent chat (or a new one).
    func selectCharacter(_ id: UUID) {
        selectedID = id
        dropEmptyConversations()
        if let latest = latestConversation(for: id) {
            currentConversationID = latest.id
        } else {
            let fresh = newConversation(for: id)
            conversations.append(fresh)
            currentConversationID = fresh.id
        }
    }

    func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        modify(id) { (c: inout ChatConversation) in
            c.title = trimmed.isEmpty ? ChatConversation.untitled : String(trimmed.prefix(60))
            c.customTitle = !trimmed.isEmpty
        }
    }

    /// Saves the hidden memory notes of a chat.
    func setMemory(_ id: UUID, _ memory: String, at count: Int) {
        modify(id) { (c: inout ChatConversation) in
            c.memory = memory
            c.memoryAt = count
        }
    }

    func togglePin(_ id: UUID) {
        modify(id) { (c: inout ChatConversation) in c.pinned.toggle() }
    }

    /// Deletes the chat and its attached photos; pictures stay in the Gallery.
    func deleteConversation(_ id: UUID) {
        guard let conv = conversations.first(where: { $0.id == id }) else { return }
        for e in conv.messages {
            if let f = e.photoFile {
                try? FileManager.default.removeItem(at: CharacterStore.attachmentsFolder.appendingPathComponent(f))
            }
        }
        conversations.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: CharacterStore.conversationURL(id))
        if currentConversationID == id {
            // Open the character's next most recent chat, or a new empty one.
            if let next = latestConversation(for: conv.characterID) {
                currentConversationID = next.id
            } else {
                let fresh = newConversation(for: conv.characterID)
                conversations.append(fresh)
                currentConversationID = fresh.id
            }
        }
        saveCharacters()
    }

    private func dropEmptyConversations(except keep: UUID? = nil) {
        conversations.removeAll { $0.messages.isEmpty && $0.id != keep }
    }

    private func modify(_ id: UUID, persist: Bool = true, _ change: (inout ChatConversation) -> Void) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        change(&conversations[i])
        if persist { saveConversation(conversations[i]) }
    }

    // MARK: Messages

    func append(_ entry: ChatEntry, to conversationID: UUID) {
        modify(conversationID) { (c: inout ChatConversation) in
            c.messages.append(entry)
            c.updatedAt = Date()
            if !c.customTitle && c.title == ChatConversation.untitled && entry.role == .user {
                c.title = ChatConversation.autoTitle(from: entry.text, hasPhoto: entry.photoFile != nil)
            }
        }
    }

    /// Changes one message (found in any chat). `persist` = also write to disk.
    func update(_ entryID: UUID, persist: Bool = true, _ change: (inout ChatEntry) -> Void) {
        for i in conversations.indices {
            guard let j = conversations[i].messages.firstIndex(where: { $0.id == entryID }) else { continue }
            change(&conversations[i].messages[j])
            if persist { saveConversation(conversations[i]) }
            return
        }
    }

    /// Finds a message by its picture tag.
    func entry(tag: String) -> (conversationID: UUID, characterID: UUID, entry: ChatEntry)? {
        for c in conversations {
            if let e = c.messages.first(where: { $0.tag == tag }) { return (c.id, c.characterID, e) }
        }
        return nil
    }

    /// Removes one message.
    func deleteEntry(_ entryID: UUID) {
        for i in conversations.indices where conversations[i].messages.contains(where: { $0.id == entryID }) {
            conversations[i].messages.removeAll { $0.id == entryID }
            saveConversation(conversations[i])
            return
        }
    }

    /// Removes this message and everything after it (used by Edit).
    func truncate(from entryID: UUID) {
        for i in conversations.indices {
            guard let j = conversations[i].messages.firstIndex(where: { $0.id == entryID }) else { continue }
            conversations[i].messages = Array(conversations[i].messages[..<j])
            saveConversation(conversations[i])
            return
        }
    }

    // MARK: Characters

    func save(_ character: ChatCharacter) {
        var c = character
        c.age = max(ChatCharacter.minimumAge, c.age)
        if let i = characters.firstIndex(where: { $0.id == c.id }) {
            // The avatar is only changed by setAvatar: an older copy (an editor draft, a
            // background save) never puts the old avatar back.
            c.avatarFile = characters[i].avatarFile
            characters[i] = c
        } else {
            characters.append(c)
        }
        saveCharacters()
    }

    func delete(_ character: ChatCharacter) {
        guard !character.isAssistantChat else { return }
        for conv in conversations where conv.characterID == character.id {
            deleteConversation(conv.id)
        }
        characters.removeAll { $0.id == character.id }
        if let url = character.avatarURL { try? FileManager.default.removeItem(at: url) }
        if characters.isEmpty {
            characters = [ChatCharacter.example()]
        }
        if selectedID == character.id || selectedID == nil {
            if let first = characters.first { selectCharacter(first.id) }
        }
        saveCharacters()
    }

    /// Copies a picture in as the character's avatar (square, 512 px).
    func setAvatar(_ image: UIImage, for id: UUID) {
        guard let i = characters.firstIndex(where: { $0.id == id }) else { return }
        let file = "\(id.uuidString)-\(Int(Date().timeIntervalSince1970 * 1000)).png"
        guard let data = CharacterStore.squareThumbnail(image, side: 512)?.pngData() else { return }
        guard (try? data.write(to: CharacterStore.avatarsFolder.appendingPathComponent(file), options: .atomic)) != nil else { return }
        // The file is written first, then the character points at it, then it's saved.
        let old: URL? = characters[i].avatarURL
        characters[i].avatarFile = file
        saveCharacters()
        if let o = old, o.lastPathComponent != file {
            try? FileManager.default.removeItem(at: o)
            // The face crop of the old avatar (face reference) is made again from the new one.
            PCFileCache.shared.crops = PCFileCache.shared.crops.filter { (k: (key: String, value: Data)) -> Bool in !k.key.hasPrefix(o.path) }
        }
        avatarVersion += 1
    }

    nonisolated static func squareThumbnail(_ image: UIImage, side: CGFloat) -> UIImage? {
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return nil }
        let crop = min(w, h)
        // Keep the top part for portraits (faces are usually in the upper half).
        let origin = CGPoint(x: (w - crop) / 2, y: h > w ? (h - crop) * 0.2 : 0)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        return renderer.image { (_: UIGraphicsImageRendererContext) in
            let scale = side / crop
            image.draw(in: CGRect(x: -origin.x * scale, y: -origin.y * scale, width: w * scale, height: h * scale))
        }
    }

    // MARK: Files

    private func saveCharacters() {
        let encoder = CharacterStore.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = CharactersFile(characters: characters, selectedID: selectedID, currentConversationID: currentConversationID)
        if let data = try? encoder.encode(file) {
            try? data.write(to: CharacterStore.charactersURL, options: .atomic)
        }
    }

    private func saveConversation(_ conv: ChatConversation) {
        guard !conv.messages.isEmpty else { return }
        if let data = try? CharacterStore.makeEncoder().encode(conv) {
            try? data.write(to: CharacterStore.conversationURL(conv.id), options: .atomic)
        }
    }

    nonisolated private static func conversationURL(_ id: UUID) -> URL {
        conversationsFolder.appendingPathComponent(id.uuidString + ".json")
    }

    /// Dates are saved with fractional seconds (so messages keep their exact order);
    /// older files without fractions still load.
    nonisolated static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { (date: Date, enc: Encoder) in
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var c = enc.singleValueContainer()
            try c.encode(f.string(from: date))
        }
        return encoder
    }

    nonisolated static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { (dec: Decoder) -> Date in
            let c = try dec.singleValueContainer()
            if let n = try? c.decode(Double.self) { return Date(timeIntervalSinceReferenceDate: n) }
            let s = try c.decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            if let d = f.date(from: s) { return d }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date \(s)")
        }
        return decoder
    }

    /// Loads every chat; converts old one-file-per-character conversations.
    nonisolated private static func loadAll(characterIDs: Set<UUID>) -> [ChatConversation] {
        let fm = FileManager.default
        let decoder = makeDecoder()
        let files = (try? fm.contentsOfDirectory(at: conversationsFolder, includingPropertiesForKeys: nil)) ?? []
        var result: [ChatConversation] = []
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url) else { continue }
            if let conv = try? decoder.decode(ChatConversation.self, from: data) {
                result.append(normalized(conv))
                continue
            }
            // Old format: [ChatEntry] in "<characterID>.json".
            let base = url.deletingPathExtension().lastPathComponent
            guard let list = try? decoder.decode([ChatEntry].self, from: data),
                  let cid = UUID(uuidString: base), characterIDs.contains(cid), !list.isEmpty else { continue }
            let firstUser = list.first { $0.role == .user }
            var conv = ChatConversation.empty(for: cid)
            conv.messages = list
            conv.createdAt = list.first?.createdAt ?? Date()
            conv.updatedAt = list.last?.createdAt ?? Date()
            conv.title = ChatConversation.autoTitle(from: firstUser?.text ?? "", hasPhoto: firstUser?.photoFile != nil)
            let fixed = normalized(conv)
            if let out = try? makeEncoder().encode(fixed) {
                try? out.write(to: conversationURL(fixed.id), options: .atomic)
                try? fm.removeItem(at: url)
            }
            result.append(fixed)
        }
        return result
    }

    /// Messages in the order they were written (stable for equal times), and pictures that
    /// were waiting when the app closed marked as failed.
    nonisolated private static func normalized(_ conv: ChatConversation) -> ChatConversation {
        var c = conv
        let ordered = c.messages.enumerated().sorted { (a: (offset: Int, element: ChatEntry), b: (offset: Int, element: ChatEntry)) -> Bool in
            if a.element.createdAt != b.element.createdAt { return a.element.createdAt < b.element.createdAt }
            return a.offset < b.offset
        }.map { $0.element }
        c.messages = ordered.map { (e: ChatEntry) -> ChatEntry in
            var copy = e
            if copy.imageStatus == .queued {
                copy.imageStatus = .failed
                copy.imageNote = "The picture was stopped."
            }
            return copy
        }
        return c
    }
}
