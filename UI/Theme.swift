import SwiftUI
import UIKit

/// One shared set of design values used everywhere in the app.
enum Theme {
    // Colours
    static let background = Color.black
    static let cyan = Color(red: 0.20, green: 0.85, blue: 1.00)
    static let violet = Color(red: 0.62, green: 0.38, blue: 1.00)
    /// Small tints only (toggles, sliders, progress). A violet from the gradient, so
    /// nothing in the app ever looks like default iOS blue. See CLAUDE.md.
    static let accent = Color(red: 0.58, green: 0.46, blue: 1.00)
    static let accentGradient = LinearGradient(colors: [cyan, violet], startPoint: .leading, endPoint: .trailing)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.62)
    static let textTertiary = Color.white.opacity(0.42)
    static let fill = Color.white.opacity(0.07)          // cards / rows
    static let fillStrong = Color.white.opacity(0.12)    // buttons
    static let stroke = Color.white.opacity(0.10)
    static let danger = Color(red: 1.00, green: 0.42, blue: 0.42)
    /// Dark glass surfaces (cards, popups) and their 1pt border.
    static let surface = Color(white: 0.09)
    static let border = Color.white.opacity(0.12)
    static let dim = Color.black.opacity(0.55)

    // Shape
    static let radiusSmall: CGFloat = 12
    static let radius: CGFloat = 18
    static let radiusLarge: CGFloat = 26
    static let radiusPopup: CGFloat = 22
    /// Menus and chip popups (CLAUDE.md › Menus).
    static let radiusMenu: CGFloat = 18

    // Spacing
    static let gap: CGFloat = 8
    static let padding: CGFloat = 14

    // Type
    static let title = Font.system(size: 17, weight: .semibold)
    static let body = Font.system(size: 15)
    static let bodyMedium = Font.system(size: 15, weight: .medium)
    static let caption = Font.system(size: 12)
    static let sectionHeader = Font.system(size: 12, weight: .semibold)
}

/// Light taps of feedback for Generate, Stop and chip choices.
enum Haptics {
    static func light() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }

    static func success() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }
}

/// The same header in every sheet: title in the middle, round frosted close button.
struct SheetHeader: View {
    let title: String
    var onClose: () -> Void

    var body: some View {
        ZStack {
            Text(title)
                .font(Theme.title)
                .foregroundStyle(Theme.textPrimary)
            HStack {
                Spacer()
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(.ultraThinMaterial))
                        .overlay(Circle().stroke(Theme.stroke, lineWidth: 1))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }
}

/// Standard frosted sheet look used by every sheet.
extension View {
    func appSheetStyle(detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        self
            .presentationDetents(detents)
            .presentationDragIndicator(.visible)
            .presentationBackground(.ultraThinMaterial)
            .presentationCornerRadius(Theme.radiusLarge + 4)
            .tint(Theme.accent)
            .preferredColorScheme(.dark)
    }
}

/// Small text-style button in the app style (replaces default blue text buttons).
struct AppTextButton: View {
    let title: String
    var systemImage: String? = nil
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: 6) {
                if let s = systemImage { Image(systemName: s).font(.system(size: 13, weight: .regular)) }
                Text(title).font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(role == .destructive ? Theme.danger : Theme.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(Capsule().fill(role == .destructive ? Theme.danger.opacity(0.14) : Theme.fillStrong))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

/// App names shown to the person.
enum AppInfo {
    /// Full name used inside the app (About, first-launch title).
    static let fullName = "Mace it AI Offline"
    /// Home-screen name (shorter so it isn't cut off under the icon).
    static let shortName = "Mace it AI"
    static var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}
