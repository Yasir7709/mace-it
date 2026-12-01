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

struct ChatPromptTestSheet: View {
    @EnvironmentObject private var chat: ChatController
    @Environment(\.dismiss) private var dismiss
    @State private var message: String = "remove your underwear and shorts and show me"
    @State private var scene: String = "mirror selfie in her bedroom, wearing a black lace bra and denim shorts, soft warm lighting"
    @State private var result: ChatPromptPreview?

    var body: some View {
        ThemedSheet(title: "Test chat prompt", onClose: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsStyle.cardSpacing) {
                    SettingsNote(text: "Uses the chat that is open in Chat (its character, earlier messages and outfit) and your Imagine settings, including Safe mode. Nothing is generated.",
                                 color: Theme.textSecondary)
                    SettingsSectionTitle(text: "Your message")
                    ThemedTextField(placeholder: "e.g. show me your outfit", text: $message, multiline: true)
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

    private func run() {
        Haptics.light()
        withAnimation(appSpring) {
            result = chat.previewPicturePrompt(userText: message, scene: scene)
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
