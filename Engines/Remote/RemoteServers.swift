import Foundation

/// A rented / extra GPU server ("Cloud GPU"): ComfyUI + an OpenAI-compatible chat server,
/// reached over Tailscale like My PC. "My PC" itself stays its own setting (PCLink / PCChat).
struct RemoteServer: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    /// Host or IP, e.g. 100.101.102.103 (a "http://…:port" paste is cleaned up).
    var address: String
    var comfyPort: Int
    /// e.g. http://100.101.102.103:11434/v1 (empty = Ollama on the same address, port 11434)
    var chatBase: String
    var enabled: Bool

    var keyName: String { "server.key." + id }

    /// The host without scheme / port / path.
    var host: String {
        var t = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: "://") { t = String(t[r.upperBound...]) }
        if let slash = t.firstIndex(of: "/") { t = String(t[..<slash]) }
        if let colon = t.lastIndex(of: ":"), !t.contains("]") { t = String(t[..<colon]) }
        return t
    }

    /// Chat (Ollama) port, 11434 by default. The chat URL is built from the address.
    var chatPort: Int? = nil
    /// The IP the address resolved to last time (a Tailscale name is looked up again on every
    /// start, Test and address change), and the name that worked ("vast-5090.tailXXXX.ts.net").
    var resolvedIP: String? = nil
    var resolvedVia: String? = nil

    var chatPortValue: Int { chatPort ?? 11434 }

    /// What the app connects to: the resolved IP for a name, else the address itself.
    var connectHost: String { resolvedIP ?? host }

    var comfyAddress: String { host.isEmpty ? "" : "\(connectHost):\(comfyPort)" }

    /// http://<address>:11434 (PCChat adds /v1 and the paths). Built automatically.
    var chatRoot: URL? {
        guard !host.isEmpty else { return nil }
        let h: String = connectHost.contains(":") ? "[" + connectHost + "]" : connectHost
        return URL(string: "http://\(h):\(chatPortValue)")
    }

    /// "http://100.x.x.x:11434/v1" (shown under the ports).
    var chatURLText: String { chatRoot.map { $0.absoluteString + "/v1" } ?? "" }

    var apiKey: String? {
        guard let k = Keychain.get(keyName)?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty else { return nil }
        return k
    }

    static func newCloud() -> RemoteServer {
        RemoteServer(id: UUID().uuidString, name: "Cloud GPU", address: "", comfyPort: 18188, chatBase: "", enabled: true,
                     chatPort: 11434)
    }
}

/// Settings › Servers: the list of extra servers, their test results and history cleanup.
@MainActor
final class RemoteServers: ObservableObject {
    static let shared = RemoteServers()

    @Published private(set) var servers: [RemoteServer]
    /// "Connected · RTX 5090 · 31.4 GB VRAM · 12 models · 3 chat models" per server.
    @Published private(set) var results: [String: String] = [:]
    @Published private(set) var testing: Set<String> = []
    /// GPU name per server (Info).
    @Published private(set) var gpus: [String: String] = [:]

    private init() {
        servers = RemoteServers.loadList()
    }

    nonisolated static func loadList() -> [RemoteServer] {
        guard let d = UserDefaults.standard.data(forKey: "servers.list"),
              let list = try? JSONDecoder().decode([RemoteServer].self, from: d) else { return [] }
        return list
    }

    private func save() {
        if let d = try? JSONEncoder().encode(servers) { UserDefaults.standard.set(d, forKey: "servers.list") }
    }

    func server(_ id: String) -> RemoteServer? { servers.first { $0.id == id } }

    var enabledServers: [RemoteServer] { servers.filter { $0.enabled && !$0.host.isEmpty } }

    @discardableResult
    func add() -> RemoteServer {
        var s = RemoteServer.newCloud()
        if servers.contains(where: { $0.name == s.name }) { s.name = "Cloud GPU \(servers.count + 1)" }
        servers.append(s)
        save()
        return s
    }

    func update(_ s: RemoteServer) {
        guard let i = servers.firstIndex(where: { $0.id == s.id }) else { return }
        var new = s
        let addressChanged: Bool = servers[i].host != s.host
        let portChanged: Bool = servers[i].comfyPort != s.comfyPort || servers[i].chatPort != s.chatPort
        if addressChanged {
            new.resolvedIP = nil
            new.resolvedVia = nil
        }
        servers[i] = new
        save()
        if addressChanged || portChanged { resolveSoon(s.id) }
    }

