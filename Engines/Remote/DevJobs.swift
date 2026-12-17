import Foundation

/// Every kind of ComfyUI job the app sends (app fix › Workflows).
enum DevJobKind: String, CaseIterable, Codable {
    case textToImage, edit, extend, avatar, chatPicture, chatEdit, qwenGenerate, qwenEdit, zImage, krea, upscale, wan, ltx

    var title: String {
        switch self {
        case .textToImage: return "SDXL text-to-image (Imagine, Remix)"
        case .edit: return "SDXL edit / repaint (Edit Picture)"
        case .extend: return "SDXL extend"
        case .avatar: return "Avatar options"
        case .chatPicture: return "Chat picture (SDXL)"
        case .chatEdit: return "Chat edit / remix (SDXL img2img)"
        case .qwenGenerate: return "Qwen Image text-to-image"
        case .qwenEdit: return "Qwen edit"
        case .zImage: return "Z-Image Turbo (new and edit)"
        case .krea: return "Krea 2 Turbo (new and edit)"
        case .upscale: return "Upscale"
        case .wan: return "Wan video"
        case .ltx: return "LTX video"
        }
    }

    var ruleID: String { "workflow." + rawValue }
    var isVideo: Bool { self == .wan || self == .ltx }
}

/// Workflow overrides: an edited JSON template replaces the app's graph for its kind.
enum DevJobs {
    /// The graph to send: the edited template filled in, or the app's own graph.
    /// The app's graph is remembered as the "original" shown in app fix.
    static func prepare(_ built: [String: Any], kind: DevJobKind, values: [String: Any]) -> (graph: [String: Any], note: String?) {
        DevOriginals.save(kind, graph: built, values: values)
        guard let text = RulesStore.shared.override(kind.ruleID) else { return (built, nil) }
        var all: [String: Any] = nodeValues(built)
        for (k, v) in values { all[k] = v }
        guard let filled = fill(text, values: all) else {
            return (built, "Workflow override “\(kind.title)” isn't valid ComfyUI JSON — the app's own graph was used")
        }
        return (filled, "Workflow override used: " + kind.title)
    }

    /// {{node.input}} for every plain value of the app's graph (e.g. {{6.seed}}).
    static func nodeValues(_ graph: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (id, value) in graph {
            guard let node = value as? [String: Any], let inputs = node["inputs"] as? [String: Any] else { continue }
            for (name, v) in inputs where v is String || v is NSNumber {
                out[id + "." + name] = v
            }
        }
        return out
    }

    /// Parses the template and replaces "{{name}}" strings (a whole-string placeholder keeps
    /// the value's type, so "{{seed}}" becomes a number). nil = not a ComfyUI API graph.
    static func fill(_ text: String, values: [String: Any]) -> [String: Any]? {
        guard let d = text.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              obj.values.allSatisfy({ (v: Any) -> Bool in ((v as? [String: Any])?["class_type"] as? String) != nil }) else {
            return nil
        }
        return replace(obj, values: values) as? [String: Any]
    }

