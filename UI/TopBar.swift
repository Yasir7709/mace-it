import SwiftUI

/// Menu button · Imagine | Models | Gallery switcher · settings button.
struct TopBar: View {
    @EnvironmentObject private var app: AppState
    @Namespace private var switcher

    var body: some View {
        HStack(spacing: 10) {
            CircleIconButton(systemName: "line.3.horizontal") {
                app.showModelsSheet = true
            }
            .accessibilityLabel("Models and LoRAs")

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                ForEach(AppTab.allCases) { tab in
                    tabButton(tab)
                }
            }
            .padding(4)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))

            Spacer(minLength: 0)

            CircleIconButton(systemName: "gearshape") {
                app.showSettings = true
            }
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let selected = app.tab == tab
        return Button {
            withAnimation(appSpring) { app.tab = tab }
        } label: {
            Text(tab.title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.75))
                .padding(.horizontal, 14)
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
