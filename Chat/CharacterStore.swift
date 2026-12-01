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
    var useFixedSeed: Bool
    var fixedSeed: Int
    /// Optional LoRA (from Models) and its trigger words.
    var loraID: UUID?
    var loraWeight: Double
    var triggerWords: String
    var createdAt: Date

    static let minimumAge: Int = 18

    var avatarURL: URL? {
        guard let f = avatarFile else { return nil }
        return CharacterStore.avatarsFolder.appendingPathComponent(f)
    }

    static func blank() -> ChatCharacter {
        ChatCharacter(id: UUID(), name: "", age: 25, avatarFile: nil, personality: "", appearance: "",
                      useFixedSeed: true, fixedSeed: Int(UInt32.random(in: 0...999_999)), loraID: nil,
                      loraWeight: 0.8, triggerWords: "", createdAt: Date())
    }

    /// The default example character.
    static func example() -> ChatCharacter {
        ChatCharacter(
            id: UUID(), name: "Mia", age: 25, avatarFile: nil,
            personality: "Warm, playful and curious travel photographer. Talks casually like a close friend, uses short messages, light humour and the odd emoji. Loves coffee, beaches and old film cameras. Asks questions back and remembers what you told her.",
            appearance: "25-year-old woman, shoulder-length wavy auburn hair, green eyes, light freckles, warm smile, slim athletic build",
            useFixedSeed: true, fixedSeed: 424242, loraID: nil, loraWeight: 0.8, triggerWords: "", createdAt: Date())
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

    var tag: String { id.uuidString }
}

/// Characters and one conversation per character, saved as small JSON files.
@MainActor
final class CharacterStore: ObservableObject {
    static let shared = CharacterStore()

    @Published private(set) var characters: [ChatCharacter] = []
    @Published var selectedID: UUID? {
        didSet { if oldValue != selectedID { saveCharacters() } }
    }
    @Published private(set) var conversations: [UUID: [ChatEntry]] = [:]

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
    }

    private init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: CharacterStore.charactersURL),
           let file = try? decoder.decode(CharactersFile.self, from: data) {
            characters = file.characters
            selectedID = file.selectedID
        }
        if characters.isEmpty {
            let mia = ChatCharacter.example()
            characters = [mia]
            selectedID = mia.id
            saveCharacters()
        }
        if selectedID == nil || !characters.contains(where: { $0.id == selectedID }) {
            selectedID = characters.first?.id
        }
        for c in characters {
            conversations[c.id] = CharacterStore.loadConversation(c.id)
        }
    }

    var selected: ChatCharacter? {
        guard let id = selectedID else { return characters.first }
        return characters.first { $0.id == id }
    }

    func entries(for id: UUID?) -> [ChatEntry] {
        guard let id = id else { return [] }
        return conversations[id] ?? []
    }

    // MARK: Characters

    func save(_ character: ChatCharacter) {
        var c = character
        c.age = max(ChatCharacter.minimumAge, c.age)
        if let i = characters.firstIndex(where: { $0.id == c.id }) {
            characters[i] = c
        } else {
            characters.append(c)
            conversations[c.id] = []
        }
        saveCharacters()
    }

    func delete(_ character: ChatCharacter) {
        characters.removeAll { $0.id == character.id }
        conversations[character.id] = nil
        try? FileManager.default.removeItem(at: CharacterStore.conversationURL(character.id))
        if let url = character.avatarURL { try? FileManager.default.removeItem(at: url) }
        if characters.isEmpty {
            let mia = ChatCharacter.example()
            characters = [mia]
        }
        if selectedID == character.id { selectedID = characters.first?.id }
        saveCharacters()
    }

    /// Copies a picture in as the character's avatar (square, 512 px).
    func setAvatar(_ image: UIImage, for id: UUID) {
        guard let i = characters.firstIndex(where: { $0.id == id }) else { return }
        let file = "\(id.uuidString)-\(Int(Date().timeIntervalSince1970)).png"
        guard let data = CharacterStore.squareThumbnail(image, side: 512)?.pngData() else { return }
        try? data.write(to: CharacterStore.avatarsFolder.appendingPathComponent(file), options: .atomic)
        if let old = characters[i].avatarURL { try? FileManager.default.removeItem(at: old) }
        characters[i].avatarFile = file
        saveCharacters()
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

    private func saveCharacters() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(CharactersFile(characters: characters, selectedID: selectedID)) {
            try? data.write(to: CharacterStore.charactersURL, options: .atomic)
        }
    }

    // MARK: Conversations

    func append(_ entry: ChatEntry, to id: UUID) {
        var list = conversations[id] ?? []
        list.append(entry)
        conversations[id] = list
        saveConversation(id)
    }

    /// Changes one message (found in any conversation). `persist` = also write to disk.
    func update(_ entryID: UUID, persist: Bool = true, _ change: (inout ChatEntry) -> Void) {
        for (cid, list) in conversations {
            guard let i = list.firstIndex(where: { $0.id == entryID }) else { continue }
            var copy = list
            change(&copy[i])
            conversations[cid] = copy
            if persist { saveConversation(cid) }
            return
        }
    }

    /// Finds a message by its picture tag.
    func entry(tag: String) -> (characterID: UUID, entry: ChatEntry)? {
        for (cid, list) in conversations {
            if let e = list.first(where: { $0.tag == tag }) { return (cid, e) }
        }
        return nil
    }

    /// Removes one message.
    func deleteEntry(_ entryID: UUID) {
        for (cid, list) in conversations where list.contains(where: { $0.id == entryID }) {
            conversations[cid] = list.filter { $0.id != entryID }
            saveConversation(cid)
            return
        }
    }

    /// Removes this message and everything after it (used by Edit).
    func truncate(from entryID: UUID) {
        for (cid, list) in conversations {
            guard let i = list.firstIndex(where: { $0.id == entryID }) else { continue }
            conversations[cid] = Array(list[..<i])
            saveConversation(cid)
            return
        }
    }

    func newChat(for id: UUID) {
        for e in conversations[id] ?? [] {
            if let f = e.photoFile {
                try? FileManager.default.removeItem(at: CharacterStore.attachmentsFolder.appendingPathComponent(f))
            }
        }
        conversations[id] = []
        saveConversation(id)
    }

    nonisolated private static func conversationURL(_ id: UUID) -> URL {
        conversationsFolder.appendingPathComponent(id.uuidString + ".json")
    }

    nonisolated private static func loadConversation(_ id: UUID) -> [ChatEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: conversationURL(id)),
              let list = try? decoder.decode([ChatEntry].self, from: data) else { return [] }
        // A picture that was waiting when the app closed won't arrive any more.
        return list.map { (e: ChatEntry) -> ChatEntry in
            var copy = e
            if copy.imageStatus == .queued {
                copy.imageStatus = .failed
                copy.imageNote = "The app was closed before the picture was made."
            }
            return copy
        }
    }

    func saveConversation(_ id: UUID) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(conversations[id] ?? []) {
            try? data.write(to: CharacterStore.conversationURL(id), options: .atomic)
        }
    }
}
