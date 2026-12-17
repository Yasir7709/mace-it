import SwiftUI
import UniformTypeIdentifiers

// MARK: - Settings › Advanced › app fix (creator only)

/// Unlocked with the code until the app is closed (never saved).
enum RulesLock {
    static var unlocked = false
    static let code = "4488"
}

/// The " app fix" row (lock icon) right under About.
struct AppFixRow: View {
    @State private var open = false

    var body: some View {
        Button(action: { Haptics.light(); open = true }) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill").font(.system(size: 15)).foregroundStyle(Theme.textSecondary)
                Text(" app fix").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, SettingsStyle.cardPadding)
            .frame(minHeight: 52)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(SettingsCardChrome())
        }
        .buttonStyle(PressableStyle())
        .sheet(isPresented: $open) {
            AppFixSheet(onClose: { open = false })
                .themedSheetStyle(detents: [.large])
        }
    }
}

/// The code first, then the rules editor.
struct AppFixSheet: View {
    let onClose: () -> Void
    @State private var unlocked: Bool = RulesLock.unlocked

    var body: some View {
        ThemedSheet(title: "App fix", onClose: onClose) {
            if unlocked {
                RulesEditor()
            } else {
                RulesCodeEntry { withAnimation(appSpring) { RulesLock.unlocked = true; unlocked = true } }
            }
        }
    }
}

/// 4-digit code on the number pad; a wrong code shakes the field and clears it.
struct RulesCodeEntry: View {
    let onUnlock: () -> Void
    @State private var code: String = ""
    @State private var shakes: CGFloat = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 28)).foregroundStyle(Theme.accentGradient)
            Text("Enter the 4-digit code").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            TextField("••••", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .multilineTextAlignment(.center)
                .font(.system(size: 28, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
                .tint(Theme.accent)
                .frame(width: 160, height: 56)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
                .modifier(ShakeEffect(shakes: shakes))
                .focused($focused)
                .onChange(of: code) { (_: String, v: String) in check(v) }
        }
        .padding(.top, 40)
        .frame(maxWidth: .infinity)
        .onAppear { focused = true }
    }

    private func check(_ v: String) {
        let digits = String(v.filter { $0.isNumber }.prefix(4))
        if digits != v { code = digits; return }
        guard digits.count == 4 else { return }
        if digits == RulesLock.code {
            Haptics.light()
            onUnlock()
        } else {
            withAnimation(.linear(duration: 0.4)) { shakes += 1 }
            code = ""
        }
    }
}

struct ShakeEffect: GeometryEffect {
    var shakes: CGFloat
    var animatableData: CGFloat {
        get { shakes }
        set { shakes = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(shakes * .pi * 6), y: 0))
    }
}

// MARK: Editor

struct RulesEditor: View {
    @State private var search: String = ""
    @State private var version: Int = 0
    @State private var confirmResetAll = false
    @State private var importing = false
    @State private var preview: [(id: String, title: String, value: String)]? = nil
    @State private var importData: Data? = nil

    /// Open sections (all open while searching).
    @State private var open: Set<String> = []

    private var query: String { search.trimmingCharacters(in: .whitespaces).lowercased() }

    private func items(_ s: RuleItem.Section) -> [RuleItem] {
        let q: String = query
        return RulesStore.shared.items.filter { (r: RuleItem) -> Bool in
            r.section == s && (q.isEmpty || r.title.lowercased().contains(q) || r.explanation.lowercased().contains(q)
                               || r.id.lowercased().contains(q) || RulesStore.shared.editedText(r.id).lowercased().contains(q))
        }
    }

