import SwiftUI

/// Top of Models (both tabs): paste a Hugging Face or Civitai link or name, then Add.
struct AddFromLinkCard: View {
    @ObservedObject private var store: LinkImportStore = LinkImportStore.shared
    @EnvironmentObject private var app: AppState
    @State private var text: String = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.accentGradient)
                Text("Add from link")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                LinkTextField(text: $text) { submit() }
                if store.checking {
                    LinkCheckingButton { store.stopChecking() }
                } else {
                    SmallPillButton(title: "Add", systemImage: "plus", filled: !trimmed.isEmpty) { submit() }
                        .disabled(trimmed.isEmpty)
                }
            }
            Text(store.checking ? store.checkingText
                 : "Checkpoints, LoRAs, upscalers, chat and editing models are detected automatically. Nothing downloads until you confirm.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(CardChrome(selected: false))
        .sheet(item: $store.plan) { (p: LinkPlan) in
            LinkConfirmSheet(plan: p) { (selected: String?, bits: Int) in
                let kind = store.confirm(p, selected: selected, bits: bits)
                text = ""
                showTab(for: kind)
            }
            .appSheetStyle(detents: [.medium, .large])
        }
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        hideKeyboard()
        store.add(trimmed)
    }

    private func showTab(for kind: LinkKind) {
        let chat: Bool
        if case .chat = kind { chat = true } else { chat = false }
        if case .unsupported = kind { return }
        if app.modelsShowChat != chat {
            withAnimation(appSpring) { app.modelsShowChat = chat }
        }
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

struct LinkTextField: View {
    @Binding var text: String
    let onSubmit: () -> Void

    var body: some View {
        TextField("", text: $text, prompt: Text("Paste a Hugging Face or Civitai link or name").foregroundColor(Theme.textTertiary))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .keyboardType(.URL)
            .submitLabel(.go)
            .onSubmit(onSubmit)
            .font(.system(size: 14))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}

/// Spinner while checking; tap to stop.
struct LinkCheckingButton: View {
    let onStop: () -> Void

    var body: some View {
        Button(action: onStop) {
            ZStack {
                ProgressView().controlSize(.small).tint(Theme.accent)
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.white)
            }
            .frame(width: 36, height: 36)
            .background(Circle().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop checking")
    }
}

// MARK: Confirm card

/// What was found, the real size, warnings, the file choice; nothing downloads before
/// "Download".
struct LinkConfirmSheet: View {
    let plan: LinkPlan
    let onConfirm: (String?, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String? = nil
    @State private var bits: Int = SDXLConverter.chosenBits()

    private var current: LinkPlan {
        var p = plan
        if let s = selected { p.selected = s }
        return p
    }

    var body: some View {
        ThemedSheet(title: "Add from link", onClose: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LinkPlanHeader(plan: current, bits: bits)
                    if current.effectiveKind == .sdxl {
                        LinkBitsPicker(bits: $bits)
                    }
                    LinkWarningsList(lines: LinkEstimate.warnings(current, bits: bits))
                    if !plan.multiFile && plan.files.count > 1 {
                        SettingsSectionTitle(text: "File")
                        LinkFileList(files: plan.files, selected: current.selectedFile?.path) { (path: String) in
                            withAnimation(appSpring) { selected = path }
                        }
                    }
                    if plan.multiFile {
                        LinkFilesSummary(files: plan.files)
                    }
                    if !plan.triggerWords.isEmpty {
                        LinkTriggerWords(words: plan.triggerWords)
                    }
                    LinkConfirmButtons(size: current.downloadBytes, onDownload: {
                        onConfirm(selected ?? plan.selected, bits)
                        dismiss()
                    }, onCancel: { dismiss() })
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .onAppear { selected = plan.selected }
    }
}

struct LinkPlanHeader: View {
    let plan: LinkPlan
    let bits: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(plan.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
            Text(LinkEstimate.summary(plan, bits: bits))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right").font(.system(size: 10, weight: .semibold))
                Text("Goes to \(plan.effectiveKind.section) · \(plan.source.display)")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// SDXL conversion size: 8-bit (best) or 4-bit (smaller). Same setting as Models.
struct LinkBitsPicker: View {
    @Binding var bits: Int

    var body: some View {
        ThemedSegmented(options: [(title: "8-bit · best", value: 8), (title: "4-bit · smaller", value: 4)],
                        selection: $bits)
    }
}

struct LinkWarningsList: View {
    let lines: [String]

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lines, id: \.self) { (line: String) in
                    LinkWarningRow(text: line)
                }
            }
        }
    }
}

struct LinkWarningRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.32))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(red: 1.0, green: 0.78, blue: 0.32).opacity(0.10)))
    }
}

/// Several possible files: name, size, kind; the best one for iPhone is preselected.
struct LinkFileList: View {
    let files: [LinkFile]
    let selected: String?
    let onPick: (String) -> Void

    var body: some View {
        VStack(spacing: 6) {
            ForEach(files) { (f: LinkFile) in
                LinkFileRow(file: f, selected: f.path == selected) { onPick(f.path) }
            }
        }
    }
}

struct LinkFileRow: View {
    let file: LinkFile
    let selected: Bool
    let onTap: () -> Void

