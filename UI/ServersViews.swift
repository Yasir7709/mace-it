import SwiftUI

/// Settings › Servers: which server makes pictures and which answers chat (iPhone / My PC /
/// Cloud GPU…), the Cloud GPU servers (address, ports, chat URL, API key, on/off, Test,
/// Clear server history) and the cost reminder. "My PC" keeps its own settings (Engine).
struct ServersCard: View {
    @ObservedObject private var store: RemoteServers = RemoteServers.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ActivePictureServerRow()
            ActiveChatServerRow()
            ForEach(store.servers) { (s: RemoteServer) in
                CloudServerEditor(serverID: s.id)
            }
            HStack(spacing: 8) {
                SmallPillButton(title: "Add Cloud GPU", systemImage: "plus", filled: false) {
                    Haptics.light()
                    withAnimation(appSpring) { _ = store.add() }
                }
                Spacer(minLength: 0)
            }
            CostReminderRows()
            OnlineLookupKeysCard()
                .padding(.top, 6)
        }
        .padding(SettingsStyle.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SettingsCardChrome())
    }
}

/// "Active picture server": iPhone / My PC / each Cloud GPU.
struct ActivePictureServerRow: View {
    @ObservedObject private var pc: PCLink = PCLink.shared
    @ObservedObject private var store: RemoteServers = RemoteServers.shared

    private var label: String {
        if let s = pc.activeServer { return s.name }
        return pc.mode == .phone ? "iPhone" : "My PC"
    }

    private var items: [ThemedMenuItem] {
        var list: [ThemedMenuItem] = [
            ThemedMenuItem(title: "iPhone", systemImage: "iphone", selected: pc.activeServer == nil && pc.mode == .phone,
                           action: { pc.activeCloudID = nil; pc.mode = .phone }),
            ThemedMenuItem(title: "My PC", systemImage: "desktopcomputer", selected: pc.activeServer == nil && pc.mode != .phone,
                           action: { pc.activeCloudID = nil; if pc.mode == .phone { pc.mode = .pc } })
        ]
        for s in store.servers where s.enabled {
            list.append(ThemedMenuItem(title: s.name, subtitle: s.comfyAddress.isEmpty ? "Add its address" : s.comfyAddress,
                                       systemImage: "cloud", selected: pc.activeCloudID == s.id,
                                       action: { pc.activeCloudID = s.id }))
        }
        return list
    }

    var body: some View {
        HStack(spacing: 8) {
            Text("Active picture server").font(Theme.body).foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 6)
            ThemedMenu(items: items, title: "Pictures are made on", width: 280) {
                ThemedMenuLabel(text: label)
            }
        }
    }
}

/// "Active chat server": as before (My PC setting / picks) / iPhone / My PC / each Cloud GPU.
struct ActiveChatServerRow: View {
    @ObservedObject private var chat: PCChat = PCChat.shared
    @ObservedObject private var store: RemoteServers = RemoteServers.shared

    private var label: String {
        switch chat.chatServerKey {
        case nil: return "Automatic"
        case "phone"?: return "iPhone"
        case "mypc"?: return "My PC"
        default: return chat.activeCloudServer?.name ?? "Automatic"
        }
    }

    private var items: [ThemedMenuItem] {
        var list: [ThemedMenuItem] = [
            ThemedMenuItem(title: "Automatic", subtitle: "As before: the Engine setting and the chat model picks",
                           systemImage: "sparkles", selected: chat.chatServerKey == nil, action: { chat.chatServerKey = nil }),
            ThemedMenuItem(title: "iPhone", systemImage: "iphone", selected: chat.chatServerKey == "phone",
                           action: { chat.chatServerKey = "phone" }),
            ThemedMenuItem(title: "My PC", subtitle: "LM Studio", systemImage: "desktopcomputer", selected: chat.chatServerKey == "mypc",
                           action: { chat.chatServerKey = "mypc"; chat.forceLocal = false })
        ]
        for s in store.servers where s.enabled {
            list.append(ThemedMenuItem(title: s.name, subtitle: s.chatRoot?.absoluteString ?? "Add its chat URL",
                                       systemImage: "cloud", selected: chat.chatServerKey == s.id,
                                       action: { chat.chatServerKey = s.id; chat.forceLocal = false }))
        }
        return list
    }