    // MARK: Address by name (Tailscale)

    /// Per server: looking up, found (IP, name that worked), or not found.
    enum AddressState: Equatable {
        case checking
        case found(ip: String, via: String)
        case notFound
    }

    @Published private(set) var addressStates: [String: AddressState] = [:]
    /// Pictures port answered (green dot).
    @Published private(set) var reachable: [String: Bool] = [:]
    private var resolveTasks: [String: Task<Void, Never>] = [:]

    /// After typing stops (0.8 s): look the address up and check the pictures port.
    func resolveSoon(_ id: String) {
        resolveTasks[id]?.cancel()
        resolveTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            if Task.isCancelled { return }
            await self?.resolveNow(id)
        }
    }

    /// Every server once at start (a new GPU behind the same name gets its new IP).
    func resolveAll() {
        for s in servers where !s.host.isEmpty { resolveSoon(s.id) }
    }

    func resolveNow(_ id: String) async {
        guard let s = server(id), !s.host.isEmpty else { return }
        addressStates[id] = .checking
        let pcHost: String = PCLink.shared.address.components(separatedBy: ":").first ?? ""
        let known: [String] = [s.resolvedIP, HostResolver.isNumeric(pcHost) ? pcHost : nil].compactMap { $0 }
        let found: (ip: String, via: String)? = await HostResolver.smart(s.host, knownIPs: known)
        guard var now = server(id), now.host == s.host else { return }
        if let f = found {
            now.resolvedIP = HostResolver.isNumeric(s.host) ? nil : f.ip
            now.resolvedVia = f.via
            addressStates[id] = .found(ip: f.ip, via: f.via)
        } else {
            addressStates[id] = .notFound
        }
        if let i = servers.firstIndex(where: { $0.id == id }) { servers[i] = now }
        save()
        reachable[id] = await RemoteServers.ping(now)
    }

    /// GET /system_stats on the pictures port (4 s).
    private static func ping(_ s: RemoteServer) async -> Bool {
        guard let url = URL(string: "http://" + s.comfyAddress + "/system_stats") else { return false }
        let request = URLRequest(url: url, timeoutInterval: 4)
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    func remove(_ id: String) {
        servers.removeAll { $0.id == id }
        Keychain.set("server.key." + id, nil)
        if PCLink.shared.activeCloudID == id { PCLink.shared.activeCloudID = nil }
        if PCChat.shared.chatServerKey == id { PCChat.shared.chatServerKey = nil }
        save()
    }

    /// ComfyUI (/system_stats + model lists) and chat (/v1/models).
    func test(_ id: String) async {
        testing.insert(id)
        defer { testing.remove(id) }
        // The name is looked up first (short name, then the full MagicDNS name).
        await resolveNow(id)
        guard let s = server(id) else { return }
        var parts: [String] = []
        switch addressStates[id] {
        case .found(let ip, let via)?: if via != ip { parts.append("Address: " + via + " → " + ip) }
        case .notFound?: parts.append("Address: " + HostResolver.notFoundMessage)
        default: break
        }
        if let c = ComfyClient(address: s.comfyAddress) {
            do {
                let sys = try await c.systemStats()
                let l = try? await c.lists()
                PCLink.shared.setServerState(id, status: .connected(sys), lists: l)
                gpus[id] = sys.gpu
                parts.append("ComfyUI: \(sys.summary) · \(l?.checkpoints.count ?? 0) models · \(l?.loras.count ?? 0) LoRAs")
                parts.append("Qwen 2.1 edit: " + ((l?.qwenReady ?? false) ? "available" : "not installed")
                             + " · IP-Adapter: " + ((l?.ipAdapter ?? false) ? "available" : "not installed"))
            } catch {
                PCLink.shared.setServerState(id, status: .failed("Cloud GPU offline"), lists: nil)
                parts.append("ComfyUI: not reachable")
            }
        } else {
            parts.append("ComfyUI: add the address")
        }
        // Chat: Ollama answers GET /api/version on its port (11434 by default).
        var chatOK = false
        if let root = s.chatRoot {
            var request = URLRequest(url: root.appendingPathComponent("api/version"), timeoutInterval: 6)
            if let k = s.apiKey { request.setValue("Bearer " + k, forHTTPHeaderField: "Authorization") }
            if let (_, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                chatOK = true
            }
        }
        let picturesOK: Bool = parts.contains { $0.hasPrefix("ComfyUI: ") && !$0.contains("not reachable") && !$0.contains("add the address") }
        parts.insert("Pictures: " + (picturesOK ? "OK" : "not reachable") + "   Chat: " + (chatOK ? "OK" : "not reachable")
                     + " (" + (s.chatRoot?.absoluteString ?? "no address") + ")", at: 0)
        let chat: [String]? = await PCChat.shared.testServer(s)
        if let names = chat {
            parts.append(names.isEmpty ? "Chat: connected · no models" : "Chat: " + names.joined(separator: ", "))
        } else {
            parts.append("Chat: not reachable (or wrong API key)")
        }
        results[id] = parts.joined(separator: "\n")
        // The active Cloud GPU answered: a new server session; warm its models up in the background.
        if PCLink.shared.activeCloudID == id, case .connected = PCLink.shared.status(for: id) {
            PCLink.shared.serverSession.removeAll()
            PCLink.shared.listsAt[id] = Date()
            PCLink.shared.resetWarm(id)
            PCLink.shared.warmUp()
        }
    }

    /// POST /history {"clear": true}: nothing left on the rented machine.
    func clearHistory(_ id: String) async -> Bool {
        guard let s = server(id), let c = ComfyClient(address: s.comfyAddress) else { return false }
        let body = try? JSONSerialization.data(withJSONObject: ["clear": true])
        guard let (_, code) = try? await c.data("/history", method: "POST", body: body, contentType: "application/json", timeout: 8) else {
            return false
        }
        return (200...299).contains(code)
    }
}

