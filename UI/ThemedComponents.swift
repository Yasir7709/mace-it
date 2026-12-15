import SwiftUI
import UIKit

// The app's own menus, popups, sheets and controls. See CLAUDE.md: never use the system
// Menu / Picker / confirmationDialog / alert for user-facing UI — use these instead.

// MARK: - Glass surface

/// Dark glass with a soft top highlight, 1pt light border and a soft shadow.
struct ThemedGlass: ViewModifier {
    var radius: CGFloat = Theme.radiusPopup

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return content
            .background(.ultraThinMaterial, in: shape)
            .background(shape.fill(Color.black.opacity(0.35)))
            .overlay(
                shape.fill(LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0)],
                                          startPoint: .top, endPoint: .center))
                    .allowsHitTesting(false)
            )
            .overlay(shape.stroke(Theme.border, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.5), radius: 20, x: 0, y: 10)
    }
}

/// Gradient checkmark for the selected row / option.
struct ThemedCheckmark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Theme.accentGradient)
    }
}

// MARK: - ThemedMenu

/// One row in a ThemedMenu.
struct ThemedMenuItem: Identifiable {
    let id = UUID()
    var title: String
    var subtitle: String? = nil
    var systemImage: String? = nil
    var selected: Bool = false
    var destructive: Bool = false
    var disabled: Bool = false
    /// Custom leading view (e.g. an avatar) instead of the icon.
    var leading: AnyView? = nil
    var isDivider: Bool = false
    var action: () -> Void = {}
    /// A small grey note (several lines, not tappable).
    var isNote: Bool = false

    static func divider() -> ThemedMenuItem {
        ThemedMenuItem(title: "", isDivider: true)
    }

    static func note(_ text: String) -> ThemedMenuItem {
        ThemedMenuItem(title: text, isNote: true)
    }
}

/// Glass popover menu opened by tapping `label`. Every menu in the app uses this (see
/// CLAUDE.md › Menus): it closes the keyboard first, is exactly as tall as its rows, never
/// taller than the space above (or below) the button, scrolls inside when needed and
/// scrolls the selected row into view.
struct ThemedMenu<Label: View>: View {
    let items: [ThemedMenuItem]
    var title: String? = nil
    var width: CGFloat = 280
    /// Kept for older callers; menus open above their button when there is room.
    var arrowEdge: Edge = .bottom
    @ViewBuilder let label: () -> Label

    var body: some View {
        ThemedPopover(width: width,
                      estimate: ThemedMenuLayout.contentHeight(items: items, hasTitle: title != nil),
                      scrollTarget: items.first(where: { $0.selected })?.id,
                      label: label) { (close: @escaping () -> Void) in
            ThemedMenuRows(title: title, items: items, dismiss: close)
        }
    }
}

/// The engine behind every themed menu and chip popup: keyboard first, then a popover
/// sized to its content within the free space, with an arrow pointing at the button.
struct ThemedPopover<Label: View, Content: View>: View {
    var width: CGFloat = 280
    /// Rough height before the real one is measured.
    var estimate: CGFloat = 200
    /// Scrolled into view when it opens (e.g. the selected row).
    var scrollTarget: UUID? = nil
    @ViewBuilder let label: () -> Label
    @ViewBuilder let content: (@escaping () -> Void) -> Content
    @State private var open = false
    /// Where the button is on screen (decides above / below and the height).
    @State private var anchor: CGRect = .zero
    @State private var layout: ThemedMenuLayout = ThemedMenuLayout(edge: .bottom, maxHeight: 400)

    private var panelWidth: CGFloat {
        min(ThemedMenuLayout.maxWidth, max(width, anchor.width))
    }

    var body: some View {
        Button {
            Haptics.light()
            show()
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { (g: GeometryProxy) in
                Color.clear
                    .onAppear { anchor = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { (_: CGRect, f: CGRect) in anchor = f }
            }
        }
        .onAppear { KeyboardWatch.shared.start() }
        .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: layout.edge) {
            ThemedPopoverPanel(width: panelWidth, maxHeight: layout.maxHeight, estimate: estimate,
                               scrollTarget: scrollTarget) {
                content({ open = false })
            }
            .presentationCompactAdaptation(.popover)
            .presentationBackground(.ultraThinMaterial)
            .presentationCornerRadius(Theme.radiusMenu)
        }
    }

