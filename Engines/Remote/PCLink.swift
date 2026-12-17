import Foundation
import Network

/// Where pictures are made.
enum EngineRoute {
    case phone
    case pc
}

/// A ComfyUI API workflow the person imported (Settings › Engine › Custom workflows).
struct CustomWorkflow: Codable, Identifiable, Equatable {
    var id: String
    var name: String
}

/// "Use my PC": ComfyUI on the person's own PC (home Wi-Fi or Tailscale). Settings, the
/// connection state (checked fast, cached for 30 s), the PC's model lists and choices.
@MainActor
final class PCLink: ObservableObject {
    static let shared = PCLink()

    enum Mode: String, CaseIterable {
        case phone, pc, auto
        var title: String {
            switch self {
            case .phone: return "This iPhone"
            case .pc: return "My PC"
            case .auto: return "Auto"
            }
        }
    }

    enum Status: Equatable {
        case unknown
        case checking
        case connected(ComfySystem)
        case failed(String)
    }

    @Published var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "pc.mode") }
    }
    @Published var address: String {
        didSet {
            UserDefaults.standard.set(address, forKey: "pc.address")
            if oldValue != address { statusByKey["mypc"] = .unknown; lastCheckByKey["mypc"] = nil }
        }
    }
    /// Per server ("mypc" or a cloud server's id): connection state, model lists, model.
    @Published private var statusByKey: [String: Status] = [:]
    @Published private var lastCheckByKey: [String: Date] = [:]
    @Published private var listsByKey: [String: ComfyLists] = [:]
    @Published private var modelByKey: [String: String] = [:]
    /// Cloud GPU (Settings › Servers): pictures go to this server instead (nil = My PC / iPhone).
    @Published var activeCloudID: String? {
        didSet { UserDefaults.standard.set(activeCloudID, forKey: "pc.cloud") }
    }

    /// The enabled cloud server pictures go to (nil = My PC as before).
    var activeServer: RemoteServer? {
        guard let id = activeCloudID, let s = RemoteServers.shared.server(id), s.enabled else { return nil }
        return s
    }

    var isCloud: Bool { activeServer != nil }
    var activeKey: String { activeServer?.id ?? "mypc" }
    /// "My PC" or the cloud server's name (Info, menus).
    var serverName: String { activeServer?.name ?? "My PC" }
    /// The badge on the Generate button: "PC" or the cloud server's name.
    var badgeName: String { activeServer?.name ?? "PC" }

    private(set) var status: Status {
        get { statusByKey[activeKey] ?? .unknown }
        set { statusByKey[activeKey] = newValue }
    }
    private(set) var lastCheck: Date? {
        get { lastCheckByKey[activeKey] }
        set { lastCheckByKey[activeKey] = newValue }
    }
    private(set) var lists: ComfyLists {
        get { listsByKey[activeKey] ?? ComfyLists() }
        set {
            listsByKey[activeKey] = newValue
            saveJSON(newValue, key: activeKey == "mypc" ? "pc.lists" : "pc.lists." + activeKey)
        }
    }
    /// The model (checkpoint file name) of the active server, remembered per server.
    var model: String? {
        get { modelByKey[activeKey] }
        set {
            modelByKey[activeKey] = newValue
            rememberSDXL(newValue)
            UserDefaults.standard.set(newValue, forKey: activeKey == "mypc" ? "pc.model" : "pc.model." + activeKey)
        }
    }

    /// A server's state / lists (Settings › Servers).
    func status(for key: String) -> Status { statusByKey[key] ?? .unknown }
    func lists(for key: String) -> ComfyLists { listsByKey[key] ?? PCLink.loadJSON(ComfyLists.self, key: "pc.lists." + key) ?? ComfyLists() }

    func setServerState(_ key: String, status s: Status, lists l: ComfyLists?) {
        statusByKey[key] = s
        if case .connected(let sys) = s { BigGPUMode.remember(key, bytes: sys.vramBytes) }
        lastCheckByKey[key] = Date()
        if let l = l {
            listsByKey[key] = l
            saveJSON(l, key: key == "mypc" ? "pc.lists" : "pc.lists." + key)
        }
        if modelByKey[key] == nil, key != "mypc" { modelByKey[key] = UserDefaults.standard.string(forKey: "pc.model." + key) }
    }
    /// PC LoRAs that are on → weight.
    @Published var loras: [String: Double] {
        didSet { saveJSON(loras, key: "pc.loras") }
    }
    @Published var upscaler: String? {
        didSet { UserDefaults.standard.set(upscaler, forKey: "pc.upscaler") }
    }
    /// When each server's lists were last read.
    var listsAt: [String: Date] = [:]
    /// Files already on the server this session (avatar crops), by "server|avatar" key.
    var serverSession: [String: String] = [:]
    /// Servers warmed up this session; a warm-up is running.
    var warmed: Set<String> = []
    @Published var warming = false
    /// "my-pc → 100.x.x.x" after Test when the address is a name (resolved fresh each time).
    @Published var resolvedLine: String?
    /// The full text of the last PC error (shown in Settings › Engine).
    @Published var lastError: String?
    @Published private(set) var workflows: [CustomWorkflow]
    /// The custom workflow used for new pictures (nil = the built-in one).
    @Published var activeWorkflowID: String? {
        didSet { UserDefaults.standard.set(activeWorkflowID, forKey: "pc.workflow") }
    }

    private init() {
        let d = UserDefaults.standard
        mode = Mode(rawValue: d.string(forKey: "pc.mode") ?? "") ?? .phone
        address = d.string(forKey: "pc.address") ?? ""
        activeCloudID = d.string(forKey: "pc.cloud")
        upscaler = d.string(forKey: "pc.upscaler")
        activeWorkflowID = d.string(forKey: "pc.workflow")
        loras = PCLink.loadJSON([String: Double].self, key: "pc.loras") ?? [:]
        workflows = PCLink.loadJSON([CustomWorkflow].self, key: "pc.workflows") ?? []
        modelByKey["mypc"] = d.string(forKey: "pc.model")
        listsByKey["mypc"] = PCLink.loadJSON(ComfyLists.self, key: "pc.lists") ?? ComfyLists()
        for s in RemoteServers.loadList() {
            if let l = PCLink.loadJSON(ComfyLists.self, key: "pc.lists." + s.id) { listsByKey[s.id] = l }
            if let m = d.string(forKey: "pc.model." + s.id) { modelByKey[s.id] = m }
        }
    }

    var client: ComfyClient? {
        if let s = activeServer { return ComfyClient(address: s.comfyAddress) }
        return ComfyClient(address: address)
    }

    var system: ComfySystem? {
        if case .connected(let s) = status { return s }
        return nil
    }

    /// The engine the next picture will use (for the badge): PC in "My PC", or in Auto
    /// when the PC answered last time.
    var isActive: Bool {
        if isCloud { return true }
        switch mode {
        case .phone: return false
        case .pc: return true
        case .auto: return system != nil
        }
    }

    /// Auto: the cached answer when it's fresh (30 s), nil when it must be checked again.
    var freshReachability: Bool? {
        guard let t = lastCheck, Date().timeIntervalSince(t) < 30 else { return nil }
        switch status {
        case .connected: return true
        case .failed: return false
        default: return nil
        }
    }

    /// The PC model to use: the remembered one if the PC still has it, else the first.
    var effectiveModel: String? {
        if let m = model, m == PCLink.qwenModelID { return lists.qwenReady ? m : lists.checkpoints.first }
        if let m = model, let t = TurboModel(rawValue: m) { return t.installed(lists) ? m : lists.checkpoints.first }
        if let m = model, lists.checkpoints.isEmpty || lists.checkpoints.contains(m) { return m }
        return lists.checkpoints.first
    }

    var enabledLoRAs: [(name: String, weight: Double)] {
        loras.keys.sorted().compactMap { (k: String) -> (name: String, weight: Double)? in
            guard lists.loras.isEmpty || lists.loras.contains(k), let w = loras[k] else { return nil }
            return (k, w)
        }
    }

    var effectiveUpscaler: String? {
        if let u = upscaler, lists.upscalers.contains(u) { return u }
        let plain: String? = lists.upscalers.first { ($0 as NSString).lastPathComponent.lowercased() == "realesrgan_x4plus.pth" }
        return plain ?? lists.upscalers.first { $0.lowercased().contains("x4plus") && !$0.lowercased().contains("anime") }
            ?? lists.upscalers.first
    }

    // MARK: Checking

    /// Test connection: GPU (GET /system_stats), then the model lists (GET /object_info).
    @discardableResult
    func test() async -> Bool {
        await test(refreshLists: true)
    }

    /// Lists (/object_info) are cached per server: read on Test connection, after a missing
    /// node / model error, or when older than 30 minutes — never before every job.
    @discardableResult
    func test(refreshLists: Bool) async -> Bool {
        guard let c = client else {
            status = .failed(isCloud ? "Add the Cloud GPU's address first (Settings › Servers)." : "Add your PC's address first, e.g. 100.101.102.103:8188.")
            lastCheck = Date()
            return false
        }
        status = .checking
        resolvedLine = await HostResolver.line(c.base.host ?? "")
        do {
            let sys = try await c.systemStats()
            status = .connected(sys)
            BigGPUMode.remember(activeKey, bytes: sys.vramBytes)
            lastCheck = Date()
            let key = activeKey
            let stale: Bool = listsAt[key].map { Date().timeIntervalSince($0) > 1800 } ?? true
            if refreshLists || stale || lists.checkpoints.isEmpty {
                if let l = try? await c.lists() {
                    lists = l
                    listsAt[key] = Date()
                }
            }
            if refreshLists {
                // Test connection: a fresh server session (re-upload avatars, warm up again).
                serverSession.removeAll()
                resetWarm(key)
                warmUp()
            }
            return true
        } catch {
            let e = error as? ComfyError
            status = .failed(e?.message ?? ComfyError.unreachableMessage)
            lastCheck = Date()
            if let d = e?.details, !d.isEmpty { lastError = d }
            return false
        }
    }

    /// Fast check for Auto (uses the 30 s cache).
    func checkReachable() async -> Bool {
        if let fresh = freshReachability { return fresh }
        return await test(refreshLists: false)
    }

    func markUnreachable(_ details: String) {
        status = .failed(ComfyError.unreachableMessage)
        lastCheck = Date()
        lastError = details
    }

    // MARK: LoRAs

    func setLoRA(_ name: String, on: Bool) {
        if on { loras[name] = loras[name] ?? 1.0 } else { loras[name] = nil }
    }

    func setLoRAWeight(_ name: String, _ weight: Double) {
        loras[name] = min(2, max(-1, (weight * 10).rounded() / 10))
    }

    /// A speed LoRA among the enabled ones (Hyper / Lightning / LCM / DMD / Turbo).
    var speedLoRA: SpeedLoRAInfo? {
        for l in enabledLoRAs {
            if let s = SpeedLoRAInfo.detect((l.name as NSString).lastPathComponent) { return s }
        }
        return nil
    }

    /// SDXL or SD 1.5, from the PC model's name (SDXL unless it says 1.5).
    static func isSDXLName(_ name: String) -> Bool {
        let n = name.lowercased()
        if n.contains("xl") || n.contains("pony") || n.contains("illustrious") || n.contains("noob") { return true }
        if n.contains("1.5") || n.contains("sd15") || n.contains("v1-5") || n.contains("sd_15") || n.contains("1_5") { return false }
        return true
    }

    // MARK: Custom workflows

    private static var workflowFolder: URL {
        let url = AppPaths.applicationSupport.appendingPathComponent("Workflows", isDirectory: true)
        AppPaths.ensureDirectory(url)
        return url
    }

    func workflowText(_ id: String) -> String? {
        try? String(contentsOf: PCLink.workflowFolder.appendingPathComponent(id + ".json"), encoding: .utf8)
    }

    /// Imports a ComfyUI API-format .json; returns an error message or nil.
    func importWorkflow(from url: URL) -> String? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "The file couldn't be read." }
        do {
            try ComfyWorkflow.validate(text)
        } catch {
            return error.localizedDescription
        }
        let id = UUID().uuidString
        do {
            try text.write(to: PCLink.workflowFolder.appendingPathComponent(id + ".json"), atomically: true, encoding: .utf8)
        } catch {
            return "Couldn't save it: \(error.localizedDescription)"
        }
        workflows.append(CustomWorkflow(id: id, name: url.deletingPathExtension().lastPathComponent))
        saveJSON(workflows, key: "pc.workflows")
        return nil
    }

    func deleteWorkflow(_ w: CustomWorkflow) {
        try? FileManager.default.removeItem(at: PCLink.workflowFolder.appendingPathComponent(w.id + ".json"))
        workflows.removeAll { $0.id == w.id }
        if activeWorkflowID == w.id { activeWorkflowID = nil }
        saveJSON(workflows, key: "pc.workflows")
    }

    var activeWorkflow: CustomWorkflow? {
        guard let id = activeWorkflowID else { return nil }
        return workflows.first { $0.id == id }
    }

    // MARK: Saving

    private func saveJSON<T: Encodable>(_ value: T, key: String) {
        if let d = try? JSONEncoder().encode(value) { UserDefaults.standard.set(d, forKey: key) }
    }

    static func loadJSON<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: d)
    }
}

