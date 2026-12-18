import SwiftUI
import os

/// "Image models | Chat models" at the top of the Models screen.
struct ModelsTabSwitcher: View {
    @Binding var showChat: Bool

    var body: some View {
        HStack(spacing: 3) {
            SettingsModeButton(title: "Image models", selected: !showChat) { pick(false) }
            SettingsModeButton(title: "Chat models", selected: showChat) { pick(true) }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().stroke(SettingsStyle.border, lineWidth: 1))
    }

    private func pick(_ chat: Bool) {
        guard chat != showChat else { return }
        Haptics.light()
        withAnimation(appSpring) { showChat = chat }
    }
}

/// Chat models: the built-in download, installed models, and Hugging Face import.
struct ChatModelsList: View {
    @EnvironmentObject private var store: ChatModelStore
    @ObservedObject private var downloads: DownloadManager = DownloadManager.shared
    @State private var openGroups: Set<String> = []
    @State private var infoChat: InstalledChatModel?

    /// Downloads of other repos (from "Add from link") that aren't finished.
    private var otherDownloads: [String] {
        let builtIn = Set(BuiltInChatModel.all.map { $0.repo })
        let fromJobs: [String] = downloads.progress.keys.compactMap { (k: String) -> String? in
            k.hasPrefix("chat:") ? String(k.dropFirst("chat:".count)) : nil
        }
        let all: Set<String> = Set(Array(store.states.keys) + fromJobs)
        return all.filter { (k: String) -> Bool in !builtIn.contains(k) && !store.isInstalled(k) }.sorted()
    }

    var body: some View {
        List {
            Section {
                ModelsGroupHeader(title: "On Cloud GPU", icon: PCChat.shared.icon, count: PCChat.shared.models.count,
                                  selected: PCChat.shared.effectiveModel, open: openGroups.contains("cloud"),
                                  onTap: { toggleGroup("cloud") })
                    .modifier(CardListRow())
                if openGroups.contains("cloud") { PCChatModelsSection(asRows: true) }
            }
            Section {
                ModelsGroupHeader(title: "On this iPhone", icon: "iphone", count: store.installed.count,
                                  selected: store.activeModel?.name, open: openGroups.contains("phone"),
                                  onTap: { toggleGroup("phone") })
                    .modifier(CardListRow())
                if openGroups.contains("phone") { phoneRows }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .onAppear { store.refresh() }
        .sheet(item: $infoChat) { (m: InstalledChatModel) in
            ChatModelInfoSheet(model: m, onClose: { infoChat = nil })
                .environmentObject(store)
                .themedSheetStyle(detents: [.medium, .large])
        }
    }

    private func toggleGroup(_ id: String) {
        if openGroups.contains(id) { openGroups.remove(id) } else { openGroups.insert(id) }
    }

    @ViewBuilder
    private var phoneRows: some View {
        ForEach(store.installed) { (m: InstalledChatModel) in
            CompactItemRow(title: m.name,
                           tags: Array(InstalledChatModelCard.badges(for: m).map { $0.text }.prefix(3)),
                           selected: store.activeModel?.repo == m.repo, onInfo: { infoChat = m })
                .modifier(CardListRow())
                .onTapGesture { withAnimation(appSpring) { store.selectedRepo = m.repo } }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        withAnimation { store.delete(m) }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
        }
        ForEach(BuiltInChatModel.all.filter { (b: BuiltInChatModel) -> Bool in !store.isInstalled(b.repo) }) { (b: BuiltInChatModel) in
            ChatDownloadCard(title: b.title, repo: b.repo, detail: b.detail, note: b.note,
                             large: b.approxGB * 1e9 > Double(chatModelWarningBytes))
                .modifier(CardListRow())
        }
        ForEach(otherDownloads, id: \.self) { (repo: String) in
            ChatDownloadCard(title: repo.split(separator: "/").last.map(String.init) ?? repo,
                             repo: repo, detail: "from Hugging Face")
                .modifier(CardListRow())
        }
        GroupNote(text: "Runs fully on this iPhone with MLX. The chat model and an image model are never loaded at the same time. Swipe left to delete.")
    }
}

/// Details of an installed chat model (the full card).
struct ChatModelInfoSheet: View {
    let model: InstalledChatModel
    let onClose: () -> Void
    @EnvironmentObject private var store: ChatModelStore

    var body: some View {
        ThemedSheet(title: model.name, onClose: onClose) {
            ScrollView {
                InstalledChatModelCard(model: model, selected: store.activeModel?.repo == model.repo)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
            }
        }
    }
}

/// An installed chat model: name + radio, then pills.
struct InstalledChatModelCard: View {
    let model: InstalledChatModel
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ModelCardTitleRow(title: model.name, selected: selected)
            ModelBadgeRow(badges: InstalledChatModelCard.badges(for: model))
            if model.isLarge { ChatSizeWarning() }
            ChatMemoryNote(model: model)
            ChatUnsupportedNote(repo: model.repo)
            Text(model.repo)
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .modifier(CardChrome(selected: selected))
    }

    static func badges(for model: InstalledChatModel) -> [BadgeItem] {
        var items: [BadgeItem] = [BadgeItem(text: "Chat", color: Theme.accent),
                                  BadgeItem(text: "MLX", color: nil)]
        let lower = model.repo.lowercased()
        if model.hasVision { items.append(BadgeItem(text: "Vision", color: Color(red: 0.35, green: 0.85, blue: 0.75))) }
        if lower.contains("4bit") { items.append(BadgeItem(text: "4-bit", color: nil)) }
        if lower.contains("8bit") { items.append(BadgeItem(text: "8-bit", color: nil)) }
        items.append(BadgeItem(text: AppPaths.formatBytes(model.sizeBytes), color: nil))
        return items
    }
}

/// A chat model that isn't installed: Download / progress + Cancel / error + Retry.
struct ChatDownloadCard: View {
    let title: String
    let repo: String
    let detail: String
    var note: String? = nil
    var large: Bool = false
    @EnvironmentObject private var store: ChatModelStore
    @ObservedObject private var downloads: DownloadManager = DownloadManager.shared