    var body: some View {
        HStack(spacing: 8) {
            Text("Active chat server").font(Theme.body).foregroundStyle(Theme.textPrimary)
            Spacer(minLength: 6)
            ThemedMenu(items: items, title: "Chat answers come from", width: 290) {
                ThemedMenuLabel(text: label)
            }
        }
    }
}

/// One Cloud GPU: name, address, ComfyUI port, chat URL, API key, on/off, Test, Clear
/// server history, Delete.
struct CloudServerEditor: View {
    let serverID: String
    @ObservedObject private var store: RemoteServers = RemoteServers.shared
    @State private var keyText: String = ""
    @State private var keySaved: Bool = false

    private var server: RemoteServer? { store.server(serverID) }

    private func binding(_ get: @escaping (RemoteServer) -> String,
                         _ set: @escaping (inout RemoteServer, String) -> Void) -> Binding<String> {
        Binding(get: { server.map(get) ?? "" }, set: { (v: String) in
            guard var s = server else { return }
            set(&s, v)
            store.update(s)
        })
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { server?.enabled ?? false }, set: { (v: Bool) in
            guard var s = server else { return }
            s.enabled = v
            store.update(s)
        })
    }

    var body: some View {
        if let s = server {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "cloud").foregroundStyle(Theme.accentGradient)
                    TextField("", text: binding({ $0.name }, { $0.name = $1 }), prompt: Text("Name").foregroundColor(Theme.textTertiary))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Toggle("", isOn: enabledBinding).labelsHidden().tint(Theme.accent)
                }
                ServerField(placeholder: "Address: vast-5090, vast-5090.tailXXXX.ts.net or 100.x.x.x",
                            text: binding({ $0.address }, { $0.address = $1 }))
                ServerAddressStatus(serverID: s.id)
                ServerPortsRow(pictures: binding({ String($0.comfyPort) }, { $0.comfyPort = Int($1.filter { $0.isNumber }) ?? 18188 }),
                               chat: binding({ String($0.chatPortValue) }, { $0.chatPort = Int($1.filter { $0.isNumber }) ?? 11434 }),
                               chatURL: s.chatURLText)
                ServerKeyRow(keyName: s.keyName, keyText: $keyText, keySaved: $keySaved)
                CloudServerActions(serverID: s.id)
                GPUModeLabel(serverID: s.id)
                if let result = store.results[s.id] {
                    Text(result)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .onAppear { keySaved = Keychain.get(s.keyName) != nil }
        }
    }
}

struct ServerField: View {
    let placeholder: String
    @Binding var text: String
    var numbers: Bool = false

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundColor(Theme.textTertiary))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .keyboardType(numbers ? .numberPad : .URL)
            .modifier(PCFieldStyle())
    }
}

/// Optional chat API key (Keychain), sent as "Authorization: Bearer …".
struct ServerKeyRow: View {
    let keyName: String
    @Binding var keyText: String
    @Binding var keySaved: Bool

    var body: some View {
        HStack(spacing: 8) {
            SecureField("", text: $keyText, prompt: Text(keySaved ? "API key saved · paste a new one to replace" : "Chat API key (optional)")
                .foregroundColor(Theme.textTertiary))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .modifier(PCFieldStyle())
            if !keyText.trimmingCharacters(in: .whitespaces).isEmpty {
                SmallPillButton(title: "Save", systemImage: "checkmark", filled: true) {
                    Keychain.set(keyName, keyText)
                    keyText = ""
                    keySaved = Keychain.get(keyName) != nil
                    Haptics.light()
                }
            } else if keySaved {
                SmallPillButton(title: "Remove", systemImage: "trash", filled: false) {
                    Keychain.set(keyName, nil)
                    keySaved = false
                }
            }
        }
    }
}

