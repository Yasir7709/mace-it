import Foundation

/// The reply language, decided by the app (never by the model): the user's LATEST message,
/// unless they explicitly asked for a language ("reply in Arabic", "تكلم انجليزي"), which
/// holds until they ask otherwise. Older messages, memory and the character card never
/// change it. Unclear (emojis, links) → English.
enum ChatLanguage: String {
    case english, arabic

    /// The last line of every system prompt.
    var instruction: String {
        self == .english ? "Reply in English only." : "Reply in Saudi Arabic only."
    }

    /// Added to the latest user message as a reminder.
    var reminder: String {
        self == .english ? "[Reply in English only.]" : "[Reply in Saudi Arabic only, with no English words.]"
    }

    /// Arabic or English letters, whichever there are more of (nil = no letters).
    static func detect(_ text: String) -> ChatLanguage? {
        var arabic = 0, latin = 0
        let cleaned = text.replacingOccurrences(of: "https?://\\S+", with: " ", options: .regularExpression)
        for s in cleaned.unicodeScalars {
            let v = s.value
            if (0x0600...0x06FF).contains(v) || (0x0750...0x077F).contains(v) || (0xFB50...0xFEFF).contains(v) {
                arabic += 1
            } else if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                latin += 1
            }
        }
        if arabic == 0 && latin == 0 { return nil }
        return arabic >= latin ? .arabic : .english
    }

    /// An explicit request for a language in this message (nil = none).
    static func requested(in text: String) -> ChatLanguage? {
        let t = " " + text.lowercased() + " "
        let english: [String] = ["reply in english", "answer in english", "speak english", "talk in english", "in english please",
                                 "write in english", "english please", "switch to english",
                                 "تكلم انجليزي", "تكلم إنجليزي", "تكلمي انجليزي", "رد بالانجليزي", "ردي بالانجليزي",
                                 "بالانجليزي", "بالإنجليزي", "بالانجليزية", "بالإنجليزية", "كلمني انجليزي"]
        let arabic: [String] = ["reply in arabic", "answer in arabic", "speak arabic", "talk in arabic", "in arabic please",
                                "write in arabic", "arabic please", "switch to arabic",
                                "تكلم عربي", "تكلمي عربي", "رد بالعربي", "ردي بالعربي", "بالعربي", "بالعربية", "كلمني عربي"]
        if english.contains(where: { t.contains($0) }) { return .english }
        if arabic.contains(where: { t.contains($0) }) { return .arabic }
        return nil
    }

    /// The language for the next reply, from the chat's user messages (oldest → newest).
    static func forReply(userMessages: [String]) -> ChatLanguage {
        var override: ChatLanguage? = nil
        for m in userMessages {
            if let r = requested(in: m) { override = r }
        }
        if let o = override { return o }
        if let last = userMessages.last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
           let d = detect(last) {
            return d
        }
        return .english
    }
}