    private var detail: String {
        var parts: [String] = []
        if file.size > 0 { parts.append(LinkEstimate.gb(file.size)) }
        if let k = file.kind { parts.append(k.title) }
        if !file.note.isEmpty { parts.append(file.note) }
        if file.vPred { parts.append("v-pred") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                LinkRadio(on: selected)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(selected ? 0.08 : 0.03)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(selected ? 0.3 : 0.1), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct LinkRadio: View {
    let on: Bool

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.3), lineWidth: 1.5).frame(width: 20, height: 20)
            if on {
                Circle().fill(Theme.accentGradient).frame(width: 20, height: 20)
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.white)
            }
        }
    }
}

/// Chat model / Inpaint Pro: "7 files · 2.4 GB".
struct LinkFilesSummary: View {
    let files: [LinkFile]

    var body: some View {
        let total: Int64 = files.reduce(0) { $0 + $1.size }
        Text("\(files.count) file\(files.count == 1 ? "" : "s") · \(LinkEstimate.gb(total)) (only what the app needs)")
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
    }
}

struct LinkTriggerWords: View {
    let words: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSectionTitle(text: "Trigger words")
            Text(words.joined(separator: ", "))
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct LinkConfirmButtons: View {
    let size: Int64
    let onDownload: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            ThemedPillButton(title: size > 0 ? "Download · \(LinkEstimate.gb(size))" : "Download",
                             systemImage: "arrow.down.circle", style: .gradient, action: onDownload)
            ThemedPillButton(title: "Cancel", style: .glass, height: 40, action: onCancel)
        }
        .padding(.top, 6)
    }
}

// MARK: Running downloads

/// A link download in Image models: size · MB/s · time left, pause / resume / cancel, then
/// "Converting… 40%".
struct LinkDownloadCard: View {
    let id: String
    @ObservedObject private var downloads: DownloadManager = DownloadManager.shared
    @ObservedObject private var store: LinkImportStore = LinkImportStore.shared

    private var info: LinkJobInfo? { store.infos[id] }

    private var badges: [BadgeItem] {
        var items: [BadgeItem] = [BadgeItem(text: info?.kindTitle ?? "Model", color: Theme.accent)]
        if let b = info?.baseModel, !b.isEmpty { items.append(BadgeItem(text: b, color: nil)) }
        return items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                Text(info?.title ?? "Download")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                Spacer(minLength: 6)
                DownloadButtons(progress: downloads.progress[id], onDownload: { store.resume(id) },
                                onPause: { store.pause(id) }, onResume: { store.resume(id) },
                                onCancel: { store.cancel(id) })
            }
            ModelBadgeRow(badges: badges)
            if let p = downloads.progress[id] {
                if p.finishing {
                    LinkConvertingLine()
                } else {
                    DownloadProgressLine(progress: p)
                }
            }
        }
        .modifier(CardChrome(selected: false))
    }
}

/// "Converting… 40%" while the downloaded file is imported.
struct LinkConvertingLine: View {
    @EnvironmentObject private var models: ModelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let f = models.importProgress {
                ProgressView(value: f).tint(Theme.accent)
                Text("Converting… \(Int((f * 100).rounded()))%")
            } else {
                ProgressView().tint(Theme.accent)
                Text(models.isImporting ? "Adding…" : "Preparing…")
            }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Theme.textSecondary)
    }
}

/// The "Add from link" card + running link downloads (Image models tab).
struct LinkImportSection: View {
    @ObservedObject private var downloads: DownloadManager = DownloadManager.shared

    private var ids: [String] { LinkImportStore.shared.jobIDs(in: downloads.progress) }

    var body: some View {
        Section {
            AddFromLinkCard()
                .modifier(CardListRow())
            ForEach(ids, id: \.self) { (id: String) in
                LinkDownloadCard(id: id)
                    .modifier(CardListRow())
            }
        }
    }
}

// MARK: Settings › Models

/// Hugging Face token and Civitai API key (saved in the Keychain).
struct ModelAccountsContent: View {
    var body: some View {
        TokenRow(title: "Hugging Face token", placeholder: "hf_…", key: LinkAuth.hfKey,
                 note: "For gated or private models. Create a Read token at huggingface.co › Settings › Access Tokens, and accept the model's license on its page.")
        SettingsHairline()
        TokenRow(title: "Civitai API key", placeholder: "API key", key: LinkAuth.civitaiKey,
                 note: "For Civitai downloads that need login. Create one at civitai.com › Account settings › API keys.")
    }
}

struct TokenRow: View {
    let title: String
    let placeholder: String
    let key: String
    let note: String
    @State private var text: String = ""
    @State private var saved: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title).font(Theme.body).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 6)
                if saved { TokenSavedTag() }
            }
            HStack(spacing: 8) {
                SecureField("", text: $text, prompt: Text(saved ? "Saved · paste a new one to replace" : placeholder)
                    .foregroundColor(Theme.textTertiary))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    SmallPillButton(title: "Save", systemImage: "checkmark", filled: true) { save() }
                } else if saved {
                    SmallPillButton(title: "Remove", systemImage: "trash", filled: false) { remove() }
                }
            }
            SettingsNote(text: note)
        }
        .padding(.top, 8)
        .onAppear { saved = Keychain.get(key) != nil }
    }

    private func save() {
        Keychain.set(key, text)
        text = ""
        saved = Keychain.get(key) != nil
        Haptics.light()
    }

    private func remove() {
        Keychain.set(key, nil)
        saved = false
        Haptics.light()
    }
}

struct TokenSavedTag: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 12, weight: .semibold))
            Text("Saved").font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(Theme.accentGradient)
    }
}
