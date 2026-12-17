import Foundation
import UIKit

/// One editable value of a graph (Info › Edit & resend › Fields).
struct DevField: Identifiable, Hashable {
    var id: String { node + "." + input }
    let node: String
    let nodeClass: String
    let input: String
    var value: String
    let isNumber: Bool
    let isBool: Bool
}

/// Reading and changing a graph's prompts and values (the JSON text is the one source).
enum DevGraphEdit {
    static func parse(_ text: String) -> [String: Any]? {
        guard let d = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    /// The node and input holding the positive / negative text (followed from the sampler).
    static func textTarget(_ graph: [String: Any], link: String) -> (node: String, input: String)? {
        let ids: [String] = graph.keys.sorted { (a: String, b: String) -> Bool in (Int(a) ?? 0) < (Int(b) ?? 0) }
        for id in ids {
            guard let node = graph[id] as? [String: Any], let inputs = node["inputs"] as? [String: Any],
                  let l = inputs[link] as? [Any], let target = l.first as? String,
                  let t = graph[target] as? [String: Any], let ti = t["inputs"] as? [String: Any] else { continue }
            for key in ["text", "prompt", "instruction"] where ti[key] is String { return (target, key) }
        }
        return nil
    }

    static func text(_ graph: [String: Any], link: String) -> String {
        guard let t = textTarget(graph, link: link), let node = graph[t.node] as? [String: Any],
              let inputs = node["inputs"] as? [String: Any] else { return "" }
        return (inputs[t.input] as? String) ?? ""
    }

    /// Every plain value (prompts excluded), node by node.
    static func fields(_ graph: [String: Any]) -> [DevField] {
        let skip: [String] = [textTarget(graph, link: "positive"), textTarget(graph, link: "negative")]
            .compactMap { $0 }.map { $0.node + "." + $0.input }
        let ids: [String] = graph.keys.sorted { (a: String, b: String) -> Bool in (Int(a) ?? 0) < (Int(b) ?? 0) }
        var out: [DevField] = []
        for id in ids {
            guard let node = graph[id] as? [String: Any], let inputs = node["inputs"] as? [String: Any] else { continue }
            let cls: String = (node["class_type"] as? String) ?? "node"
            for name in inputs.keys.sorted() where !skip.contains(id + "." + name) {
                if let s = inputs[name] as? String {
                    out.append(DevField(node: id, nodeClass: cls, input: name, value: s, isNumber: false, isBool: false))
                } else if let n = inputs[name] as? NSNumber {
                    let isBool: Bool = CFGetTypeID(n) == CFBooleanGetTypeID()
                    out.append(DevField(node: id, nodeClass: cls, input: name, value: isBool ? (n.boolValue ? "true" : "false") : n.stringValue,
                                        isNumber: !isBool, isBool: isBool))
                }
            }
        }
        return out
    }

    /// Sets one value and returns the new JSON text (nil = the text isn't valid JSON).
    static func set(_ text: String, node: String, input: String, value: Any) -> String? {
        guard var g = parse(text), var n = g[node] as? [String: Any], var inputs = n["inputs"] as? [String: Any] else { return nil }
        inputs[input] = value
        n["inputs"] = inputs
        g[node] = n
        return DevJobs.pretty(g)
    }

    static func setText(_ text: String, link: String, value: String) -> String? {
        guard let g = parse(text), let t = textTarget(g, link: link) else { return nil }
        return set(text, node: t.node, input: t.input, value: value)
    }

    /// A field's typed value ("12" → 12, "0.5" → 0.5, "true" → true).
    static func typed(_ f: DevField, _ s: String) -> Any {
        if f.isBool { return s.lowercased() == "true" || s == "1" }
        if f.isNumber {
            if let i = Int(s) { return i }
            if let d = Double(s) { return d }
        }
        return s
    }
}

/// Sends an edited job exactly as given (Info › Edit & resend) and saves the result next to
/// the original. The pictures it needs are uploaded again from the phone.
@MainActor
final class DevResend: ObservableObject {
    @Published var status: String = ""
    @Published var busy: Bool = false
    private var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        task = nil
        busy = false
        status = "Stopped."
    }

    func send(graphText: String, job: SentJob, picture: GalleryItem?, video: VideoItem?) {
        guard let graph = DevGraphEdit.parse(graphText) else {
            status = "The JSON isn't valid — fix it first (Validate shows where to look)."
            return
        }
        guard let client = PCLink.shared.client else {
            status = "No server is connected (Settings › Servers)."
            return
        }
        busy = true
        status = "Sending…"
        task = Task { [weak self] in
            await self?.run(graph, client: client, job: job, picture: picture, video: video)
        }
    }