    private var job: DownloadProgress? { downloads.progress[ChatModelStore.jobID(repo)] }

    private var state: ChatModelStore.DownloadState? { store.states[repo] }

    private var badges: [BadgeItem] {
        var items: [BadgeItem] = [BadgeItem(text: "Chat", color: Theme.accent),
                                  BadgeItem(text: "MLX", color: nil),
                                  BadgeItem(text: detail, color: nil)]
        if let n = note { items.append(BadgeItem(text: n, color: Color(red: 1.0, green: 0.8, blue: 0.3))) }
        return items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                Spacer(minLength: 6)
                trailing
            }
            ModelBadgeRow(badges: badges)
            if large || (store.remoteSizes[repo] ?? 0) > chatModelWarningBytes { ChatSizeWarning() }
            if let p = job {
                DownloadProgressLine(progress: p)
            } else {
                ChatDownloadStatus(state: state, repo: repo) { store.dismissError(repo) }
            }
        }
        .modifier(CardChrome(selected: false))
        .onAppear { store.fetchSize(repo) }
    }

    @ViewBuilder
    private var trailing: some View {
        if job != nil {
            DownloadButtons(progress: job, onDownload: { store.download(repo) },
                            onPause: { downloads.pause(ChatModelStore.jobID(repo)) },
                            onResume: { downloads.resume(ChatModelStore.jobID(repo)) },
                            onCancel: { store.cancel(repo) })
        } else {
            stateButton
        }
    }

    @ViewBuilder
    private var stateButton: some View {
        switch state {
        case .downloading?:
            SmallPillButton(title: "Cancel", systemImage: "xmark", filled: false) { store.cancel(repo) }
        case .failed?:
            SmallPillButton(title: "Retry", systemImage: "arrow.clockwise", filled: true) { store.download(repo) }
        case nil:
            SmallPillButton(title: "Download", systemImage: "arrow.down.circle", filled: true) { store.download(repo) }
        }
    }
}

struct ChatDownloadStatus: View {
    let state: ChatModelStore.DownloadState?
    let repo: String
    let onDismiss: () -> Void
    @EnvironmentObject private var store: ChatModelStore