    private static func replace(_ any: Any, values: [String: Any]) -> Any {
        if let s = any as? String {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("{{"), t.hasSuffix("}}"), t.count > 4 {
                let key = String(t.dropFirst(2).dropLast(2))
                if let v = values[key] { return v }
            }
            var out: String = s
            guard out.contains("{{") else { return s }
            for (k, v) in values where out.contains("{{" + k + "}}") {
                out = out.replacingOccurrences(of: "{{" + k + "}}", with: "\(v)")
            }
            return out
        }
        if let dict = any as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, v) in dict { out[k] = replace(v, values: values) }
            return out
        }
        if let arr = any as? [Any] {
            return arr.map { (v: Any) -> Any in replace(v, values: values) }
        }
        return any
    }

    /// The app's graph turned into a template: its prompt, negative, seed, size, steps… as {{names}}.
    static func template(from graph: [String: Any], values: [String: Any]) -> String {
        var g: [String: Any] = [:]
        for (id, value) in graph {
            guard var node = value as? [String: Any], let inputs = node["inputs"] as? [String: Any] else { g[id] = value; continue }
            var newInputs: [String: Any] = inputs
            for (name, v) in inputs {
                if let key = placeholder(input: name, value: v, values: values) { newInputs[name] = "{{" + key + "}}" }
            }
            node["inputs"] = newInputs
            g[id] = node
        }
        return pretty(g)
    }

    private static func placeholder(input: String, value: Any, values: [String: Any]) -> String? {
        if let s = value as? String, !s.isEmpty {
            for key in ["prompt", "negative", "image", "mask", "face", "model", "instruction"] {
                if let v = values[key] as? String, v == s { return key }
            }
            return nil
        }
        guard let n = value as? NSNumber else { return nil }
        let byInput: [String: String] = ["seed": "seed", "noise_seed": "seed", "steps": "steps", "cfg": "cfg",
                                         "width": "width", "height": "height", "denoise": "denoise"]
        guard let key = byInput[input], let v = values[key] as? NSNumber, v.doubleValue == n.doubleValue else { return nil }
        return key
    }

    static func pretty(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    /// Validate: JSON, ComfyUI API format, placeholders, and every model name on the server.
    @MainActor
    static func validate(_ text: String, kind: DevJobKind?) -> [String] {
        var problems: [String] = []
        guard let d = text.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            return ["Not valid JSON (check commas, quotes and brackets)."]
        }
        if obj["nodes"] is [Any] { return ["This is a ComfyUI UI workflow. In ComfyUI use Workflow › Export (API)."] }
        for (id, v) in obj {
            guard let node = v as? [String: Any], node["class_type"] is String, node["inputs"] is [String: Any] else {
                problems.append("Node \(id) needs \"class_type\" and \"inputs\".")
                continue
            }
        }
        let known: Set<String> = ["prompt", "negative", "seed", "width", "height", "steps", "cfg", "denoise", "sampler",
                                  "scheduler", "model", "image", "mask", "face", "instruction", "frames", "fps"]
        let unknown: [String] = placeholders(in: text).filter { (p: String) -> Bool in !known.contains(p) && !p.contains(".") }
        if !unknown.isEmpty { problems.append("Unknown placeholders: " + unknown.map { "{{" + $0 + "}}" }.joined(separator: ", ")) }
        let pc = PCLink.shared
        if let miss = ComfyModelCheck.firstMissing(obj, lists: pc.lists) {
            problems.append("“\(miss.name)” isn't in \(pc.serverName)'s list for \(miss.loader).")
        }
        return problems
    }

    static func placeholders(in text: String) -> [String] {
        var out: [String] = []
        var rest: Substring = Substring(text)
        while let a = rest.range(of: "{{") {
            let after = rest[a.upperBound...]
            guard let b = after.range(of: "}}") else { break }
            let name = String(after[..<b.lowerBound])
            if !out.contains(name) { out.append(name) }
            rest = after[b.upperBound...]
        }
        return out
    }

    /// Placeholder values of a picture job.
    static func values(_ j: ComfyJobSpec) -> [String: Any] {
        var v: [String: Any] = ["prompt": j.positive, "negative": j.negative, "seed": Int(j.seed), "width": j.width,
                                "height": j.height, "steps": j.steps, "cfg": j.cfg, "denoise": j.denoise,
                                "sampler": j.sampler, "scheduler": j.scheduler, "model": j.model]
        if let i = j.imageName { v["image"] = i }
        if let m = j.maskName { v["mask"] = m }
        if let f = j.faceRefName { v["face"] = f }
        return v
    }
}

// MARK: The app's last graph per kind (the "original" shown in app fix)

enum DevOriginals {
    static var folder: URL { AppPaths.applicationSupport.appendingPathComponent("DevOriginals", isDirectory: true) }

