import SwiftUI
import UniformTypeIdentifiers

// MARK: Settings › Engine

/// Settings › Engine: This iPhone | My PC | Auto, the PC address with Test connection,
/// the PC's models, the PC upscaler, custom workflows and the last PC error.
struct EngineSettingsCard: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    private var modeBinding: Binding<PCLink.Mode> {
        Binding(get: { pc.mode }, set: { (m: PCLink.Mode) in
            Haptics.light()
            withAnimation(appSpring) { pc.mode = m }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ThemedSegmented(options: PCLink.Mode.allCases.map { (m: PCLink.Mode) -> (title: String, value: PCLink.Mode) in
                (title: m.title, value: m)
            }, selection: modeBinding)
            Text(modeNote)
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if pc.mode != .phone {
                PCAddressRow()
                PCStatusLine()
                PCListsSummary()
                PCUpscalerRow()
                PCPreviewRow()
                CustomWorkflowsSection()
                PCChatSettingsSection()
                PCLastErrorRow()
            }
        }
        .padding(SettingsStyle.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SettingsCardChrome())
    }

    private var modeNote: String {
        switch pc.mode {
        case .phone: return "Pictures are made on this iPhone."
        case .pc: return "Pictures are made by ComfyUI on your PC (home Wi-Fi or Tailscale) and saved here."
        case .auto: return "Uses your PC when it answers (checked when you tap Generate), otherwise this iPhone."
        }
    }
}

struct PCAddressRow: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        HStack(spacing: 8) {
            TextField("", text: $pc.address, prompt: Text("PC address, e.g. 100.101.102.103:8188").foregroundColor(Theme.textTertiary))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .font(.system(size: 14))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            if pc.status == .checking {
                ProgressView().tint(Theme.accent).frame(width: 60)
            } else {
                SmallPillButton(title: "Test", systemImage: "bolt.horizontal", filled: true) {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    Task { await pc.test() }
                }
            }
        }
    }
}

/// "Connected · AMD Radeon RX 5700 XT · 8.0 GB VRAM" or the reason it isn't.
struct PCStatusLine: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        switch pc.status {
        case .connected(let sys):
            Label("Connected · \(sys.summary)" + (pc.resolvedLine.map { "\n" + $0 } ?? ""), systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accentGradient)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let why):
            Label(why, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.75, blue: 0.3))
                .fixedSize(horizontal: false, vertical: true)
        case .checking:
            Text("Connecting…").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        case .unknown:
            Text("Start ComfyUI with --listen on your PC, then tap Test.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

struct PCListsSummary: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        let l = pc.lists
        if !l.checkpoints.isEmpty || !l.loras.isEmpty {
            Text("On the PC: \(l.checkpoints.count) models · \(l.loras.count) LoRAs · \(l.upscalers.count) upscalers. Pick the PC model in the model menu.\nQwen 2.1 edit: \(l.qwenReady ? "available" : "not installed") · IP-Adapter: \((l.ipAdapter ?? false) ? "available" : "not installed")")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Which PC upscale model "Upscale" uses.
struct PCUpscalerRow: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    private var items: [ThemedMenuItem] {
        pc.lists.upscalers.map { (name: String) -> ThemedMenuItem in
            ThemedMenuItem(title: PCLink.displayName(name), systemImage: pc.icon,
                           selected: pc.effectiveUpscaler == name, action: { pc.upscaler = name })
        }
    }

    var body: some View {
        if !pc.lists.upscalers.isEmpty {
            HStack(spacing: 8) {
                Text("Upscaler on PC").font(Theme.body).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 6)
                ThemedMenu(items: items, title: "Upscaler on your PC", width: 280) {
                    ThemedMenuLabel(text: pc.effectiveUpscaler.map { PCLink.displayName($0) } ?? "None")
                }
            }
        }
    }
}