    private var sizeText: String {
        guard let total = store.remoteSizes[repo] else { return "checking size…" }
        return "Total \(DownloadProgress.size(total, unitOf: total))"
    }

    var body: some View {
        switch state {
        case .downloading(let fraction)?:
            HStack(spacing: 8) {
                ProgressView(value: fraction).tint(Theme.accent)
                Text(fraction > 0 ? "\(Int((fraction * 100).rounded()))%" : "Starting…")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
        case .failed(let message)?:
            VStack(alignment: .leading, spacing: 3) {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Dismiss", action: onDismiss)
                    .font(.system(size: 11, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textSecondary)
            }
        case nil:
            Text("\(sizeText) · \(repo) · works offline after the download")
                .font(.system(size: 11))
                .foregroundStyle(Color.secondary)
                .lineLimit(2)
        }
    }
}

/// Shown for chat models over 5 GB.
struct ChatSizeWarning: View {
    var body: some View {
        Label("Over 5 GB: may crash on iPhone", systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color(red: 1.0, green: 0.75, blue: 0.3))
    }
}

/// "Needs about 4.0 GB free · 2.1 GB free now" when there isn't enough memory right now.

/// "Import from Files": a folder or .zip with an MLX chat model.
struct FilesImportCard: View {
    @EnvironmentObject private var store: ChatModelStore
    @State private var picking = false

    private var importLine: String {
        if let p = store.importProgressText { return p }
        if let n = store.importingName { return "Importing \(n)…" }
        return "Select all the model's files (config.json, tokenizer files, every .safetensors part), or a folder / .zip."
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 18))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("Import from Files")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(importLine)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if store.importingName != nil {
                ProgressView().tint(Theme.accent)
            } else {
                SmallPillButton(title: "Choose", systemImage: "folder", filled: true) { picking = true }
            }
        }
        .modifier(CardChrome(selected: false))
        // Any files (multi-select: .safetensors parts, .json, tokenizer.model, .jinja, .txt), a folder or a .zip.
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item, .folder, .zip], allowsMultipleSelection: true) {
            (result: Result<[URL], Error>) in
            if case .success(let urls) = result, !urls.isEmpty { store.importModel(from: urls) }
        }
    }
}

/// "Needs about 4.4 GB free · 3.2 GB free now" with a "Free up memory" button.
struct ChatMemoryNote: View {
    let model: InstalledChatModel
    @EnvironmentObject private var generator: GenerationController
    @State private var available: Double = Double(os_proc_available_memory())
    @State private var freeing = false

    private var needed: Double { ChatEngine.memoryNeeded(for: model) }

    var body: some View {
        if available > 0 && available < needed {
            HStack(alignment: .center, spacing: 8) {
                Label("Needs about \(ChatEngine.formatGB(needed)) free · \(ChatEngine.formatGB(available)) free now.",
                      systemImage: "memorychip")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(red: 1.0, green: 0.75, blue: 0.3))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if freeing {
                    ProgressView().tint(Theme.accent)
                } else {
                    SmallPillButton(title: "Free up memory", systemImage: "arrow.down.right.and.arrow.up.left",
                                    filled: false) { freeUp() }
                }
            }
        }
    }

    /// Unloads every model (image + chat) and clears caches, then measures again.
    private func freeUp() {
        freeing = true
        Task {
            if ChatController.shared.isReplying { ChatController.shared.stop() }
            ChatEngine.shared.unload()
            _ = await generator.freeImageModelForChat()
            ThumbnailCache.shared.clear()
            URLCache.shared.removeAllCachedResponses()
            try? await Task.sleep(nanoseconds: 500_000_000)
            available = Double(os_proc_available_memory())
            freeing = false
            Haptics.light()
        }
    }
}

/// Shown when the model failed the quick test.
struct ChatUnsupportedNote: View {
    let repo: String
    @EnvironmentObject private var store: ChatModelStore

    var body: some View {
        if store.isUnsupported(repo) {
            HStack(spacing: 8) {
                Label("This model type isn't supported yet", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.danger)
                Spacer(minLength: 4)
                SmallPillButton(title: "Test again", systemImage: "arrow.clockwise", filled: false) {
                    store.clearUnsupported(repo)
                    store.selectedRepo = repo
                }
            }
        }
    }
}
