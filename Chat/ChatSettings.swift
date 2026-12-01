import Foundation
import SwiftUI

/// How the chat model writes (Settings › Advanced › Chat).
struct ChatGenerationSettings: Codable, Equatable, Sendable {
    var temperature: Double = 0.8
    var topP: Double = 0.9
    var repetitionPenalty: Double = 1.1
    /// Tokens the repetition penalty looks back over.
    var repetitionContext: Int = 64
    var maxTokensFast: Int = 80
    var maxTokensDetailed: Int = 160
    /// Stop when the same character / piece repeats more than this many times in a row.
    var repeatStopLimit: Int = 8

    static let defaults = ChatGenerationSettings()

    func maxTokens(for mode: ChatReplyMode) -> Int {
        // Texting replies: hard caps of 80 (Fast) and 160 (Detailed) tokens.
        mode == .fast ? min(80, maxTokensFast) : min(160, maxTokensDetailed)
    }

    mutating func clamp() {
        temperature = min(1.5, max(0.1, temperature))
        topP = min(1.0, max(0.5, topP))
        repetitionPenalty = min(1.5, max(1.0, repetitionPenalty))
        repetitionContext = min(256, max(16, repetitionContext))
        maxTokensFast = min(80, max(30, maxTokensFast))
        maxTokensDetailed = min(160, max(60, maxTokensDetailed))
        repeatStopLimit = min(30, max(4, repeatStopLimit))
    }
}

/// Saved in UserDefaults as JSON.
@MainActor
final class ChatSettingsStore: ObservableObject {
    static let shared = ChatSettingsStore()
    private static let key = "chat.generationSettings"

    @Published var settings: ChatGenerationSettings {
        didSet {
            var s = settings
            s.clamp()
            if s != settings { settings = s; return }
            save()
        }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: ChatSettingsStore.key),
           let s = try? JSONDecoder().decode(ChatGenerationSettings.self, from: data) {
            settings = s
        } else {
            settings = ChatGenerationSettings.defaults
        }
    }

    func reset() {
        settings = ChatGenerationSettings.defaults
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: ChatSettingsStore.key)
        }
    }
}

/// Spots a loop such as "لا||||||||||||" or the same word over and over while streaming.
struct RepetitionGuard {
    let limit: Int
    private var lastPiece: String = ""
    private var pieceRun: Int = 0

    init(limit: Int) {
        self.limit = limit
    }

    /// Adds a streamed piece; returns true when the text is looping.
    mutating func add(_ piece: String, total text: String) -> Bool {
        let trimmed = piece.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty && piece == lastPiece {
            pieceRun += 1
        } else {
            lastPiece = piece
            pieceRun = 1
        }
        if pieceRun > limit { return true }
        return RepetitionGuard.tailRun(text) > limit
    }

    /// Length of the run of one repeated (non-space) character at the end.
    static func tailRun(_ text: String) -> Int {
        guard let last = text.last, !last.isWhitespace else { return 0 }
        var run = 0
        for ch in text.reversed() {
            if ch == last { run += 1 } else { break }
        }
        return run
    }

    /// Removes the looping tail (repeated characters or repeated pieces).
    static func trimmed(_ text: String, lastPiece: String) -> String {
        var t = text
        let run = tailRun(t)
        if run > 3 { t = String(t.dropLast(run)) }
        if !lastPiece.isEmpty {
            while t.hasSuffix(lastPiece) && t.count > lastPiece.count {
                let candidate = String(t.dropLast(lastPiece.count))
                if !candidate.hasSuffix(lastPiece) { break }
                t = candidate
            }
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