/// Settings › Engine › Custom workflows: ComfyUI API-format .json files with
/// {{prompt}}, {{negative}}, {{seed}}, {{width}}, {{height}}, {{steps}}, {{cfg}}, {{model}}.
struct CustomWorkflowsSection: View {
    @ObservedObject private var pc: PCLink = PCLink.shared
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSectionTitle(text: "Custom workflows")
            WorkflowRow(title: "Built-in", subtitle: "Checkpoint · LoRAs · KSampler (tested)", selected: pc.activeWorkflowID == nil,
                        onSelect: { pc.activeWorkflowID = nil }, onDelete: nil)
            ForEach(pc.workflows) { (w: CustomWorkflow) in
                WorkflowRow(title: w.name, subtitle: "Imported API workflow · new pictures", selected: pc.activeWorkflowID == w.id,
                            onSelect: { pc.activeWorkflowID = w.id },
                            onDelete: { withAnimation(appSpring) { pc.deleteWorkflow(w) } })
            }
            HStack(spacing: 8) {
                SmallPillButton(title: "Import .json", systemImage: "square.and.arrow.down", filled: false) { importing = true }
                Spacer(minLength: 0)
            }
            Text("Export from ComfyUI with Workflow › Export (API). Use {{prompt}}, {{negative}}, {{seed}}, {{width}}, {{height}}, {{steps}}, {{cfg}} and {{model}} where the app's values go.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: false) {
            (result: Result<[URL], Error>) in
            guard case .success(let urls) = result, let url = urls.first else { return }
            if let problem = pc.importWorkflow(from: url) {
                PopupCenter.shared.notice("Couldn't import the workflow", message: problem)
            } else {
                Haptics.light()
            }
        }
    }
}

struct WorkflowRow: View {
    let title: String
    let subtitle: String
    let selected: Bool
    let onSelect: () -> Void
    let onDelete: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    LinkRadio(on: selected)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let delete = onDelete {
                DownloadIconButton(systemImage: "trash", label: "Delete workflow", action: delete)
            }
        }
        .frame(minHeight: 40)
    }
}

/// The full text of the last PC error (tap to show).
struct PCLastErrorRow: View {
    @ObservedObject private var pc: PCLink = PCLink.shared
    @State private var open = false

    var body: some View {
        if let e = pc.lastError, !e.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(appSpring) { open.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text("Last PC error").font(.system(size: 13, weight: .semibold))
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold))
                        Spacer()
                    }
                    .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                if open {
                    Text(e)
                        .font(.system(size: 11).monospaced())
                        .foregroundStyle(Theme.textTertiary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: Composer

/// "PC" / "iPhone" on the Generate button (only when the PC can be used).
struct RouteBadge: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        if pc.mode != .phone || pc.isCloud {
            Text(pc.isActive ? pc.badgeName : "iPhone")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 5)
                .frame(height: 15)
                .background(Capsule().fill(pc.isActive ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.black.opacity(0.75))))
                .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.5))
                .fixedSize()
                .offset(x: 6, y: -6)
                .allowsHitTesting(false)
                .accessibilityLabel(pc.isActive ? "Made on your PC" : "Made on this iPhone")
        }
    }
}

/// The LoRA chip when the PC makes the pictures: the PC's LoRA files.
struct PCLoRAChipView: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        let active: Int = pc.enabledLoRAs.count
        let rows: Int = max(1, pc.pictureLoRAs.count)
        ThemedPopover(width: 300, estimate: 48 + CGFloat(rows) * 52, label: {
            PillLabel(text: (pc.isCloud ? "Cloud LoRA" : "PC LoRA") + (active > 0 ? " · \(active)" : ""),
                      systemImage: "slider.horizontal.below.square.filled.and.square", highlighted: active > 0)
                .fixedSize()
        }) { (close: @escaping () -> Void) in
            PCLoRAPopupContent()
        }
        .accessibilityLabel(active > 0 ? "\(active) PC LoRAs active" : "PC LoRAs")
    }
}

struct PCLoRAPopupContent: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ThemedMenuHeader(text: "LoRAs on \(pc.serverName)", trailing: "\(pc.enabledLoRAs.count) on")
            if pc.pictureLoRAs.isEmpty {
                LoRAPopupNote(text: "No LoRAs found on the PC (ComfyUI/models/loras). Tap Test in Settings › Engine to read them again.")
            }
            ForEach(pc.pictureLoRAs, id: \.self) { (name: String) in
                PCLoRARow(name: name)
            }
        }
        .padding(6)
    }
}

struct PCLoRARow: View {
    let name: String
    @ObservedObject private var pc: PCLink = PCLink.shared
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var app: AppState
    @State private var weight: Double = 1.0

    private var on: Bool { pc.loras[name] != nil }
    private var preset: SpeedLoRAInfo? { SpeedLoRAInfo.detect((name as NSString).lastPathComponent) }

    private var onBinding: Binding<Bool> {
        Binding(get: { on }, set: { (v: Bool) in
            Haptics.light()
            withAnimation(appSpring) { toggle(v) }
        })
    }