/// Test connection · Clear server history · Delete.
struct CloudServerActions: View {
    let serverID: String
    @ObservedObject private var store: RemoteServers = RemoteServers.shared
    @State private var clearing = false

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            if store.testing.contains(serverID) {
                ProgressView().tint(Theme.accent).frame(width: 40, height: 28)
            } else {
                SmallPillButton(title: "Test connection", systemImage: "bolt.horizontal", filled: true) {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    Task { await store.test(serverID) }
                }
            }
            SmallPillButton(title: clearing ? "Clearing…" : "Clear server history", systemImage: "eraser", filled: false) {
                guard !clearing else { return }
                clearing = true
                Task {
                    let ok: Bool = await store.clearHistory(serverID)
                    clearing = false
                    PopupCenter.shared.notice(ok ? "Server history cleared" : "Couldn't clear the history",
                                              message: ok ? "Nothing of your jobs is left in ComfyUI's history on that server."
                                                          : "The server didn't answer. Is it running?")
                }
            }
            SmallPillButton(title: "Delete", systemImage: "trash", filled: false) {
                PopupCenter.shared.confirm("Delete this server?", message: "Only the entry in the app is removed.",
                                           confirmTitle: "Delete") {
                    withAnimation(appSpring) { store.remove(serverID) }
                }
            }
        }
    }
}

/// "Remind me when the Cloud GPU is idle" + minutes.
struct CostReminderRows: View {
    @State private var on: Bool = CloudCostReminder.enabled
    @State private var minutes: Int = CloudCostReminder.minutes

    private var onBinding: Binding<Bool> {
        Binding(get: { on }, set: { (v: Bool) in
            on = v
            CloudCostReminder.enabled = v
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ThemedToggleRow(title: "Cost reminder", subtitle: "When a Cloud GPU is active and idle: “Your rented GPU is still running”",
                            isOn: onBinding)
            if on {
                HStack(spacing: 8) {
                    Text("Remind after (minutes)").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 6)
                    ThemedStepper(value: minutes, range: 5...240) { (v: Int) in
                        minutes = v
                        CloudCostReminder.minutes = v
                    }
                }
            }
        }
    }
}

/// "Big GPU (96 GB): everything stays loaded" or "32 GB GPU: models swap" (from vram_total,
/// read when the server connects).
struct GPUModeLabel: View {
    let serverID: String
    @ObservedObject private var pc: PCLink = PCLink.shared

    /// Reading the status makes the label refresh after Test.
    private var modeLine: String? {
        _ = pc.status(for: serverID)
        return BigGPUMode.line(serverID)
    }

    var body: some View {
        if let line = modeLine {
            HStack(spacing: 6) {
                Image(systemName: BigGPUMode.isOn(serverID) ? "memorychip.fill" : "arrow.left.arrow.right")
                    .font(.system(size: 12))
                    .foregroundStyle(BigGPUMode.isOn(serverID) ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Theme.textSecondary))
                Text(line)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

/// Under the address: a status dot (green = the pictures port answers) and the IP it resolved
/// to, with the name that worked; or the "Name not found" help.
struct ServerAddressStatus: View {
    let serverID: String
    @ObservedObject private var store: RemoteServers = RemoteServers.shared

    private var state: RemoteServers.AddressState? { store.addressStates[serverID] }

    private var dotColor: Color {
        if state == .notFound { return Theme.danger }
        if store.reachable[serverID] == true { return Color.green }
        return Theme.textTertiary
    }

    private var text: String {
        switch state {
        case .checking?: return "Looking up…"
        case .found(let ip, let via)?:
            let reach: String = store.reachable[serverID] == true ? "reachable" : "not answering yet"
            return (via == ip ? ip : ip + " · via " + via) + " · " + reach
        case .notFound?: return HostResolver.notFoundMessage
        case nil:
            if let s = store.server(serverID), let ip = s.resolvedIP { return ip + " (last time)" }
            return "Type the server's Tailscale name or IP."
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Circle().fill(dotColor).frame(width: 8, height: 8).padding(.top, 4)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(state == .notFound ? Theme.danger : Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }
}

/// Small port fields (pictures 18188, chat 11434) and the chat URL built from them.
struct ServerPortsRow: View {
    @Binding var pictures: String
    @Binding var chat: String
    let chatURL: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ServerPortField(title: "Pictures", text: $pictures)
                ServerPortField(title: "Chat", text: $chat)
            }
            if !chatURL.isEmpty {
                Text("Chat URL: " + chatURL).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 4)
            }
        }
    }
}

struct ServerPortField: View {
    let title: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textSecondary)
            TextField("", text: $text)
                .keyboardType(.numberPad)
                .font(.system(size: 14).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
                .tint(Theme.accent)
                .frame(width: 64)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
    }
}