    /// Closes the keyboard first (the button moves down with it), then opens the menu.
    private func show() {
        if KeyboardWatch.shared.visible {
            KeyboardWatch.dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
                layout = ThemedMenuLayout.make(anchor: anchor, needed: estimate)
                open = true
            }
        } else {
            layout = ThemedMenuLayout.make(anchor: anchor, needed: estimate)
            open = true
        }
    }
}

/// Scrolls only when the content is taller than the space; otherwise exactly its height.
struct ThemedPopoverPanel<Content: View>: View {
    let width: CGFloat
    let maxHeight: CGFloat
    let estimate: CGFloat
    var scrollTarget: UUID? = nil
    @ViewBuilder let content: () -> Content
    @State private var measured: CGFloat = 0

    var body: some View {
        let full: CGFloat = measured > 0 ? measured : estimate
        let height: CGFloat = min(maxHeight, full)
        ScrollViewReader { (proxy: ScrollViewProxy) in
            ScrollView(.vertical, showsIndicators: full > maxHeight + 1) {
                content()
                    .frame(width: width, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self, of: { (g: GeometryProxy) -> CGFloat in g.size.height },
                                      action: { (h: CGFloat) in measured = h })
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear {
                guard let target = scrollTarget else { return }
                DispatchQueue.main.async { proxy.scrollTo(target, anchor: .center) }
            }
        }
        .frame(width: width, height: height)
        .preferredColorScheme(.dark)
    }
}

/// Rows of a ThemedMenu: optional section header, rows and dividers.
struct ThemedMenuRows: View {
    let title: String?
    let items: [ThemedMenuItem]
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let t = title {
                ThemedMenuHeader(text: t)
            }
            ForEach(items) { (item: ThemedMenuItem) in
                if item.isDivider {
                    Rectangle().fill(Theme.border).frame(height: 0.5).padding(.vertical, 3)
                } else if item.isNote {
                    ThemedMenuNote(text: item.title)
                } else {
                    ThemedMenuRow(item: item) {
                        dismiss()
                        // Let the popover close first (the action may open a sheet or picker).
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { item.action() }
                    }
                    .id(item.id)
                }
            }
        }
        .padding(6)
    }
}

/// Small grey uppercase header of a menu or chip popup.
struct ThemedMenuHeader: View {
    let text: String
    var trailing: String? = nil

    var body: some View {
        HStack {
            Text(text.uppercased())
                .font(.system(size: 12, weight: .semibold))
                .kerning(0.5)
                .foregroundStyle(Theme.textTertiary)
            Spacer(minLength: 6)
            if let t = trailing {
                Text(t)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

/// Size and direction of a menu from where its button is on screen.
struct ThemedMenuLayout {
    let edge: Edge
    let maxHeight: CGFloat

    static let rowHeight: CGFloat = 44
    static let maxWidth: CGFloat = 340

    /// Estimated full height of the rows (row 44 + spacing, dividers, header, padding).
    static func contentHeight(items: [ThemedMenuItem], hasTitle: Bool) -> CGFloat {
        var h: CGFloat = 12 + (hasTitle ? 30 : 0)
        for item in items {
            if item.isDivider { h += 8 } else { h += (item.subtitle == nil ? rowHeight : 52) + 2 }
        }
        return h
    }

    /// Safe area of the app's window (the top bar sits below the top inset).
    static var windowInsets: UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window: UIWindow? = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
        return window?.safeAreaInsets ?? .zero
    }

    /// Above the button when there's room (max = space up to the top bar minus 12 pt),
    /// otherwise below it (down to the home indicator). Never under the top bar or keyboard.
    static func make(anchor: CGRect, needed: CGFloat) -> ThemedMenuLayout {
        let screen: CGRect = UIScreen.main.bounds
        let insets: UIEdgeInsets = windowInsets
        let topLimit: CGFloat = insets.top + 52
        let bottomLimit: CGFloat = screen.height - max(insets.bottom, 10)
        let arrow: CGFloat = 14
        let above: CGFloat = anchor.minY - topLimit - 12 - arrow
        let below: CGFloat = bottomLimit - anchor.maxY - 12 - arrow
        let openUp: Bool = above >= min(needed, 240) || above >= below
        let space: CGFloat = openUp ? above : below
        // arrowEdge .bottom = the popover sits above the button; .top = it hangs below.
        return ThemedMenuLayout(edge: openUp ? .bottom : .top, maxHeight: max(120, space))
    }
}

/// Knows whether the keyboard is up, so menus can close it before they open.
final class KeyboardWatch {
    static let shared = KeyboardWatch()
    private(set) var visible = false
    private var tokens: [NSObjectProtocol] = []

    func start() {
        guard tokens.isEmpty else { return }
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] (_: Notification) in
            self?.visible = true
        })
        tokens.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] (_: Notification) in
            self?.visible = false
        })
    }

    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