    static func save(_ kind: DevJobKind, graph: [String: Any], values: [String: Any]) {
        let record: [String: Any] = ["graph": graph, "values": values.filter { JSONSerialization.isValidJSONObject([$0.value]) }]
        guard JSONSerialization.isValidJSONObject(record), let d = try? JSONSerialization.data(withJSONObject: record) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? d.write(to: folder.appendingPathComponent(kind.rawValue + ".json"), options: .atomic)
    }

    /// The last graph the app built for this kind, as an editable template (nil = none sent yet).
    static func template(_ kind: DevJobKind) -> String? {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent(kind.rawValue + ".json")),
              let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let graph = obj["graph"] as? [String: Any] else { return nil }
        return DevJobs.template(from: graph, values: (obj["values"] as? [String: Any]) ?? [:])
    }
}

// MARK: What was sent (Info › Edit & resend)

/// One sent job: the exact graph and the pictures it uploaded (kept on the phone so the job
/// can be sent again after the server deleted them).
struct SentJob: Codable {
    var kind: DevJobKind
    var graphJSON: String
    /// Server upload name → local file name (in SentJobStore.folder).
    var uploads: [String: String]
    var date: Date
}

final class SentJobStore: @unchecked Sendable {
    static let shared = SentJobStore()
    private let lock = NSLock()
    /// The latest uploads (name → PNG), matched to the graph when the job starts.
    private var recentUploads: [(name: String, data: Data)] = []
    private var current: SentJob?

    static var folder: URL { AppPaths.applicationSupport.appendingPathComponent("SentJobs", isDirectory: true) }

    func noteUpload(name: String, data: Data) {
        lock.lock(); defer { lock.unlock() }
        recentUploads.append((name, data))
        if recentUploads.count > 6 { recentUploads.removeFirst(recentUploads.count - 6) }
    }

    /// Called right before a job is queued.
    func begin(_ kind: DevJobKind, graph: [String: Any]) {
        var uploads: [String: String] = [:]
        let names: [String] = SentJobStore.loadImageNames(graph)
        lock.lock()
        let recent = recentUploads
        lock.unlock()
        try? FileManager.default.createDirectory(at: SentJobStore.folder, withIntermediateDirectories: true)
        for n in names {
            guard let hit = recent.last(where: { $0.name == n }) else { continue }
            let file = UUID().uuidString + ".png"
            if (try? hit.data.write(to: SentJobStore.folder.appendingPathComponent(file), options: .atomic)) != nil {
                uploads[n] = file
            }
        }
        let job = SentJob(kind: kind, graphJSON: DevJobs.pretty(graph), uploads: uploads, date: Date())
        lock.lock(); current = job; lock.unlock()
    }

    /// The saved picture / video `id` was made by the current job.
    func attachCurrent(to id: String) {
        lock.lock(); let job = current; lock.unlock()
        guard let j = job, let d = try? JSONEncoder().encode(j) else { return }
        try? d.write(to: SentJobStore.recordURL(id), options: .atomic)
    }

    func job(for id: String) -> SentJob? {
        guard let d = try? Data(contentsOf: SentJobStore.recordURL(id)) else { return nil }
        return try? JSONDecoder().decode(SentJob.self, from: d)
    }

    static func recordURL(_ id: String) -> URL {
        let safe = id.replacingOccurrences(of: "/", with: "_")
        return folder.appendingPathComponent("job-" + safe + ".json")
    }

    static func loadImageNames(_ graph: [String: Any]) -> [String] {
        graph.values.compactMap { (v: Any) -> String? in
            guard let node = v as? [String: Any], let cls = node["class_type"] as? String,
                  cls == "LoadImage" || cls == "LoadImageMask",
                  let inputs = node["inputs"] as? [String: Any] else { return nil }
            return inputs["image"] as? String
        }
    }
}