    /// Speed LoRAs: one at a time; turning one on sets its preset once, turning it off
    /// brings the person's previous settings back.
    private func toggle(_ v: Bool) {
        guard let sp = preset else {
            pc.setLoRA(name, on: v)
            return
        }
        if v {
            let others: [String] = pc.loras.keys.filter { (k: String) -> Bool in
                k != name && SpeedLoRAInfo.detect((k as NSString).lastPathComponent) != nil
            }
            for k in others { pc.setLoRA(k, on: false) }
            if !others.isEmpty { app.showToast("Only one speed LoRA at a time: the other was turned off") }
            pc.setLoRA(name, on: true)
            FastSettings.usePC(name, info: sp, settings: settingsStore)
            app.showToast("Speed LoRA on: \(sp.summary). You can change them; turning it off brings yours back.")
        } else {
            pc.setLoRA(name, on: false)
            if FastSettings.restorePC(settings: settingsStore) {
                app.showToast("Speed LoRA off: your previous settings are back")
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(PCLink.displayName(name))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let sp = preset { LoRATinyBadge(text: sp.badge, highlighted: true) }
                }
                Spacer(minLength: 6)
                LoRAInfoButton(file: name, worksWith: "SDXL (your server picture models)", strength: pc.loras[name])
                Toggle("", isOn: onBinding)
                    .labelsHidden()
                    .tint(Theme.accent)
                    .scaleEffect(0.8)
                    .frame(width: 44)
            }
            if on {
                LoRAPopupSlider(weight: $weight) { (w: Double) in pc.setLoRAWeight(name, w) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: ThemedMenuLayout.rowHeight)
        .background {
            if on {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06))
            }
        }
        .onAppear { weight = min(2, max(0, pc.loras[name] ?? 1.0)) }
    }
}

extension PCLink {
    /// Model menu rows for every server's models (My PC and each Cloud GPU). Exactly one
    /// model is checked in the whole menu: a server model only while that server is the engine.
    func modelMenuItems() -> [ThemedMenuItem] {
        var items: [ThemedMenuItem] = []
        var servers: [(key: String, name: String, icon: String)] = []
        if !address.trimmingCharacters(in: .whitespaces).isEmpty { servers.append((key: "mypc", name: "My PC", icon: "desktopcomputer")) }
        for s in RemoteServers.shared.enabledServers { servers.append((key: s.id, name: s.name, icon: "cloud")) }
        for server in servers {
            items.append(contentsOf: serverModelItems(key: server.key, name: server.name, icon: server.icon))
        }
        return items
    }

    private func serverModelItems(key: String, name serverName: String, icon: String) -> [ThemedMenuItem] {
        let l: ComfyLists = lists(for: key)
        let here: Bool = isActive && activeKey == key
        let current: String? = here ? effectiveModel : nil
        var items: [ThemedMenuItem] = [ThemedMenuItem.divider(),
                                       ThemedMenuItem(title: "On " + serverName, subtitle: here ? (system?.gpu ?? "ComfyUI") : "ComfyUI",
                                                      systemImage: icon, disabled: true)]
        if l.checkpoints.isEmpty {
            items.append(ThemedMenuItem(title: "No models on \(serverName) yet", subtitle: "Settings › Servers › Test",
                                        systemImage: "exclamationmark.triangle", disabled: true))
        }
        if l.qwenReady {
            items.append(ThemedMenuItem(title: "Qwen Image 2.1 Turbo (edit + generate)", subtitle: "Qwen · " + serverName,
                                        systemImage: icon, selected: current == PCLink.qwenModelID,
                                        action: { [weak self] in self?.selectServerModel(key: key, name: PCLink.qwenModelID) }))
        }
        // Z-Image Turbo / Krea 2 Turbo: only when their files are on this server (text-to-image).
        for t in TurboModel.allCases where t.installed(l) {
            items.append(ThemedMenuItem(title: t.title + " (text-to-image)", subtitle: "Recommended: " + t.recommended,
                                        systemImage: icon, selected: current == t.rawValue,
                                        action: { [weak self] in self?.selectServerModel(key: key, name: t.rawValue) }))
        }
        for file in l.checkpoints {
            items.append(ThemedMenuItem(title: PCLink.displayName(file),
                                        subtitle: (PCLink.isSDXLName(file) ? "SDXL · " : "SD 1.5 · ") + serverName,
                                        systemImage: icon, selected: current == file,
                                        action: { [weak self] in self?.selectServerModel(key: key, name: file) }))
        }
        return items
    }
}