    private func toggle(_ s: RuleItem.Section) {
        if open.contains(s.rawValue) { open.remove(s.rawValue) } else { open.insert(s.rawValue) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                DevPreviewCard()
                ThemedTextField(placeholder: "Search everything (names, values, words)", text: $search)
                ForEach(RuleItem.Section.allCases, id: \.self) { (s: RuleItem.Section) in
                    RulesSectionSlot(section: s, items: items(s), expanded: !query.isEmpty || open.contains(s.rawValue),
                                     version: version, onToggle: { toggle(s) }, onChange: { version += 1 })
                }
                if let p = preview {
                    RulesImportPreview(changes: p, onApply: applyImport, onCancel: { preview = nil; importData = nil })
                }
                RulesEditorButtons(onResetAll: { confirmResetAll = true }, onImport: { importing = true })
                Text("Edits are saved on this phone and used at once. An empty value uses the original.")
                    .font(Theme.caption).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
            .id(version)
        }
        .scrollDismissesKeyboard(.interactively)
        .themedConfirm(isPresented: $confirmResetAll, title: "Reset all rules?",
                       message: "Every edited rule goes back to the original.", confirmTitle: "Reset all") {
            RulesStore.shared.resetAll()
            version += 1
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { (result: Result<URL, Error>) in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return }
            importData = data
            preview = RulesStore.shared.importPreview(data) ?? []
        }
    }

    private func applyImport() {
        if let d = importData { RulesStore.shared.applyImport(d) }
        preview = nil
        importData = nil
        version += 1
        Haptics.light()
    }
}

/// Title, one plain line, the text box, the "edited" dot and Reset to original.
struct RuleItemCard: View {
    let item: RuleItem
    let version: Int
    let onChange: () -> Void
    @State private var text: String = ""
    @State private var loaded = false

    private var edited: Bool { RulesStore.shared.isEdited(item.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(item.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                if edited {
                    Circle().fill(Theme.accentGradient).frame(width: 8, height: 8)
                    Text("edited").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 4)
                if edited {
                    Button(action: reset) {
                        Text("Reset to original").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(Capsule().fill(.ultraThinMaterial))
                            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            Text(item.explanation).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            ThemedTextField(placeholder: item.defaultText.isEmpty ? "(empty)" : "Original value", text: $text, multiline: true,
                            maxLines: item.defaultText.count > 400 ? 24 : 8)
                .onChange(of: text) { (_: String, v: String) in
                    guard loaded else { return }
                    RulesStore.shared.set(item.id, v)
                }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
        .onAppear {
            text = RulesStore.shared.editedText(item.id)
            DispatchQueue.main.async { loaded = true }
        }
    }

    private func reset() {
        Haptics.light()
        loaded = false
        RulesStore.shared.set(item.id, nil)
        text = item.defaultText
        DispatchQueue.main.async { loaded = true }
        onChange()
    }
}

/// Reset all / Export (JSON, share) / Import (JSON, with a preview first).
struct RulesEditorButtons: View {
    let onResetAll: () -> Void
    let onImport: () -> Void

    private var exportURL: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("maceit-rules.json")
        try? RulesStore.shared.exportJSON().write(to: url, options: .atomic)
        return url
    }

    var body: some View {
        VStack(spacing: 8) {
            ThemedPillButton(title: "Reset all to original", systemImage: "arrow.counterclockwise", style: .glass, height: 40, action: onResetAll)
            ShareLink(item: exportURL) {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.up")
                    Text("Export rules (JSON)")
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(Capsule().fill(.ultraThinMaterial))
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            }
            ThemedPillButton(title: "Import rules (JSON)", systemImage: "square.and.arrow.down", style: .glass, height: 40, action: onImport)
        }
        .padding(.top, 8)
    }
}

/// What an import would change, then Apply / Cancel.
struct RulesImportPreview: View {
    let changes: [(id: String, title: String, value: String)]
    let onApply: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(changes.isEmpty ? "The file changes nothing." : "Import changes \(changes.count) rule" + (changes.count == 1 ? "" : "s") + ":")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            ForEach(changes, id: \.id) { (c: (id: String, title: String, value: String)) in
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                    Text(c.value).font(.system(size: 12)).foregroundStyle(Theme.textTertiary).lineLimit(3)
                }
            }
            HStack(spacing: 8) {
                ThemedPillButton(title: "Cancel", style: .glass, height: 38, action: onCancel)
                if !changes.isEmpty {
                    ThemedPillButton(title: "Apply", systemImage: "checkmark", style: .glass, height: 38, action: onApply)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }
}