struct ThemedMenuRow: View {
    let item: ThemedMenuItem
    let tap: () -> Void

    private var color: Color { item.destructive ? Theme.danger : Theme.textPrimary }

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                if let leading = item.leading {
                    leading.frame(width: 26, height: 26)
                } else if let icon = item.systemImage {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(item.destructive ? Theme.danger : Theme.textSecondary)
                        .frame(width: 24)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(color)
                        .lineLimit(1)
                    if let sub = item.subtitle {
                        Text(sub)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if item.selected { ThemedCheckmark() }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: ThemedMenuLayout.rowHeight)
            .background {
                if item.selected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06))
                }
            }
            .contentShape(Rectangle())
            .opacity(item.disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(item.disabled)
    }
}

/// The usual label for a menu value: text + small chevron in a glass pill.
struct ThemedMenuLabel: View {
    let text: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let s = systemImage { Image(systemName: s).font(.system(size: 11, weight: .semibold)) }
            Text(text).font(.system(size: 14, weight: .medium)).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)).opacity(0.6)
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Capsule().fill(Theme.fillStrong))
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}

// MARK: - Popups (confirm / prompt / notice)

/// What a themed popup shows.
struct ThemedPopupContent {
    var title: String
    var message: String? = nil
    var confirmTitle: String = "OK"
    var destructive: Bool = false
    /// nil = only one button.
    var cancelTitle: String? = "Cancel"
    /// Optional third button (e.g. "Use automatic name").
    var secondaryTitle: String? = nil
}

/// Dim background + centered glass card with pill buttons (spring scale + fade).
struct ThemedPopupModifier: ViewModifier {
    @Binding var isPresented: Bool
    let content: ThemedPopupContent
    var text: Binding<String>? = nil
    var placeholder: String = ""
    let onConfirm: () -> Void
    var onSecondary: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil

    func body(content view: Content) -> some View {
        view.overlay {
            ZStack {
                if isPresented {
                    Theme.dim
                        .ignoresSafeArea()
                        .onTapGesture { onCancel?(); close() }
                        .transition(.opacity)
                    ThemedPopupCard(content: content, text: text, placeholder: placeholder,
                                    onConfirm: { onConfirm(); close() },
                                    onSecondary: onSecondary.map { (f: @escaping () -> Void) -> () -> Void in { f(); close() } },
                                    onCancel: { onCancel?(); close() })
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: isPresented)
        }
    }

    /// Runs after the action, so the action still sees what the popup was about
    /// (closing first cleared e.g. the chat to delete, and Delete did nothing).
    private func close() {
        isPresented = false
    }
}

struct ThemedPopupCard: View {
    let content: ThemedPopupContent
    let text: Binding<String>?
    let placeholder: String
    let onConfirm: () -> Void
    let onSecondary: (() -> Void)?
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(content.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.center)
                if let m = content.message {
                    Text(m)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let t = text {
                ThemedTextField(placeholder: placeholder, text: t)
            }
            if let secondary = content.secondaryTitle, let action = onSecondary {
                ThemedPillButton(title: secondary, style: .glass, action: action)
            }
            HStack(spacing: 10) {
                if let cancel = content.cancelTitle {
                    ThemedPillButton(title: cancel, style: .glass, action: onCancel)
                }
                ThemedPillButton(title: content.confirmTitle,
                                 style: content.destructive ? .destructive : .primary,
                                 action: onConfirm)
            }
        }
        .padding(20)
        .frame(maxWidth: 320)
        .modifier(ThemedGlass(radius: 26))
        .padding(.horizontal, 28)
    }
}