// MARK: Speed LoRA preset hint (Settings › Generation, next to Steps)

/// "Not the recommended speed settings" + "Reset to recommended", only when a speed LoRA is
/// on and the steps / CFG / sampler differ from its preset. Nothing is changed by itself.
struct SpeedPresetHint: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var models: ModelStore
    @ObservedObject private var pc: PCLink = PCLink.shared

    private var preset: SpeedLoRAInfo? {
        if pc.isActive { return pc.speedLoRA }
        return models.activeEngine == .mlx ? models.activeSpeedLoRA?.speed : nil
    }

    var body: some View {
        if let sp = preset, !sp.matches(settingsStore.settings) {
            HStack(alignment: .center, spacing: 8) {
                Text("Not the recommended speed settings (\(sp.summary))")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.32))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                SmallPillButton(title: "Reset to recommended", systemImage: "arrow.counterclockwise", filled: false) {
                    Haptics.light()
                    settingsStore.silently { (s: inout GenerationSettings) in
                        s.steps = sp.steps
                        s.cfgScale = sp.cfg
                        s.sampler = sp.sampler
                    }
                }
            }
            .padding(.bottom, 6)
        }
    }
}

// MARK: Chat on my PC (LM Studio)

/// Settings › Engine › Chat server: address, API key (Keychain) and Test (GET /v1/models).
struct PCChatSettingsSection: View {
    @ObservedObject private var chat: PCChat = PCChat.shared
    @State private var keyText: String = ""
    @State private var keySaved: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionTitle(text: "Chat on my PC (LM Studio)")
            HStack(spacing: 8) {
                TextField("", text: $chat.server, prompt: Text("Chat server, e.g. http://100.x.x.x:1234").foregroundColor(Theme.textTertiary))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .modifier(PCFieldStyle())
                if chat.status == .checking {
                    ProgressView().tint(Theme.accent).frame(width: 60)
                } else {
                    SmallPillButton(title: "Test", systemImage: "bolt.horizontal", filled: true) {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        Task { await chat.test() }
                    }
                }
            }
            HStack(spacing: 8) {
                SecureField("", text: $keyText, prompt: Text(keySaved ? "API key saved · paste a new one to replace" : "Chat server API key")
                    .foregroundColor(Theme.textTertiary))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .modifier(PCFieldStyle())
                if !keyText.trimmingCharacters(in: .whitespaces).isEmpty {
                    SmallPillButton(title: "Save", systemImage: "checkmark", filled: true) {
                        Keychain.set(PCChat.keyName, keyText)
                        keyText = ""
                        keySaved = Keychain.get(PCChat.keyName) != nil
                        Haptics.light()
                    }
                } else if keySaved {
                    SmallPillButton(title: "Remove", systemImage: "trash", filled: false) {
                        Keychain.set(PCChat.keyName, nil)
                        keySaved = false
                    }
                }
            }
            PCChatStatusLine()
        }
        .onAppear { keySaved = Keychain.get(PCChat.keyName) != nil }
    }
}

struct PCFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 14))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}

struct PCChatStatusLine: View {
    @ObservedObject private var chat: PCChat = PCChat.shared

    var body: some View {
        switch chat.status {
        case .ok(let names):
            Label(names.isEmpty ? "Connected · no models loaded in LM Studio" : "Connected · " + names.joined(separator: ", "),
                  systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accentGradient)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let why):
            Label(why, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.75, blue: 0.3))
                .fixedSize(horizontal: false, vertical: true)
        case .checking:
            Text("Connecting…").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        case .unknown:
            Text("Start LM Studio's server on your PC, then tap Test. Chat uses it when the engine is My PC (or Auto and it answers).")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Models › Chat models: the LM Studio models on the PC (PC icon, radio, remembered).
struct PCChatModelsSection: View {
    @ObservedObject private var chat: PCChat = PCChat.shared
    @ObservedObject private var pc: PCLink = PCLink.shared

    /// Rows only (inside the "On Cloud GPU" group).
    var asRows: Bool = false

    @ViewBuilder
    private var rows: some View {
        if chat.models.isEmpty {
            EmptyRow(icon: chat.icon, text: "No chat models on \(chat.serverName) yet. Settings › Engine / Servers › Test.")
        }
        ForEach(chat.models, id: \.self) { (name: String) in
            CompactItemRow(title: name, tags: [chat.activeCloudServer == nil ? "LM Studio" : "Ollama", chat.serverName],
                           selected: chat.effectiveModel == name, onInfo: nil)
                .modifier(CardListRow())
                .onTapGesture {
                    Haptics.light()
                    withAnimation(appSpring) { chat.model = name }
                }
        }
    }

