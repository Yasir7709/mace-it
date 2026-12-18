import SwiftUI
import UIKit

/// ONE themed "Done" pill above the keyboard, on every screen and sheet (instead of a system
/// "Done" per text field). It lives in its own see-through window, so it also shows above
/// sheets and needs no NavigationStack; taps anywhere else go through to the app.
@MainActor
final class KeyboardDoneOverlay {
    static let shared = KeyboardDoneOverlay()
    private var window: KeyboardPassthroughWindow?
    private let model = KeyboardDoneModel()
    private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { (n: Notification) in
            let frame: CGRect? = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            MainActor.assumeIsolated { KeyboardDoneOverlay.shared.keyboard(frame) }
        }
        center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { (_: Notification) in
            MainActor.assumeIsolated { KeyboardDoneOverlay.shared.keyboard(nil) }
        }
    }

    private func keyboard(_ frame: CGRect?) {
        let screen: CGFloat = UIScreen.main.bounds.height
        guard let f = frame, f.minY < screen - 1, f.height > 80 else {
            withAnimation(.easeOut(duration: 0.2)) { model.keyboardTop = nil }
            return
        }
        ensureWindow()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { model.keyboardTop = f.minY }
    }

    private func ensureWindow() {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let w = KeyboardPassthroughWindow(windowScene: scene)
        w.windowLevel = UIWindow.Level.statusBar + 1
        w.backgroundColor = .clear
        let host = UIHostingController(rootView: KeyboardDonePill(model: model))
        host.view.backgroundColor = .clear
        w.rootViewController = host
        w.isHidden = false
        window = w
    }
}

final class KeyboardDoneModel: ObservableObject {
    /// The keyboard's top edge (screen points); nil = no keyboard.
    @Published var keyboardTop: CGFloat? = nil
}

/// Touches that don't hit the pill go through to the app below.
final class KeyboardPassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit: UIView? = super.hitTest(point, with: event)
        if hit === rootViewController?.view { return nil }
        return hit
    }
}

struct KeyboardDonePill: View {
    @ObservedObject var model: KeyboardDoneModel

    var body: some View {
        GeometryReader { (geo: GeometryProxy) in
            if let top = model.keyboardTop {
                let globalTop: CGFloat = geo.frame(in: .global).minY
                Button {
                    Haptics.light()
                    KeyboardHider.hide()
                } label: {
                    Text("Done")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .background(Capsule().fill(Theme.accentGradient))
                        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Hide keyboard")
                .position(x: geo.size.width - 52, y: top - globalTop - 26)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
    }
}
