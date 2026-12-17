import Foundation

/// One editable built-in rule (prompt text, word list or value).
struct RuleItem: Identifiable, Hashable {
    enum Section: String, CaseIterable {
        case chat = "Chat & chat pictures"
        case imagine = "Imagine"
    }
    let id: String
    let section: Section
    let title: String
    let explanation: String
    let defaultText: String
}

/// Every built-in rule the app reads, with its default; edits are saved on the phone
/// (Application Support/rules.json) and apply at once. Empty or broken values fall back to
/// the default. Thread-safe (read from prompt builders anywhere).
final class RulesStore: @unchecked Sendable {
    static let shared = RulesStore()

    private let lock = NSLock()
    private var edits: [String: String] = [:]
    private var tracking: Set<String> = []
    private var trackingOn = false
    private let byID: [String: RuleItem]

    private init() {
        var map: [String: RuleItem] = [:]
        for r in RuleDefaults.all { map[r.id] = r }
        byID = map
        if let data = try? Data(contentsOf: RulesStore.fileURL),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            edits = saved.filter { map[$0.key] != nil }
        }
    }

    static var fileURL: URL {
        AppPaths.applicationSupport.appendingPathComponent("rules.json")
    }

    var items: [RuleItem] { RuleDefaults.all }

    // MARK: Reading

    /// The rule's text: the edit when there is a usable one, else the default.
    func text(_ id: String) -> String {
        lock.lock(); defer { lock.unlock() }
        let fallback: String = byID[id]?.defaultText ?? ""
        guard let e = edits[id], !e.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fallback }
        if trackingOn { tracking.insert(id) }
        return e
    }

    /// A comma-separated word list.
    func list(_ id: String) -> [String] {
        let words: [String] = text(id).components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        if words.isEmpty, let d = byID[id]?.defaultText {
            return d.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        }
        return words
    }

    /// A number (a broken value falls back to the default).
    func double(_ id: String) -> Double {
        let t = text(id).trimmingCharacters(in: .whitespacesAndNewlines)
        if let v = Double(t) { return v }
        return Double(byID[id]?.defaultText ?? "") ?? 0
    }

    /// The built-in text.
    func defaultText(_ id: String) -> String { byID[id]?.defaultText ?? "" }

    // MARK: Editing

    func isEdited(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return edits[id] != nil
    }

    func editedText(_ id: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return edits[id] ?? byID[id]?.defaultText ?? ""
    }

    func set(_ id: String, _ value: String?) {
        lock.lock()
        if let v = value, v != byID[id]?.defaultText, byID[id] != nil { edits[id] = v } else { edits[id] = nil }
        let snapshot = edits
        lock.unlock()
        save(snapshot)
    }

    func resetAll() {
        lock.lock(); edits = [:]; lock.unlock()
        save([:])
    }

    /// Export: every edited rule as JSON (id → text).
    func exportJSON() -> Data {
        lock.lock(); let snapshot = edits; lock.unlock()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
    }

    /// Import preview: the known rules in the file that differ from what's used now.
    func importPreview(_ data: Data) -> [(id: String, title: String, value: String)]? {
        guard let map = try? JSONDecoder().decode([String: String].self, from: data) else { return nil }
        return map.keys.sorted().compactMap { (k: String) -> (id: String, title: String, value: String)? in
            guard let item = byID[k], let v = map[k], v != editedText(k) else { return nil }
            return (k, item.title, v)
        }
    }

    func applyImport(_ data: Data) {
        guard let map = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        for (k, v) in map where byID[k] != nil { set(k, v) }
    }

    private func save(_ snapshot: [String: String]) {
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: RulesStore.fileURL, options: .atomic)
        }
    }

    // MARK: Info: "Custom rules used"

    func beginTracking() {
        lock.lock(); tracking = []; trackingOn = true; lock.unlock()
    }

    /// Titles of edited rules read since beginTracking().
    func endTracking() -> [String] {
        lock.lock(); defer { lock.unlock() }
        trackingOn = false
        let ids = tracking
        tracking = []
        return ids.sorted().compactMap { byID[$0]?.title }
    }
}
