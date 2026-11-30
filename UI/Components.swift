import SwiftUI
import UIKit

/// Shared spring used across the app.
let appSpring = Animation.spring(response: 0.38, dampingFraction: 0.82)

/// Round frosted icon button (top bar, composer). Default 44 pt = Apple's minimum touch target.
struct CircleIconButton: View {
    let systemName: String
    var size: CGFloat = 44
    var filled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CircleIconLabel(systemName: systemName, size: size, filled: filled)
        }
        .buttonStyle(PressableStyle())
    }
}

struct CircleIconLabel: View {
    let systemName: String
    var size: CGFloat = 44
    var filled: Bool = false

    var body: some View {
        Image(systemName: systemName)
            // Thin, clean symbols; the white Send/Stop button stays a bit bolder to read well.
            .font(.system(size: size * 0.4, weight: filled ? .medium : .light))
            .foregroundStyle(filled ? Color.black : Color.white)
            .frame(width: size, height: size)
            .background {
                if filled {
                    Circle().fill(Color.white)
                } else {
                    Circle().fill(.ultraThinMaterial)
                }
            }
            .overlay(Circle().stroke(Color.white.opacity(filled ? 0 : 0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
            // The Generate / Stop button glows in the accent colour.
            .shadow(color: filled ? Theme.accent.opacity(0.55) : .clear, radius: 16)
            .contentShape(Circle())
    }
}

/// Scales down a little while pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Frosted pill with an icon and text (chips, mode pill). Selected = solid white, black text.
struct PillLabel: View {
    let text: String
    var systemImage: String?
    var highlighted: Bool = false
    var showsChevron: Bool = false
    /// Longer text is cut with "…" so the pill never runs off screen.
    var maxCharacters: Int = 22

    static func shorten(_ text: String, to limit: Int) -> String {
        guard text.count > limit, limit > 1 else { return text }
        return String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage = systemImage {
                Image(systemName: systemImage).font(.system(size: 13, weight: .light))
            }
            Text(PillLabel.shorten(text, to: maxCharacters))
                .font(.system(size: 14, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            if showsChevron {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .regular))
                    .opacity(0.7)
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background {
            if highlighted {
                // Selected: the icon's cyan→violet gradient, softened.
                Capsule().fill(Theme.accentGradient).opacity(0.85)
            } else {
                Capsule().fill(.ultraThinMaterial)
            }
        }
        .overlay(Capsule().stroke(Color.white.opacity(highlighted ? 0 : 0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
        .contentShape(Capsule())
    }
}

/// Coloured badge, e.g. "MLX Swift" / "Core ML".
struct EngineBadge: View {
    let engine: EngineKind

    var color: Color {
        switch engine {
        case .mlx: return Color(red: 0.55, green: 0.45, blue: 1.0)
        case .coreML: return Color(red: 0.2, green: 0.75, blue: 0.95)
        case .preview: return Color.gray
        }
    }

    var body: some View {
        Text(engine.displayName)
            .font(.system(size: 11, weight: .bold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.16)))
    }
}

/// Loads a downscaled image from disk without blocking the UI.
struct ThumbnailView: View {
    let url: URL
    var maxPixel: Int = 600
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image = image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Rectangle().fill(Color.white.opacity(0.06))
            }
        }
        .task(id: url) {
            if let hit = ThumbnailCache.shared.cached(url, maxPixel: maxPixel) {
                image = hit
                return
            }
            let loaded = await ThumbnailCache.shared.thumbnail(for: url, maxPixel: maxPixel)
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}

/// Floating message at the top of the screen.
struct ToastView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
    }
}

/// "12.3s" or "1m 04s"
func formatElapsed(_ seconds: Double) -> String {
    if seconds < 60 { return String(format: "%.1fs", seconds) }
    let m = Int(seconds) / 60
    let s = Int(seconds) % 60
    return String(format: "%dm %02ds", m, s)
}
