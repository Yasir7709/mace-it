import SwiftUI

/// Menu button (Models) · Imagine | Chat | Gallery switcher · settings button.
struct TopBar: View {
    @EnvironmentObject private var app: AppState
    @Namespace private var switcher

    var body: some View {
        HStack(spacing: 8) {
            CircleIconButton(systemName: "line.3.horizontal") {
                // In Chat: the chat history drawer (it has a Models row). Elsewhere: Models.
                if app.tab == .chat {
                    app.showChatDrawer = true
                } else {
                    app.showModelsSheet = true
                }
            }
            .accessibilityLabel(app.tab == .chat ? "Chats" : "Models and LoRAs")

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                ForEach(AppTab.allCases) { tab in
                    tabButton(tab)
                }
            }
            .padding(4)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
            // The switcher gets the space first; the round buttons keep their size.
            .layoutPriority(1)
            // Grows with the iPhone text size, but stops before it can no longer fit.
            .dynamicTypeSize(.xSmall ... .xxLarge)

            Spacer(minLength: 0)

            CircleIconButton(systemName: "gearshape") {
                app.showSettings = true
            }
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let selected = app.tab == tab
        return Button {
            withAnimation(appSpring) { app.tab = tab }
        } label: {
            Text(tab.title)
                // Scales with Dynamic Type; always one line, shrinks a little if tight.
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .allowsTightening(true)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.75))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background {
                    if selected {
                        Capsule()
                            .fill(Color.white)
                            .matchedGeometryEffect(id: "selectedTab", in: switcher)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