extension View {
    /// Small glass popup with Cancel / confirm (e.g. "Delete").
    func themedConfirm(isPresented: Binding<Bool>, title: String, message: String? = nil,
                       confirmTitle: String, destructive: Bool = true, cancelTitle: String = "Cancel",
                       onCancel: (() -> Void)? = nil, onConfirm: @escaping () -> Void) -> some View {
        modifier(ThemedPopupModifier(isPresented: isPresented,
                                     content: ThemedPopupContent(title: title, message: message, confirmTitle: confirmTitle,
                                                                 destructive: destructive, cancelTitle: cancelTitle),
                                     onConfirm: onConfirm, onCancel: onCancel))
    }

    /// Popup with a text field (rename, save preset…). Optional extra button.
    func themedPrompt(isPresented: Binding<Bool>, title: String, message: String? = nil, text: Binding<String>,
                      placeholder: String = "Name", confirmTitle: String = "Save",
                      secondaryTitle: String? = nil, onSecondary: (() -> Void)? = nil,
                      onCancel: (() -> Void)? = nil, onConfirm: @escaping () -> Void) -> some View {
        modifier(ThemedPopupModifier(isPresented: isPresented,
                                     content: ThemedPopupContent(title: title, message: message, confirmTitle: confirmTitle,
                                                                 destructive: false, cancelTitle: "Cancel",
                                                                 secondaryTitle: secondaryTitle),
                                     text: text, placeholder: placeholder,
                                     onConfirm: onConfirm, onSecondary: onSecondary, onCancel: onCancel))
    }

    /// Popup with a message and one OK button.
    func themedNotice(isPresented: Binding<Bool>, title: String, message: String?,
                      onDismiss: (() -> Void)? = nil) -> some View {
        modifier(ThemedPopupModifier(isPresented: isPresented,
                                     content: ThemedPopupContent(title: title, message: message, confirmTitle: "OK",
                                                                 destructive: false, cancelTitle: nil),
                                     onConfirm: { onDismiss?() }, onCancel: onDismiss))
    }
}

// MARK: - ThemedSheet

/// Bottom-sheet content: grabber, title + close button, then the content.
/// Present with `.sheet { ThemedSheet(...) { … } .themedSheetStyle() }`.
struct ThemedSheet<Content: View>: View {
    let title: String
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.25))
                .frame(width: 38, height: 5)
                .padding(.top, 8)
            ZStack {
                Text(title)
                    .font(Theme.title)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 56)
                HStack {
                    Spacer()
                    ThemedCloseButton(action: onClose)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 8)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct ThemedCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .overlay(Circle().stroke(Theme.border, lineWidth: 1))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Close")
    }
}

extension View {
    /// Glass bottom sheet (dark only, no system grabber: ThemedSheet draws its own).
    func themedSheetStyle(detents: Set<PresentationDetent> = [.medium, .large]) -> some View {
        self
            .presentationDetents(detents)
            .presentationDragIndicator(.hidden)
            .presentationBackground(.ultraThinMaterial)
            .presentationCornerRadius(Theme.radiusLarge + 4)
            .tint(Theme.accent)
            .preferredColorScheme(.dark)
    }
}

// MARK: - Controls

/// Pill button: primary (white, black text), gradient, glass or destructive.
struct ThemedPillButton: View {
    enum Style { case primary, gradient, glass, destructive }
    let title: String
    var systemImage: String? = nil
    var style: Style = .glass
    var height: CGFloat = 44
    let action: () -> Void

    private var foreground: Color {
        switch style {
        case .primary: return Color.black
        case .gradient: return Color.white
        case .glass: return Theme.textPrimary
        case .destructive: return Color.white
        }
    }

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            HStack(spacing: 6) {
                if let s = systemImage { Image(systemName: s).font(.system(size: 13, weight: .semibold)) }
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: height)
            .padding(.horizontal, 14)
            .background { ThemedPillBackground(style: style) }
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

struct ThemedPillBackground: View {
    let style: ThemedPillButton.Style

