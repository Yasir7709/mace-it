import SwiftUI

/// "Prompt helper" (wand): the text is replaced with ONE rewritten positive prompt for the
/// selected model (Undo in the banner).
struct PromptWandButton: View {
    @Binding var text: String
    let family: PromptRewriter.Family
    var character: Bool = false
    @EnvironmentObject private var app: AppState
    @State private var busy = false

    var body: some View {
        Button(action: run) {
            ZStack {
                if busy {
                    ProgressView().tint(Theme.accent).scaleEffect(0.8)
                } else {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(text.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                }
            }
            .frame(width: 36, height: 36)
            .background(Circle().fill(Color.white.opacity(0.08)))
            .overlay(Circle().stroke(Theme.border, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
        .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityLabel("Prompt helper")
    }

    private func run() {
        Haptics.light()
        let before = text
        busy = true
        Task { @MainActor in
            let result: String? = await PromptRewriter.rewrite(before, family: family, character: character)
            busy = false
            guard let r = result else {
                app.showToast("No chat model reachable (Cloud GPU or PC)")
                return
            }
            text = r
            app.showToast("Prompt rewritten for \(family.label)", actionTitle: "Undo") { text = before }
        }
    }
}
