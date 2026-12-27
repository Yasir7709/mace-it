import SwiftUI
import UIKit

/// ONE themed "Done" pill for the whole app, in its own thin row directly above the keyboard
/// (the text field's input accessory view). iOS counts that row as part of the keyboard, so
/// screens and sheets move up by its height and nothing is hidden behind it.
/// The chat message bar never gets it (it has its own buttons; swipe down or tap the messages).
@MainActor
final class KeyboardDoneOverlay {
    static let shared = KeyboardDoneOverlay()
    /// True while the chat message field is focused (set by the chat composer).
    var chatFieldFocused: Bool = false {
        didSet { if chatFieldFocused != oldValue { refreshCurrent() } }
    }
    private var started = false
    private weak var current: UIResponder?
    private lazy var row: UIView = KeyboardDoneOverlay.makeRow()

    static let rowHeight: CGFloat = 48

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(forName: UITextField.textDidBeginEditingNotification, object: nil, queue: .main) { (n: Notification) in
            let field: UITextField? = n.object as? UITextField
            MainActor.assumeIsolated { KeyboardDoneOverlay.shared.began(field) }
        }
        center.addObserver(forName: UITextView.textDidBeginEditingNotification, object: nil, queue: .main) { (n: Notification) in
            let view: UITextView? = n.object as? UITextView
            MainActor.assumeIsolated { KeyboardDoneOverlay.shared.began(view) }
        }
    }

    private func began(_ responder: UIResponder?) {
        guard let r = responder else { return }
        current = r
        apply(to: r)
        // The chat composer's focus flag may change a moment later: check once more.
        DispatchQueue.main.async { [weak self] in self?.refreshCurrent() }
    }

    private func refreshCurrent() {
        guard let r = current, r.isFirstResponder else { return }
        apply(to: r)
    }

    /// Sets (or removes) the Done row on the field; reloads only when it changed.
    private func apply(to r: UIResponder) {
        let want: UIView? = chatFieldFocused ? nil : row
        if let f = r as? UITextField {
            guard f.inputAccessoryView !== want else { return }
            f.inputAccessoryView = want
            f.reloadInputViews()
        } else if let t = r as? UITextView {
            guard t.inputAccessoryView !== want else { return }
            t.inputAccessoryView = want
            t.reloadInputViews()
        }
    }

    /// Full-width keyboard-coloured row, the pill on the right.
    private static func makeRow() -> UIView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: rowHeight),
                              inputViewStyle: .keyboard)
        bar.autoresizingMask = [.flexibleWidth]
        bar.allowsSelfSizing = false
        let host = UIHostingController(rootView: KeyboardDonePill())
        host.view.backgroundColor = .clear
        host.sizingOptions = .intrinsicContentSize
        host.view.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            host.view.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
        KeyboardDoneOverlay.hostKeeper = host
        return bar
    }

    /// Keeps the pill's hosting controller alive.
    private static var hostKeeper: UIViewController?
}

struct KeyboardDonePill: View {
    var body: some View {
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
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Hide keyboard")
    }
}