    var body: some View {
        switch style {
        case .primary:
            Capsule().fill(Color.white)
        case .gradient:
            Capsule().fill(Theme.accentGradient)
        case .glass:
            Capsule().fill(Color.white.opacity(0.10)).overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        case .destructive:
            Capsule().fill(Theme.danger.opacity(0.9))
        }
    }
}

/// Small selectable chip (gradient when selected).
struct ThemedChip: View {
    let title: String
    var systemImage: String? = nil
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            HStack(spacing: 4) {
                if let s = systemImage { Image(systemName: s).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(selected ? Color.white : Theme.textSecondary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background {
                if selected {
                    Capsule().fill(Theme.accentGradient).opacity(0.85)
                } else {
                    Capsule().fill(Color.white.opacity(0.08))
                }
            }
            .overlay(Capsule().stroke(Theme.border, lineWidth: selected ? 0 : 1))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Replacement for segmented pickers: glass track, gradient on the selected option.
struct ThemedSegmented<Value: Hashable>: View {
    let options: [(title: String, value: Value)]
    @Binding var selection: Value
    var width: CGFloat? = nil

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options.indices, id: \.self) { (i: Int) in
                ThemedSegmentButton(title: options[i].title, selected: options[i].value == selection) {
                    withAnimation(appSpring) { selection = options[i].value }
                }
            }
        }
        .padding(3)
        .frame(width: width)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}

struct ThemedSegmentButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(selected ? Color.white : Theme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background {
                    if selected { Capsule().fill(Theme.accentGradient).opacity(0.85) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Label + switch (violet tint, never system blue).
struct ThemedToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.body).foregroundStyle(Theme.textPrimary)
                if let s = subtitle {
                    Text(s).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(Theme.accent)
        }
        .frame(minHeight: 44)
    }
}

/// Glass text field.
struct ThemedTextField: View {
    let placeholder: String
    @Binding var text: String
    var multiline: Bool = false

    var body: some View {
        Group {
            if multiline {
                TextField(placeholder, text: $text, axis: .vertical)
                    .lineLimit(3...8)
            } else {
                TextField(placeholder, text: $text)
            }
        }
        .font(.system(size: 15))
        .foregroundStyle(Theme.textPrimary)
        .tint(Theme.accent)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.border, lineWidth: 1))
        .keyboardDoneBar()
    }
}

/// − value + stepper.
struct ThemedStepper: View {
    let value: Int
    let range: ClosedRange<Int>
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            StepperHalf(systemImage: "minus", enabled: value > range.lowerBound) { onChange(value - 1) }
            Text("\(value)")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
                .frame(minWidth: 34)
            StepperHalf(systemImage: "plus", enabled: value < range.upperBound) { onChange(value + 1) }
        }
        .frame(height: 32)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}

// MARK: - Popup center (for popups opened from small, nested views)

/// Shows themed popups on top of whichever screen or sheet is in front. Every screen
/// root and sheet root has `.themedPopupHost()`; only the front-most host draws it.
@MainActor
final class PopupCenter: ObservableObject {
    static let shared = PopupCenter()

    struct Request: Identifiable {
        let id = UUID()
        var content: ThemedPopupContent
        var hasText: Bool
        var placeholder: String
        var onConfirm: (String) -> Void
        var onSecondary: (() -> Void)?
        var onCancel: (() -> Void)? = nil
    }

    @Published var request: Request?
    @Published var text: String = ""
    @Published private(set) var hosts: [UUID] = []

    private init() {}

    func confirm(_ title: String, message: String? = nil, confirmTitle: String, destructive: Bool = true,
                 onConfirm: @escaping () -> Void) {
        request = Request(content: ThemedPopupContent(title: title, message: message, confirmTitle: confirmTitle,
                                                      destructive: destructive, cancelTitle: "Cancel"),
                          hasText: false, placeholder: "", onConfirm: { (_: String) in onConfirm() }, onSecondary: nil)
    }

    func prompt(_ title: String, message: String? = nil, text initial: String, placeholder: String = "Name",
                confirmTitle: String = "Save", secondaryTitle: String? = nil, onSecondary: (() -> Void)? = nil,
                onConfirm: @escaping (String) -> Void) {
        text = initial
        request = Request(content: ThemedPopupContent(title: title, message: message, confirmTitle: confirmTitle,
                                                      destructive: false, cancelTitle: "Cancel",
                                                      secondaryTitle: secondaryTitle),
                          hasText: true, placeholder: placeholder, onConfirm: onConfirm, onSecondary: onSecondary)
    }

