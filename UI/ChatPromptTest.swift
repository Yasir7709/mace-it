import SwiftUI

/// Settings › About › "Test chat prompt": type a chat message and see the final positive
/// and negative prompt the app would use for the picture (nothing is generated).
struct ChatPromptTestRow: View {
    @State private var open = false

    var body: some View {
        CompactRow(title: "Test chat prompt", topic: nil) {
            Button("Open") { open = true }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .buttonStyle(.plain)
        }
        .sheet(isPresented: $open) {
            ChatPromptTestSheet()
                .settingsSheetStyle()
                .presentationDetents([.large])
        }
    }
}

/// One test message (yours or hers).
struct TestChatMessage: Identifiable {
    let id = UUID()
    var fromUser: Bool
    var text: String
}

struct ChatPromptTestSheet: View {
    @EnvironmentObject private var chat: ChatController
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [TestChatMessage] = [
        TestChatMessage(fromUser: true, text: "tits"),
        TestChatMessage(fromUser: false, text: "mmm you like my chest? I'm still in my black bra 😏"),
        TestChatMessage(fromUser: true, text: "let me see")
    ]
    @State private var useOpenChat = true
    @State private var scene: String = "mirror selfie in her bedroom, wearing a black lace bra and denim shorts, soft warm lighting"
    @State private var result: ChatPromptPreview?

    var body: some View {
        ThemedSheet(title: "Test chat prompt", onClose: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsStyle.cardSpacing) {
                    SettingsNote(text: "Type 1–3 messages in a row (yours and hers) to test follow-ups. Uses the open chat's character and your Imagine settings, including Safe mode. Nothing is generated.",
                                 color: Theme.textSecondary)
                    CompactGroup {
                        ThemedToggleRow(title: "After the open chat's messages", subtitle: "Off = these messages only",
                                        isOn: $useOpenChat)
                    }
                    SettingsSectionTitle(text: "Messages")
                    ForEach($messages) { (m: Binding<TestChatMessage>) in
                        TestMessageRow(message: m, onDelete: { remove(m.wrappedValue.id) })
                    }
                    if messages.count < 3 {
                        HStack(spacing: 8) {
                            ThemedPillButton(title: "Add yours", systemImage: "plus", style: .glass, height: 36,
                                             action: { add(fromUser: true) })
                            ThemedPillButton(title: "Add hers", systemImage: "plus", style: .glass, height: 36,
                                             action: { add(fromUser: false) })
                        }
                    }
                    SettingsSectionTitle(text: "Scene the chat model wrote (example)")
                    ThemedTextField(placeholder: "mirror selfie, wearing…", text: $scene, multiline: true)
                    ThemedPillButton(title: "Show final prompt", systemImage: "text.magnifyingglass", style: .gradient,
                                     action: { run() })
                    if let r = result {
                        ChatPromptTestResult(result: r)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func add(fromUser: Bool) {
        withAnimation(appSpring) { messages.append(TestChatMessage(fromUser: fromUser, text: "")) }
    }

    private func remove(_ id: UUID) {
        withAnimation(appSpring) { messages.removeAll { $0.id == id } }
    }

    private func run() {
        Haptics.light()
        let list: [(role: ChatRole, text: String)] = messages
            .filter { (m: TestChatMessage) -> Bool in !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { (m: TestChatMessage) -> (role: ChatRole, text: String) in (role: m.fromUser ? .user : .assistant, text: m.text) }
        withAnimation(appSpring) {
            result = chat.previewPicturePrompt(messages: list, scene: scene, useOpenChat: useOpenChat)
        }
    }
}

/// "You" / "Her" switch, the text, and a remove button.
struct TestMessageRow: View {
    @Binding var message: TestChatMessage
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ThemedSegmented(options: [(title: "You", value: true), (title: "Her", value: false)],
                                selection: $message.fromUser)
                    .frame(width: 150)
                Spacer()
                Button(action: onDelete) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove message")
            }
            ThemedTextField(placeholder: message.fromUser ? "Your message" : "Her reply", text: $message.text, multiline: true)
        }
    }
}

struct ChatPromptTestResult: View {
    let result: ChatPromptPreview

    var body: some View {
        CompactGroup {
            if !result.note.isEmpty {
                SettingsNote(text: result.note, color: Theme.textSecondary)
                    .padding(.vertical, 8)
            }
            if !result.positive.isEmpty {
                SettingsHairline()
                FinalPromptRow(title: "Outfit (worked out by the app)", text: result.outfit)
                    .padding(.vertical, 8)
                SettingsHairline()
                FinalPromptRow(title: "Pose and camera view (worked out by the app)", text: result.pose)
                    .padding(.vertical, 8)
                SettingsHairline()
                FinalPromptRow(title: "Told to the hidden scene step", text: result.sceneNote)
                    .padding(.vertical, 8)
                SettingsHairline()
                FinalPromptRow(title: "Final prompt", text: result.positive)
                    .padding(.vertical, 8)
                SettingsHairline()
                FinalPromptRow(title: "Final negative prompt", text: result.negative.isEmpty ? "None" : result.negative)
                    .padding(.vertical, 8)
            }
        }
    }
}