    var body: some View {
        if asRows {
            rows
        } else if pc.mode != .phone || chat.activeCloudServer != nil {
            Section {
                rows
            } header: {
                Text("On \(chat.serverName) · " + (chat.activeCloudServer == nil ? "LM Studio" : "Ollama"))
            } footer: {
                Text("Used for chat when the engine is My PC (or Auto and the PC answers). Thinking and photos work too.")
            }
        }
    }
}

struct PCChatModelRow: View {
    let name: String
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: PCChat.shared.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.textSecondary))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.white).lineLimit(2)
                Text((PCChat.shared.activeCloudServer == nil ? "LM Studio · " : "Ollama · ") + PCChat.shared.serverName).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 6)
            LinkRadio(on: selected)
        }
        .modifier(CardChrome(selected: selected))
    }
}

/// Composer chip (PC chat only): this chat's Think toggle (characters off, Assistant on).
struct PCThinkChip: View {
    let assistant: Bool
    @ObservedObject private var chat: PCChat = PCChat.shared
    @ObservedObject private var store: CharacterStore = CharacterStore.shared
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        if chat.usesPC(assistant ? .assistant : .character) {
            let on: Bool = chat.think(conversation: store.currentConversationID, assistant: assistant)
            Button {
                Haptics.light()
                chat.setThink(!on, conversation: store.currentConversationID)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: on ? "brain.head.profile.fill" : "brain.head.profile")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Think").font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                }
                .foregroundStyle(on ? Color.white : Theme.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 36)
                .background {
                    if on {
                        Capsule().fill(Theme.accentGradient).opacity(0.85)
                    } else {
                        Capsule().fill(Color.white.opacity(0.1))
                    }
                }
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(on ? "Thinking on for this chat" : "Thinking off for this chat")
        }
    }
}

// MARK: PC models in the chat model pickers

extension PCChat {
    /// "On my PC" rows (top of every chat model menu), selectable like iPhone models.
    func pcMenuItems(for role: PCChatRole) -> [ThemedMenuItem] {
        let picked: String? = pcModel(for: role)
        let pickedServer: String = pcServer(for: role) ?? activeKey
        var items: [ThemedMenuItem] = []
        // Every server with chat models: My PC (LM Studio) and each Cloud GPU (Ollama). The
        // pick remembers its server, so messages always go where the model is.
        for server in chatServers {
            items.append(ThemedMenuItem(title: "On " + server.name, subtitle: server.kind, systemImage: server.icon,
                                        disabled: true))
            for name in server.models {
                items.append(ThemedMenuItem(title: name, subtitle: server.name + " · thinking and photos", systemImage: server.icon,
                                            selected: picked == name && pickedServer == server.key,
                                            action: { [weak self] in self?.choose(name, for: role, server: server.key) }))
            }
        }
        guard !items.isEmpty else { return [] }
        items.append(ThemedMenuItem.divider())
        items.append(ThemedMenuItem(title: "On this iPhone", systemImage: "iphone", disabled: true))
        return items
    }
}

/// Chat header: the model this chat uses (PC section first, then the iPhone models).
struct ChatModelChip: View {
    let assistant: Bool
    @ObservedObject private var pcChat: PCChat = PCChat.shared
    @ObservedObject private var chatModels: ChatModelStore = ChatModelStore.shared

    private var role: PCChatRole { assistant ? .assistant : .character }

    private var items: [ThemedMenuItem] {
        let pcPick: String? = pcChat.pcModel(for: role)
        var list: [ThemedMenuItem] = pcChat.pcMenuItems(for: role)
        let current: InstalledChatModel? = assistant ? chatModels.assistantModel : chatModels.activeModel
        for m in chatModels.installed {
            list.append(ThemedMenuItem(title: m.name, subtitle: m.hasVision ? "Can see images" : nil, systemImage: "iphone",
                                       selected: pcPick == nil && current?.repo == m.repo,
                                       action: { pick(m) }))
        }
        return list
    }

    private func pick(_ m: InstalledChatModel) {
        pcChat.choose(nil, for: role)
        chatModels.clearUnsupported(m.repo)
        if assistant { chatModels.assistantRepo = m.repo } else { chatModels.selectedRepo = m.repo }
    }