    /// Two choices with custom titles and actions for both (e.g. "Finish" / "Discard").
    func choice(_ title: String, message: String?, confirmTitle: String, cancelTitle: String,
                destructive: Bool = false, onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void) {
        request = Request(content: ThemedPopupContent(title: title, message: message, confirmTitle: confirmTitle,
                                                      destructive: destructive, cancelTitle: cancelTitle),
                          hasText: false, placeholder: "", onConfirm: { (_: String) in onConfirm() },
                          onSecondary: nil, onCancel: onCancel)
    }

    /// Three choices (e.g. "Use My PC" / "Edit address" / "Use iPhone").
    func choice3(_ title: String, message: String?, confirmTitle: String, secondaryTitle: String, cancelTitle: String,
                 onConfirm: @escaping () -> Void, onSecondary: @escaping () -> Void, onCancel: @escaping () -> Void) {
        request = Request(content: ThemedPopupContent(title: title, message: message, confirmTitle: confirmTitle,
                                                      destructive: false, cancelTitle: cancelTitle,
                                                      secondaryTitle: secondaryTitle),
                          hasText: false, placeholder: "", onConfirm: { (_: String) in onConfirm() },
                          onSecondary: onSecondary, onCancel: onCancel)
    }

    func notice(_ title: String, message: String?, onDismiss: (() -> Void)? = nil) {
        if let d = onDismiss {
            request = Request(content: ThemedPopupContent(title: title, message: message, confirmTitle: "OK",
                                                          destructive: false, cancelTitle: nil),
                              hasText: false, placeholder: "", onConfirm: { (_: String) in d() },
                              onSecondary: nil, onCancel: d)
            return
        }
        noticeOnly(title, message: message)
    }

    private func noticeOnly(_ title: String, message: String?) {
        request = Request(content: ThemedPopupContent(title: title, message: message, confirmTitle: "OK",
                                                      destructive: false, cancelTitle: nil),
                          hasText: false, placeholder: "", onConfirm: { (_: String) in }, onSecondary: nil)
    }

    func register(_ id: UUID) {
        hosts.removeAll { $0 == id }
        hosts.append(id)
    }

    func unregister(_ id: UUID) {
        hosts.removeAll { $0 == id }
    }
}

/// Draws PopupCenter's popup when this is the front-most host.
struct ThemedPopupHost: ViewModifier {
    @ObservedObject private var center: PopupCenter = PopupCenter.shared
    @State private var hostID = UUID()

    private var isFront: Bool { center.hosts.last == hostID }

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    if isFront, let request = center.request {
                        Theme.dim
                            .ignoresSafeArea()
                            .onTapGesture { cancel(request) }
                            .transition(.opacity)
                        ThemedPopupCard(content: request.content,
                                        text: request.hasText ? $center.text : nil,
                                        placeholder: request.placeholder,
                                        onConfirm: { finish(request) },
                                        onSecondary: request.onSecondary.map { (f: @escaping () -> Void) -> () -> Void in
                                            { center.request = nil; f() }
                                        },
                                        onCancel: { cancel(request) })
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.82), value: center.request?.id)
            }
            .onAppear { center.register(hostID) }
            .onDisappear { center.unregister(hostID) }
    }

    private func cancel(_ request: PopupCenter.Request) {
        center.request = nil
        request.onCancel?()
    }

    private func finish(_ request: PopupCenter.Request) {
        let value = center.text
        center.request = nil
        request.onConfirm(value)
    }
}

extension View {
    /// Put on every screen root and sheet root (see PopupCenter).
    func themedPopupHost() -> some View {
        modifier(ThemedPopupHost())
    }
}

/// A small grey note inside a menu (wraps to several lines).
struct ThemedMenuNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Keyboard

enum KeyboardHider {
    static func hide() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// A keyboard-down button above the keyboard (keyboard toolbar), on every text field.
struct KeyboardDoneBar: ViewModifier {
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button {
                    KeyboardHider.hide()
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .foregroundStyle(Theme.textPrimary)
                }
                .accessibilityLabel("Hide keyboard")
            }
        }
    }
}

extension View {
    func keyboardDoneBar() -> some View { modifier(KeyboardDoneBar()) }

    /// Tapping an empty area hides the keyboard (buttons and fields still get their taps).
    func hidesKeyboardOnTap() -> some View {
        contentShape(Rectangle()).onTapGesture { KeyboardHider.hide() }
    }
}
