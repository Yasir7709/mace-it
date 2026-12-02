import Foundation

/// Spots unreadable output (wrong architecture, broken weights): many "�", random script
/// switching (Chinese / Cyrillic / Latin mixed), or mostly code symbols.
enum GarbageDetector {
    enum Script: Hashable { case latin, cyrillic, greek, arabic, hebrew, cjk, hangul, devanagari, thai }

    static func script(of scalar: Unicode.Scalar) -> Script? {
        let v = scalar.value
        switch v {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: return .latin
        case 0x400...0x4FF: return .cyrillic
        case 0x370...0x3FF: return .greek
        case 0x600...0x6FF, 0x750...0x77F, 0xFB50...0xFDFF, 0xFE70...0xFEFF: return .arabic
        case 0x590...0x5FF: return .hebrew
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF: return .cjk
        case 0xAC00...0xD7AF: return .hangul
        case 0x900...0x97F: return .devanagari
        case 0xE00...0xE7F: return .thai
        default: return nil
        }
    }

    /// True when the text looks like garbage rather than a message.
    static func isGarbage(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        let replacement = scalars.filter { $0.value == 0xFFFD }.count
        if replacement >= 2 { return true }
        var counts: [Script: Int] = [:]
        var transitions = 0
        var last: Script? = nil
        var letters = 0
        for s in scalars {
            guard let sc = script(of: s) else { continue }
            letters += 1
            counts[sc, default: 0] += 1
            if let l = last, l != sc { transitions += 1 }
            last = sc
        }
        let used = counts.filter { $0.value >= 2 }
        if used.count >= 3 { return true }
        if used.count == 2 {
            let minority = used.values.min() ?? 0
            if transitions >= 6 && Double(minority) / Double(max(1, letters)) > 0.2 { return true }
        }
        // Mostly code symbols.
        let codeChars: Set<Character> = ["{", "}", "<", ">", ";", "=", "/", "\\", "|", "_", "$", "#", "(", ")", "[", "]"]
        let visible = text.filter { !$0.isWhitespace }
        if visible.count >= 20 {
            let code = visible.filter { codeChars.contains($0) }.count
            if Double(code) / Double(visible.count) > 0.25 { return true }
        }
        return false
    }

    static let message: String = "The model produced unreadable text. Try another model."
}

/// The one-time check when a chat model loads for the first time.
enum ChatSelfTest {
    static let prompt: String = "Complete this sentence with one word: The capital of France is"

    static func passed(_ output: String) -> Bool {
        // Anywhere in the output, thinking included (Qwen3.5 may start by thinking).
        let text = output.lowercased()
        return text.contains("paris") || text.contains("باريس")
    }
}

/// Which chat models passed / failed the self-test (kept across launches).
extension ChatModelStore {
    private static let verifiedKey = "chat.verifiedModels"
    private static let unsupportedKey = "chat.unsupportedModels"
    private static let lastWorkingKey = "chat.lastWorkingModel"

    var verified: Set<String> { Set(UserDefaults.standard.stringArray(forKey: ChatModelStore.verifiedKey) ?? []) }

    var unsupported: Set<String> { Set(UserDefaults.standard.stringArray(forKey: ChatModelStore.unsupportedKey) ?? []) }

    func isUnsupported(_ repo: String) -> Bool { unsupported.contains(repo) }

    /// Once: the old quick test could fail models that think first; test them again.
    func resetUnsupportedOnce() {
        guard !UserDefaults.standard.bool(forKey: "chat.unsupportedResetV2") else { return }
        UserDefaults.standard.set(true, forKey: "chat.unsupportedResetV2")
        UserDefaults.standard.removeObject(forKey: ChatModelStore.unsupportedKey)
    }

    func markVerified(_ repo: String) {
        var v = verified
        v.insert(repo)
        UserDefaults.standard.set(Array(v), forKey: ChatModelStore.verifiedKey)
        UserDefaults.standard.set(repo, forKey: ChatModelStore.lastWorkingKey)
        var u = unsupported
        u.remove(repo)
        UserDefaults.standard.set(Array(u), forKey: ChatModelStore.unsupportedKey)
        objectWillChange.send()
    }

    /// Marks the model as not working and switches back to the last model that worked.
    func markUnsupported(_ repo: String) {
        var u = unsupported
        u.insert(repo)
        UserDefaults.standard.set(Array(u), forKey: ChatModelStore.unsupportedKey)
        var v = verified
        v.remove(repo)
        UserDefaults.standard.set(Array(v), forKey: ChatModelStore.verifiedKey)
        if selectedRepo == repo {
            let last = UserDefaults.standard.string(forKey: ChatModelStore.lastWorkingKey)
            if let l = last, l != repo, installed.contains(where: { $0.repo == l }) {
                selectedRepo = l
            } else {
                selectedRepo = installed.first(where: { $0.repo != repo && !u.contains($0.repo) })?.repo
            }
        }
        objectWillChange.send()
    }

    /// "Test again" on an unsupported model.
    func clearUnsupported(_ repo: String) {
        var u = unsupported
        u.remove(repo)
        UserDefaults.standard.set(Array(u), forKey: ChatModelStore.unsupportedKey)
        objectWillChange.send()
    }
}