    private var label: String {
        if let p = pcChat.pcModel(for: role) { return p }
        return (assistant ? chatModels.assistantModel : chatModels.activeModel)?.name ?? "Model"
    }

    var body: some View {
        ThemedMenu(items: items, title: assistant ? "Assistant model" : "Character model", width: 290) {
            PillLabel(text: label, systemImage: pcChat.pcModel(for: role) != nil ? pcChat.icon : "iphone",
                      showsChevron: true, maxCharacters: 12)
        }
        .accessibilityLabel("Chat model: \(label)")
    }
}

// MARK: Watchdog card + Live preview setting

/// "Your PC seems stuck" on the running PC job: Make on iPhone / Restart ComfyUI / Keep waiting.
struct PCStuckCard: View {
    @EnvironmentObject private var generator: GenerationController

    var body: some View {
        if let s = generator.pcStuck {
            VStack(alignment: .leading, spacing: 8) {
                Label("Your PC seems stuck", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.32))
                Text("No message from ComfyUI for \(Int(s.seconds)) s · last: \(s.lastStatus)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                PCStuckButtons()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.ultraThinMaterial))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .transition(.scale(scale: 0.95).combined(with: .opacity))
        }
    }
}

struct PCStuckButtons: View {
    @EnvironmentObject private var generator: GenerationController

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            SmallPillButton(title: "Make on iPhone", systemImage: "iphone", filled: true) {
                Haptics.light()
                generator.pcStuckMakeOnIPhone()
            }
            SmallPillButton(title: "Restart ComfyUI", systemImage: "arrow.clockwise", filled: false) {
                Haptics.light()
                generator.pcStuckRestart()
            }
            SmallPillButton(title: "Keep waiting", systemImage: "hourglass", filled: false) {
                generator.pcStuckKeepWaiting()
            }
        }
    }
}

/// Settings › Engine › Live preview from PC: On / Off / Auto.
struct PCPreviewRow: View {
    @ObservedObject private var pc: PCLink = PCLink.shared

    private var binding: Binding<PCLink.PreviewMode> {
        Binding(get: { pc.previewMode }, set: { (m: PCLink.PreviewMode) in pc.previewMode = m })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Live preview from PC").font(Theme.body).foregroundStyle(Theme.textPrimary)
            ThemedSegmented(options: PCLink.PreviewMode.allCases.map { (m: PCLink.PreviewMode) -> (title: String, value: PCLink.PreviewMode) in
                (title: m.title, value: m)
            }, selection: binding)
            Text("Auto: off on cellular or Tailscale (faster away from home), on on home Wi-Fi. Finished pictures are always the full-quality original.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Edit Picture: "Qwen edit" (Qwen Image 2.1 on the active server). On = the prompt is an
/// instruction for the whole picture, no mask needed.
struct QwenEditChip: View {
    @State private var on: Bool = QwenEditOption.enabled

    var body: some View {
        Button {
            Haptics.light()
            on.toggle()
            QwenEditOption.enabled = on
        } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "wand.and.stars" : "wand.and.rays")
                    .font(.system(size: 11, weight: .semibold))
                Text("Qwen edit").font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background {
                if on {
                    Capsule().fill(Theme.accentGradient).opacity(0.85)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay(Capsule().stroke(Theme.stroke, lineWidth: 1))
            .fixedSize()
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(on ? "Qwen edit on: the prompt is an instruction" : "Qwen edit off")
    }
}

/// Under the Quality cards on a server: which speed LoRA Fast uses (only when Fast is chosen).
struct ServerQualityNote: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @ObservedObject private var pc: PCLink = PCLink.shared

    var body: some View {
        if settingsStore.settings.qualityLevel == .fast {
            let p = ServerQuality.preset(.fast, model: pc.effectiveModel ?? "", loras: pc.lists.loras)
            Text(p.speedLoRA.map { "Fast uses the speed LoRA \(PCLink.displayName($0)) on \(pc.serverName)." }
                 ?? "\(pc.serverName) has no DMD2 or Hyper speed LoRA, so Fast uses 10 normal steps.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Made on \(pc.serverName) · times from its last jobs")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
        }
    }
}

/// Quality card with Z-Image Turbo / Krea 2 Turbo picked: their recommended settings.
struct TurboModelNote: View {
    let model: TurboModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(model.title) · recommended settings")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(model.recommended + " · natural-sentence prompt · no negative prompt. Text-to-image only (not used in chat). The first picture reloads the model.")
                .font(Theme.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