    private func run(_ graph0: [String: Any], client: ComfyClient, job: SentJob, picture: GalleryItem?, video: VideoItem?) async {
        let cloud: Bool = PCLink.shared.isCloud
        var cleanup = CleanupJob()
        let started = Date()
        do {
            var graph: [String: Any] = graph0
            // The pictures the job used (the server deleted them): upload them again.
            for name in SentJobStore.loadImageNames(graph) {
                guard let file = job.uploads[name],
                      let data = try? Data(contentsOf: SentJobStore.folder.appendingPathComponent(file)) else { continue }
                status = "Uploading the picture…"
                let fresh: String = try await client.uploadRetrying(png: data, name: "maceit-resend-" + String(UUID().uuidString.prefix(8)).lowercased() + ".png",
                                                                    temp: cloud)
                cleanup.addUpload(fresh)
                graph = DevResend.rename(graph, from: name, to: fresh)
            }
            if cloud && !job.kind.isVideo { graph = ComfyWorkflow.toTemp(graph) }
            SentJobStore.shared.begin(job.kind, graph: graph)
            status = "Running on \(PCLink.shared.serverName)…"
            let result: ComfyRunResult = try await client.runJob(graph, previews: false) { [weak self] (e: ComfyEvent) in
                Task { @MainActor in self?.event(e) }
            }
            cleanup.addPrompt(result.promptID)
            for f in result.files { cleanup.add(f) }
            guard let file = result.files.first else { throw ComfyError(kind: .bad, message: "Nothing came back.") }
            status = "Downloading…"
            let newID: String
            if let v = video {
                let data: Data = try await client.download(file, timeout: 300)
                newID = try await saveVideo(data, file: file, like: v)
            } else {
                let data: Data = try await ComfyClient.original(client, file)
                newID = try await savePicture(data, graph: graph, like: picture, seconds: Date().timeIntervalSince(started))
            }
            SentJobStore.shared.attachCurrent(to: newID)
            if cloud { await ServerCleanup.shared.finish(cleanup, client: client, ids: [newID]) }
            status = String(format: "Done in %.0f s — saved next to the original.", Date().timeIntervalSince(started))
        } catch is CancellationError {
            await client.interrupt()
            status = "Stopped."
        } catch let e as ComfyError {
            status = e.message
        } catch {
            status = error.localizedDescription
        }
        busy = false
    }

    private func event(_ e: ComfyEvent) {
        if case .progress(let s, let t) = e { status = "Running… step \(s)/\(t)" }
    }

    private func savePicture(_ data: Data, graph: [String: Any], like item: GalleryItem?, seconds: Double) async throws -> String {
        guard let image = UIImage(data: data)?.cgImage else { throw ComfyError(kind: .bad, message: "The picture couldn't be read.") }
        guard let gallery = ChatController.shared.previewGallery, let source = item else {
            throw ComfyError(kind: .bad, message: "The Gallery isn't ready.")
        }
        var m: ImageMetadata = source.metadata
        let pos: String = DevGraphEdit.text(graph, link: "positive")
        let neg: String = DevGraphEdit.text(graph, link: "negative")
        if !pos.isEmpty { m.prompt = pos; m.finalPrompt = pos }
        m.negativePrompt = neg
        m.finalNegativePrompt = neg
        m.width = image.width
        m.height = image.height
        m.createdAt = Date()
        m.durationSeconds = seconds
        if let seed = DevResend.firstNumber(graph, inputs: ["seed", "noise_seed"]) { m.seed = UInt32(truncatingIfNeeded: seed) }
        let saved: GalleryItem = try await gallery.add(image: image, metadata: m, original: nil)
        return saved.id
    }

    private func saveVideo(_ data: Data, file: ComfyFile, like v: VideoItem) async throws -> String {
        let ext: String = (file.filename as NSString).pathExtension.isEmpty ? "mp4" : (file.filename as NSString).pathExtension
        let url: URL = VideoStore.folder.appendingPathComponent(UUID().uuidString + "." + ext)
        try data.write(to: url)
        var item: VideoItem = v
        item.id = UUID().uuidString
        item.fileName = url.lastPathComponent
        item.createdAt = Date()
        item.seconds = await VideoFrames.duration(url)
        item.previousFileName = nil
        item.previousSeconds = nil
        VideoStore.shared.add(item)
        return "video-" + item.id
    }

    static func rename(_ graph: [String: Any], from: String, to: String) -> [String: Any] {
        var g = graph
        for (id, value) in graph {
            guard var node = value as? [String: Any], var inputs = node["inputs"] as? [String: Any],
                  (inputs["image"] as? String) == from else { continue }
            inputs["image"] = to
            node["inputs"] = inputs
            g[id] = node
        }
        return g
    }

    static func firstNumber(_ graph: [String: Any], inputs names: [String]) -> Int? {
        for value in graph.values {
            guard let node = value as? [String: Any], let inputs = node["inputs"] as? [String: Any] else { continue }
            for n in names { if let v = inputs[n] as? NSNumber { return v.intValue } }
        }
        return nil
    }
}