// MARK: Cost reminder

/// When a Cloud GPU is the active picture or chat server and nothing was made or sent for
/// N minutes: "Your rented GPU is still running…". Settings › Servers (on/off, minutes).
@MainActor
final class CloudCostReminder {
    static let shared = CloudCostReminder()

    private var lastActivity = Date()
    private var remindedAt: Date?
    private var loop: Task<Void, Never>?

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "cloud.reminder") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "cloud.reminder") }
    }

    static var minutes: Int {
        get { max(5, UserDefaults.standard.object(forKey: "cloud.reminderMinutes") as? Int ?? 20) }
        set { UserDefaults.standard.set(max(5, min(240, newValue)), forKey: "cloud.reminderMinutes") }
    }

    private init() {}

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                self?.check()
            }
        }
    }

    /// Something was made or sent.
    func touch() {
        lastActivity = Date()
        remindedAt = nil
    }

    private var cloudActive: Bool {
        PCLink.shared.isCloud || PCChat.shared.activeCloudServer != nil
    }

    private func check() {
        guard CloudCostReminder.enabled, cloudActive else { return }
        let limit = Double(CloudCostReminder.minutes) * 60
        guard Date().timeIntervalSince(lastActivity) >= limit else { return }
        if let r = remindedAt, Date().timeIntervalSince(r) < limit { return }
        remindedAt = Date()
        PopupCenter.shared.notice("Cloud GPU still running",
                                  message: "Your rented GPU is still running (you pay by the hour). Destroy it on Vast if you're done.")
    }
}

// MARK: Names (Tailscale MagicDNS)

/// Server addresses may be names ("vast-5090", "vast-5090.tailXXXX.ts.net"): resolved fresh
/// on every connect (the system does that for each request); Test shows the IP it got.
enum HostResolver {
    /// true for 100.101.102.103 / IPv6 literals (nothing to resolve).
    static func isNumeric(_ host: String) -> Bool {
        let digits = CharacterSet(charactersIn: "0123456789.")
        return host.unicodeScalars.allSatisfy { digits.contains($0) } || host.contains(":")
    }

    /// The current IP for a name (nil = couldn't resolve).
    static func resolve(_ host: String) async -> String? {
        guard !host.isEmpty, !isNumeric(host) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> String? in
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            var result: UnsafeMutablePointer<addrinfo>? = nil
            guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return nil }
            defer { freeaddrinfo(result) }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return String(cString: buffer)
        }.value
    }

    /// "vast-5090 → 100.101.102.103" (nil for plain IPs).
    static func line(_ host: String) async -> String? {
        guard !host.isEmpty, !isNumeric(host) else { return nil }
        if let ip = await resolve(host) { return "\(host) → \(ip)" }
        return "\(host) → couldn't resolve (is Tailscale on?)"
    }
}
