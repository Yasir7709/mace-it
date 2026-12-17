import Foundation
import SwiftUI

/// Assistant chats: Fast (short, no thinking), Smart (full answers), Think (thinking on).
enum AssistantMode: String, CaseIterable, Identifiable {
    case fast, smart, think

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fast: return "Fast"
        case .smart: return "Smart"
        case .think: return "Think"
        }
    }

    var subtitle: String {
        switch self {
        case .fast: return "Quick, short answers"
        case .smart: return "Full answers"
        case .think: return "Thinks first, then answers"
        }
    }

    var icon: String {
        switch self {
        case .fast: return "bolt"
        case .smart: return "sparkles"
        case .think: return "brain"
        }
    }

    /// Answer tokens (Think: after the thinking).
    var answerTokens: Int {
        switch self {
        case .fast: return 400
        case .smart: return 1024
        case .think: return 2048
        }
    }

    /// Thinking is capped; at the cap the model is asked to answer now.
    static var thinkingCap: Int { RulesStore.shared.int("num.chat.thinkingCap") }
}

/// Settings › Chat › Assistant: instructions, memory and the mode (Assistant chats only;
/// characters never use any of this).
@MainActor
final class AssistantSettings: ObservableObject {
    static let shared = AssistantSettings()

    static let defaultInstructions: String = "You are a smart, honest and helpful assistant. Answer in the user's language. Be accurate; if you are not sure, say so instead of guessing. Give the direct answer first, then the key details. Use short paragraphs, bullet points for lists and steps, bold for key terms, tables for comparisons, and code blocks for code. Keep simple answers short and go deeper only when the question needs it. Today's date is {date}. You run fully offline on the user's iPhone and have no internet access, so you can't look things up; say so when asked about recent events."

    @Published var instructions: String {
        didSet { UserDefaults.standard.set(instructions, forKey: "assistant.instructions") }
    }
    /// Short facts the user shared (name, preferences), added to the system prompt.
    @Published var memory: String {
        didSet { UserDefaults.standard.set(memory, forKey: "assistant.memory") }
    }
    /// Prompt helper instructions (Settings › Chat › Prompt helper instructions).
    @Published var helperInstructions: String {
        didSet { UserDefaults.standard.set(helperInstructions, forKey: "helper.instructions") }
    }
    @Published var mode: AssistantMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "assistant.mode") }
    }
    /// User messages in Assistant chats when the memory was last updated.
    var memoryCount: Int {
        get { UserDefaults.standard.integer(forKey: "assistant.memoryCount") }
        set { UserDefaults.standard.set(newValue, forKey: "assistant.memoryCount") }
    }

    private init() {
        instructions = UserDefaults.standard.string(forKey: "assistant.instructions") ?? AssistantSettings.defaultInstructions
        memory = UserDefaults.standard.string(forKey: "assistant.memory") ?? ""
        helperInstructions = UserDefaults.standard.string(forKey: "helper.instructions") ?? PromptHelper.defaultInstructions
        mode = AssistantMode(rawValue: UserDefaults.standard.string(forKey: "assistant.mode") ?? "") ?? .smart
    }

    /// Temperature 0.6, top-p 0.9, repetition penalty 1.05.
    static var generation: ChatGenerationSettings {
        var s = ChatGenerationSettings()
        s.temperature = 0.6
        s.topP = 0.9
        s.repetitionPenalty = 1.05
        s.repetitionContext = 64
        s.repeatStopLimit = 12
        return s
    }

    /// About 8k tokens of chat (oldest messages are dropped first; the system prompt stays).
    static let contextCharacters: Int = 24_000

    /// The system prompt: the instructions with today's date, the memory, and the mode.
    func systemPrompt(canSeeImages: Bool, mode: AssistantMode) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.locale = Locale(identifier: "en_US")
        var text = instructions.replacingOccurrences(of: "{date}", with: formatter.string(from: Date()))
        if canSeeImages {
            text += "\n\nYou can see photos the user attaches: describe them and read any text in them when asked."
        }
        let facts = memory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !facts.isEmpty { text += "\n\nWhat you know about the user: \(facts)" }
        text += "\n\nFor casual chat, flirting or roleplay, reply conversationally like a person texting: no headings, no bold, no numbered lists, short paragraphs. Use Markdown structure only for real questions, explanations, steps, comparisons or code."
        text += "\n\n" + ChatPrompts.languageRule
        if mode == .fast { text += "\n\nAnswer briefly: a few sentences at most." }
        return text
    }

    func resetInstructions() { instructions = AssistantSettings.defaultInstructions }
}