// MARK: Live preview & connection (Settings › Engine)


/// Wi-Fi or cellular right now (for "Live preview from PC: Auto").
final class NetworkWatch: @unchecked Sendable {
    static let shared = NetworkWatch()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var cellular = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] (path: NWPath) in
            let cell: Bool = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
            self?.lock.lock()
            self?.cellular = cell
            self?.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "network-watch"))
    }

    var onCellular: Bool {
        lock.lock(); defer { lock.unlock() }
        return cellular
    }
}

extension PCLink {
    enum PreviewMode: String, CaseIterable {
        case on, off, auto
        var title: String {
            switch self {
            case .on: return "On"
            case .off: return "Off"
            case .auto: return "Auto"
            }
        }
    }

    var previewMode: PreviewMode {
        get { PreviewMode(rawValue: UserDefaults.standard.string(forKey: "pc.preview") ?? "") ?? .auto }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "pc.preview")
            objectWillChange.send()
        }
    }

    /// The PC's address is a Tailscale one (100.x.x.x).
    var isTailscale: Bool { (client?.base.host ?? "").hasPrefix("100.") }

    /// Live previews while sampling (Auto: off on cellular or Tailscale, on on home Wi-Fi).
    var previewsEnabled: Bool {
        switch previewMode {
        case .on: return true
        case .off: return false
        case .auto: return !isTailscale && !NetworkWatch.shared.onCellular
        }
    }

    /// "Home Wi-Fi", "Tailscale", "Tailscale · cellular"…
    var connectionLabel: String {
        let host: String = client?.base.host ?? ""
        var kind: String
        if host.hasPrefix("100.") { kind = "Tailscale" }
        else if host.hasPrefix("192.168.") || host.hasPrefix("10.") || host.hasPrefix("172.") || host.hasSuffix(".local") { kind = "Home Wi-Fi" }
        else { kind = "Internet" }
        if NetworkWatch.shared.onCellular { kind += " · cellular" }
        return kind
    }

    /// Settings › Engine › Last PC error: newest line first, the last 10 kept.
    func logPC(_ line: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let entry = "[\(f.string(from: Date()))] " + line
        let old: [String] = (lastError ?? "").components(separatedBy: "\n\n").filter { !$0.isEmpty }
        lastError = ([entry] + old.prefix(9)).joined(separator: "\n\n")
    }
}
