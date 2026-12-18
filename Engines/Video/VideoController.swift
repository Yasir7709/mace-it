import Foundation
import UIKit
import AVFoundation

/// One video request (Animate a picture, or Extend a video).
struct VideoJob: Identifiable {
    enum Kind: Equatable {
        case animate
        case extend(videoID: String)
    }

    let id = UUID()
    var kind: Kind
    /// Animate: the picture file (the first frame).
    var sourceImage: URL?
    var sourceImageID: String?
    /// Empty = automatic (see VideoSettings.emptyPrompt).
    var prompt: String
    var settings: VideoSettings
    var character: ChatCharacter?
    var conversationID: UUID?
    /// The chat message the video belongs to (bubble), nil for the Gallery.
    var entryID: UUID?
    /// Chat history for automatic prompts.
    var history: [String] = []
}

/// "Animate" sheet / "Extend" sheet requests (shown from the root view).
struct AnimateRequest: Identifiable {
    let id = UUID()
    var imageURL: URL
    var imageID: String?
    var character: ChatCharacter?
    var conversationID: UUID?
    var entryID: UUID?
    var history: [String] = []
    /// "Make another": the prompt to start with.
    var prompt: String = ""
}

/// Videos run on the Cloud GPU, one at a time, in the background (the app stays usable).
/// The chat model leaves the GPU before a video and comes back after the last one.
@MainActor
final class VideoController: ObservableObject {
    static let shared = VideoController()

    @Published private(set) var queue: [VideoJob] = []
    @Published private(set) var active: VideoJob?
    /// "Writing the prompt…", "Stage 1 · 5/8", "Stage 2 · 2/3", "Decoding…", "Downloading…"
    @Published private(set) var stage: String = ""
    @Published private(set) var progress: Double = 0
    @Published private(set) var startedAt: Date?
    @Published var animateRequest: AnimateRequest?
    @Published var extendRequest: VideoItem?
    /// The video that just finished ("Video ready" banner).
    @Published var justFinished: VideoItem?
    /// The prompt last written automatically for a job (shown in the sheet afterwards).
    @Published private(set) var writtenPrompts: [UUID: String] = [:]
    /// Last automatic prompt per picture / video (the sheet shows it for "Make another").
    @Published private(set) var lastPromptForSource: [String: String] = [:]

    private var currentPart = 0
    private var totalParts = 1
    private var phase: Phase = .other
    private var lastEventAt = Date()
    private var serverStarted = false
    /// Privacy: what the running video job left on the Cloud GPU.
    private var videoCleanup = CleanupJob()
    /// Chat messages / pictures waiting for the video (they run after; /free only then).
    @Published private(set) var waiting: Int = 0
    /// The chat model was unloaded for a video ("Loading chat…" on the next message).
    var chatUnloaded = false
    /// Time per stage of the running job (Info), and the stage being timed.
    private(set) var stageTimes: [(String, Double)] = []
    private var stageMark: (name: String, at: Date)?
    /// Called when the last video finished (the picture queue starts again).
    var onIdle: (() -> Void)?
    /// The running job's ComfyUI prompt id and video model (Cancel, progress).
    private(set) var activePromptID: String?
    @Published private(set) var activeEngine: VideoEngine = .wan
    private var runner: Task<Void, Never>?

    private init() {}

    /// Video needs the Cloud GPU.
    var available: Bool { PCLink.shared.isCloud }
    /// A video is being made or waiting (chat messages wait meanwhile).
    var isBusy: Bool { active != nil || !queue.isEmpty }

    /// Position in the queue (1 = next) for a chat message's bubble.
    func queuePosition(entry: UUID) -> Int? {
        guard let i = queue.firstIndex(where: { $0.entryID == entry }) else { return nil }
        return i + 1
    }

    func isActive(entry: UUID) -> Bool { active?.entryID == entry }

    /// The running or waiting job of a chat message.
    func job(entry: UUID) -> VideoJob? {
        if let a = active, a.entryID == entry { return a }
        return queue.first { $0.entryID == entry }
    }

    func enqueue(_ job: VideoJob) {
        guard available else {
            PopupCenter.shared.notice("Needs Cloud GPU", message: "Videos are made on the Cloud GPU. Pick it in Settings › Servers.")
            return
        }
        queue.append(job)
        if let e = job.entryID { markEntry(e, pending: true, note: nil) }
        startNext()
    }

    /// Cancel by job: out of the queue, or the running one is interrupted on the server.
    func cancel(job id: UUID) {
        if let e = queue.first(where: { $0.id == id })?.entryID ?? (active?.id == id ? active?.entryID : nil) {
            cancel(entry: e)
            return
        }
        queue.removeAll { $0.id == id }
        if active?.id == id {
            stopActiveOnServer()
            runner?.cancel()
        }
    }

    /// Stops the running job on the server: still waiting → POST /queue delete; running →
    /// POST /interrupt.
    private func stopActiveOnServer() {
        guard let s = PCLink.shared.activeServer, let c = ComfyClient(address: s.comfyAddress) else { return }
        let id: String? = activePromptID
        let running: Bool = serverStarted
        Task.detached {
            if let p = id, !running {
                await c.deleteFromQueue(p)
            } else {
                await c.interrupt()
            }
        }
    }

    func cancel(entry: UUID) {
        queue.removeAll { $0.entryID == entry }
        if active?.entryID == entry {
            stopActiveOnServer()
            runner?.cancel()
        }
        markEntry(entry, pending: false, note: "The video was stopped.")
    }

    private func startNext() {
        guard active == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        active = job
        startedAt = Date()
        progress = 0.02
        stage = "Getting ready…"
        currentPart = 0
        totalParts = job.settings.engine == .wan ? job.settings.wanParts : 1
        phase = .other
        activeEngine = job.settings.engine
        runner = Task { [weak self] in
            await self?.run(job)
        }
    }

    // MARK: Running one job

    private func run(_ job: VideoJob) async {
        let started = Date()
        do {
            guard let server = PCLink.shared.activeServer, let client = ComfyClient(address: server.comfyAddress) else {
                throw VideoError.failed("Pick the Cloud GPU in Settings › Servers.")
            }
            var settings = job.settings
            // LoRAs removed from the server (e.g. the LTX Oral Suite) are left out, never sent.
            let onServer: [String] = VideoLoRAList.shared.files.isEmpty ? PCLink.shared.lists(for: server.id).loras
                : VideoLoRAList.shared.files
            if !onServer.isEmpty {
                settings.videoLoRAs = settings.videoLoRAs.filter { (e: (key: String, value: Double)) -> Bool in onServer.contains(e.key) }
            }
            var existing: VideoItem? = nil
            if case .extend(let vid) = job.kind {
                existing = VideoStore.shared.item(vid)
                if let e = existing {
                    // Same model / size / fps / sound / seed mode as the original.
                    settings.engine = e.settings.engine
                    settings.fps = e.fps
                    settings.sound = e.sound
                    settings.megapixels = e.settings.megapixels
                    settings.randomSeed = e.settings.randomSeed
                    settings.fixedSeed = e.settings.fixedSeed
                }
            }
            videoCleanup = CleanupJob()
            await ServerCleanup.shared.flush(client)
            let engine: VideoEngine = settings.engine
            activeEngine = engine
            // 1) The first frame: the picture, or the video's exact last frame.
            stage = "Preparing the first frame…"
            let frame: CGImage = try await firstFrame(job, existing: existing)
            // 2) The prompt: written / improved by the chat model BEFORE it leaves the GPU.
            resetStages()
            mark("Prompt writing")
            let written = await writePrompt(job, settings: settings, frame: frame, existing: existing, engine: engine)
            // 3) The chat model leaves the GPU (the video models and the chat model don't fit together).
            // Every model Ollama has loaded leaves, and /api/ps is empty before the job is queued.
            // Big GPU mode (80 GB+): everything stays loaded, nothing is unloaded.
            let big: Bool = BigGPUMode.isOn(server.id)
            if !big {
                stage = "Unloading chat model…"
                mark("Freeing the GPU")
            }
            var freed: (seconds: Double, models: [String]) = (0, [])
            if !big { freed = await VideoPromptWriter.freeGPU() }
            let unloadTime: Double = freed.seconds
            chatUnloaded = !big
            // 4) Make it: LTX in one job; Wan in 5 s parts from the last frame, joined on the phone.
            let made: (clip: URL, seeds: (UInt32, UInt32), strength: Double, reason: String, timing: String)
            if engine == .wan {
                made = try await runWan(job, settings: settings, frame: frame, prompt: written.prompt, client: client, server: server)
            } else {
                made = try await runLTX(job, settings: settings, frame: frame, written: written, existing: existing,
                                        client: client, server: server)
            }
            mark(nil)
            let total: Double = Date().timeIntervalSince(started)
            _ = unloadTime
            let timing = stageSummary(total: total) + (freed.models.isEmpty ? "" : "\nUnloaded from Ollama: " + freed.models.joined(separator: ", "))
                + "\n" + made.timing
            VideoTimeStats.record(total, engine: engine, quality: settings.qualityName, duration: settings.duration)
            var part = VideoPart(prompt: written.prompt, automatic: written.automatic, seed1: made.seeds.0, seed2: made.seeds.1,
                                 seconds: settings.duration, strength: made.strength, timing: timing,
                                 totalSeconds: Date().timeIntervalSince(started))
            part.userPrompt = written.userPrompt
            part.strengthReason = made.reason
            part.triggerWords = written.triggers
            part.promptSource = written.source
            part.loras = settings.loras(for: engine).map { (l: (name: String, strength: Double)) -> String in
                PCLink.displayName(l.name) + " " + String(format: "%.2f", l.strength)
            }
            if engine == .wan { settings.fps = WanWorkflow.fps; settings.sound = false }
            let item: VideoItem = try await save(clip: made.clip, part: part, job: job, existing: existing, settings: settings, frame: frame)
            // Saved on the phone: every file and prompt of the whole job leaves the Cloud GPU.
            await ServerCleanup.shared.finish(videoCleanup, client: client, ids: ["v:" + item.id])
            if let e = job.entryID { attach(item.id, to: e) }
            justFinished = item
            CloudCostReminder.shared.touch()
        } catch is CancellationError {
            if let e = job.entryID { markEntry(e, pending: false, note: "The video was stopped.") }
        } catch {
            if Task.isCancelled {
                if let e = job.entryID { markEntry(e, pending: false, note: "The video was stopped.") }
            } else {
                let message: String = (error as? ComfyError)?.message ?? error.localizedDescription
                if let e = job.entryID { markEntry(e, pending: false, note: message) }
                PopupCenter.shared.notice("The video couldn't be made", message: message)
            }
        }
        active = nil
        stage = ""
        progress = 0
        startedAt = nil
        activePromptID = nil
        if queue.isEmpty {
            await afterLastVideo()
        }
        startNext()
        if !isBusy { onIdle?() }
    }

    private struct WrittenPrompt {
        var prompt: String
        var userPrompt: String
        var automatic: Bool
        var useEnhancer: Bool
        var motion: String?
        var triggers: [String] = []
        /// "written by chat model" / "your text" / "fallback (reason)".
        var source: String = "your text"
    }

    /// Empty prompt → written from the picture; otherwise "Improve my video prompt".
    private func writePrompt(_ job: VideoJob, settings: VideoSettings, frame: CGImage, existing: VideoItem?,
                             engine: VideoEngine) async -> WrittenPrompt {
        let typed: String = job.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        var w = WrittenPrompt(prompt: typed, userPrompt: typed, automatic: false, useEnhancer: false, motion: nil)
        let wantsWrite: Bool = typed.isEmpty ? settings.emptyPrompt == .writeFromPicture : settings.improve
        if typed.isEmpty && settings.emptyPrompt == .ltxEnhancer { w.useEnhancer = engine == .ltx }
        if wantsWrite {
            stage = "Writing prompt…"
            let writeStart = Date()
            if let r = await VideoPromptWriter.compose(image: frame, idea: typed, character: job.character,
                                                       history: job.history, previous: existing?.lastPrompt, engine: engine),
               !r.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                w.prompt = r.prompt
                w.motion = r.motion
                w.automatic = true
                w.source = "written by chat model"
            } else {
                let why: String = Date().timeIntervalSince(writeStart) > 100 ? "the chat model timed out" : "the chat model didn't answer"
                w.source = typed.isEmpty ? "fallback (" + why + ")" : "your text (" + why + ")"
            }
        }
        // Never an empty prompt: your text, else a simple motion prompt from the picture's prompt.
        if w.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            w.prompt = VideoController.fallbackPrompt(job, engine: engine)
            if w.source == "your text" { w.source = "fallback (no prompt)" }
        }
        // First-frame strength "auto": the motion of the final prompt when the writer gave none.
        if w.motion == nil { w.motion = VideoController.motion(of: w.prompt) }
        // Trigger words of the LoRAs that are on: NSFW-22 → "nsfwsks"; others from the Best
        // settings finder (cached). Added at the start; Info lists them.
        var triggers: [String] = []
        for l in settings.loras(for: engine) {
            let file = (l.name as NSString).lastPathComponent
            if file.lowercased().contains("nsfw-22") {
                triggers.append("nsfwsks")
            } else if let b = BestSettingsStore.cached(file) {
                triggers.append(contentsOf: b.triggerWords)
            }
        }
        var seen: Set<String> = []
        triggers = triggers.filter { (t: String) -> Bool in
            let k = t.lowercased()
            if seen.contains(k) || w.prompt.lowercased().contains(k) { return false }
            seen.insert(k)
            return true
        }
        if !triggers.isEmpty { w.prompt = triggers.joined(separator: ", ") + ", " + w.prompt }
        w.triggers = triggers
        if w.automatic {
            writtenPrompts[job.id] = w.prompt
            if let src = job.sourceImageID ?? existing?.id { lastPromptForSource[src] = w.prompt }
        }
        return w
    }

    private func runLTX(_ job: VideoJob, settings: VideoSettings, frame: CGImage, written: WrittenPrompt, existing: VideoItem?,
                        client: ComfyClient, server: RemoteServer)
        async throws -> (clip: URL, seeds: (UInt32, UInt32), strength: Double, reason: String, timing: String) {
        stage = "Checking the Cloud GPU…"
        let aspect: String = try await LTXServerCheck.shared.check(client, key: server.id, width: frame.width, height: frame.height,
                                                                   loras: settings.loras(for: .ltx).map { $0.name })
        guard let png = UIImage(cgImage: frame).pngData() else { throw VideoError.failed("The first frame couldn't be prepared.") }
        mark("Upload")
        let name = try await client.uploadRetrying(png: png, name: "maceit-frame-" + String(UUID().uuidString.prefix(8)).lowercased() + ".png",
                                                   temp: true)
        videoCleanup.addUpload(name)
        let seed1: UInt32 = settings.randomSeed ? UInt32.random(in: 1...UInt32.max) : UInt32(max(1, settings.fixedSeed))
        let seed2: UInt32 = settings.randomSeed ? UInt32.random(in: 1...UInt32.max) : seed1 &+ 1
        // First-frame strength: Auto from the motion (small 0.7, big 0.45), or the manual value.
        var strength: Double = existing != nil ? settings.extendStrength : settings.strength
        var reason: String = existing != nil ? "extend" : "manual"
        if existing == nil, settings.strengthAuto, let m = written.motion {
            strength = m == "big" ? 0.45 : 0.7
            reason = "auto: " + m + " motion"
        } else if existing == nil, settings.strengthAuto {
            reason = "auto: motion unknown, manual value"
        }
        // app fix › LTX templates and workflow.
        let ltxPrompt: String = DevPromptTemplates.apply(key: "ltx", positive: written.prompt, negative: "", facts: nil,
                                                         userText: job.prompt).positive
        let ltx = LTXJob(imageName: name, aspectOption: aspect, prompt: ltxPrompt, useEnhancer: written.useEnhancer,
                         settings: settings, strength: strength, seed1: seed1, seed2: seed2)
        let ltxGraph: [String: Any] = DevJobs.prepare(LTXWorkflow.graph(ltx), kind: .ltx,
                                                      values: ["prompt": ltxPrompt, "image": name, "seed": Int(seed1)]).graph
        SentJobStore.shared.begin(.ltx, graph: ltxGraph)
        let out = try await send(ltxGraph, client: client, part: 0, parts: 1)
        return (out.clip, (seed1, seed2), strength, reason, out.timing)
    }

    private func runWan(_ job: VideoJob, settings: VideoSettings, frame: CGImage, prompt: String, client: ComfyClient,
                        server: RemoteServer)
        async throws -> (clip: URL, seeds: (UInt32, UInt32), strength: Double, reason: String, timing: String) {
        stage = "Checking the Cloud GPU…"
        let loras = settings.loras(for: .wan)
        try await LTXServerCheck.shared.checkWan(client, key: server.id, loras: loras.map { $0.name })
        let size = WanWorkflow.size(width: frame.width, height: frame.height)
        let parts: Int = settings.wanParts
        let seed: UInt32 = settings.randomSeed ? UInt32.random(in: 1...UInt32.max) : UInt32(max(1, settings.fixedSeed))
        var joined: URL? = nil
        var current: CGImage = frame
        var timings: [String] = []
        for p in 0..<parts {
            if Task.isCancelled { throw CancellationError() }
            if p > 0, let last = joined, let f = await VideoFrames.lastFrame(last) { current = f }
            guard let png = UIImage(cgImage: current).pngData() else { throw VideoError.failed("The first frame couldn't be prepared.") }
            mark("Upload")
            let name = try await client.uploadRetrying(png: png, name: "maceit-wan-" + String(UUID().uuidString.prefix(8)).lowercased() + ".png",
                                                       temp: true)
            videoCleanup.addUpload(name)
            // app fix › Wan templates and workflow.
            let wanText: (positive: String, negative: String) = DevPromptTemplates.apply(key: "wan", positive: prompt,
                                                                                         negative: settings.wanValues.negative,
                                                                                         facts: nil, userText: job.prompt)
            var wanValues = settings.wanValues
            wanValues.negative = wanText.negative
            let wan = WanJob(imageName: name, width: size.0, height: size.1, prompt: wanText.positive, settings: wanValues,
                             seed: seed &+ UInt32(p), loras: loras)
            let wanGraph: [String: Any] = DevJobs.prepare(WanWorkflow.graph(wan), kind: .wan,
                                                          values: ["prompt": wanText.positive, "negative": wanText.negative, "image": name,
                                                                   "seed": Int(seed &+ UInt32(p)), "width": size.0, "height": size.1,
                                                                   "frames": WanWorkflow.frames, "fps": WanWorkflow.fps]).graph
            SentJobStore.shared.begin(.wan, graph: wanGraph)
            let out = try await send(wanGraph, client: client, part: p, parts: parts)
            timings.append((parts > 1 ? "part \(p + 1): " : "") + out.timing)
            if let prev = joined {
                stage = "Joining…"
                mark("Joining parts")
                let both = VideoStore.folder.appendingPathComponent(UUID().uuidString + ".mp4")
                try await VideoFrames.join(prev, out.clip, fps: WanWorkflow.fps, to: both)
                try? FileManager.default.removeItem(at: prev)
                try? FileManager.default.removeItem(at: out.clip)
                joined = both
            } else {
                joined = out.clip
            }
        }
        guard let clip = joined else { throw VideoError.failed("No video came back.") }
        return (clip, (seed, 0), 1.0, "Wan start image", timings.joined(separator: " · "))
    }

    /// Sends one graph, follows it (websocket, with a /queue poll as a fallback), downloads the video.
    private func send(_ graph: [String: Any], client: ComfyClient, part: Int, parts: Int) async throws -> (clip: URL, timing: String) {
        currentPart = part
        totalParts = parts
        let ahead: Int = await client.queueState().map { $0.running.count + $0.pending.count } ?? 0
        stage = partPrefix + (ahead > 0 ? "Waiting in queue (\(ahead) ahead)" : "Loading video model…")
        lastEventAt = Date()
        serverStarted = false
        mark("Waiting in queue")
        let poller = Task { [weak self] in await self?.pollQueue(client) }
        defer { poller.cancel() }
        let result: ComfyRunResult = try await client.runJob(graph, previews: false) { [weak self] (e: ComfyEvent) in
            Task { @MainActor in self?.handle(e) }
        }
        videoCleanup.addPrompt(result.promptID)
        for f in result.files { videoCleanup.add(f) }
        guard let file = result.files.first else { throw VideoError.failed("No video came back.") }
        stage = partPrefix + "Downloading…"
        mark("Download")
        progress = overall(0.96)
        let downloadStart = Date()
        // Downloading starts the moment the file is there; the card shows MB and speed.
        let prefix = partPrefix
        let base = progress
        let data = try await client.download(file, timeout: 300) { [weak self] (got: Int64, total: Int64) in
            Task { @MainActor in
                guard let self = self else { return }
                let secs = max(0.1, Date().timeIntervalSince(downloadStart))
                let mb = Double(got) / 1_048_576
                let totalText: String = total > 0 ? String(format: " / %.1f", Double(total) / 1_048_576) : ""
                self.stage = prefix + String(format: "Downloading… %.1f%@ MB · %.1f MB/s", mb, totalText, mb / secs)
                if total > 0 { self.progress = base + (0.99 - base) * Double(got) / Double(total) }
            }
        }
        let downloadTime = Date().timeIntervalSince(downloadStart)
        let speed: Double = Double(data.count) / 1_048_576 / max(0.1, downloadTime)
        let ext: String = (file.filename as NSString).pathExtension.isEmpty ? "mp4" : (file.filename as NSString).pathExtension
        let clipURL = VideoStore.folder.appendingPathComponent(UUID().uuidString + "." + ext)
        try data.write(to: clipURL)
        let queueTime: Double = result.started.map { $0.timeIntervalSince(result.sent) } ?? 0
        let sampling: Double = result.sampling.map { result.finished.timeIntervalSince($0) } ?? result.finished.timeIntervalSince(result.sent)
        return (clipURL, String(format: "queue %.1f s · sampling + decoding %.1f s · download %.1f s (%.1f MB, %.1f MB/s)",
                                queueTime, sampling, downloadTime, Double(data.count) / 1_048_576, speed))
    }

    /// No websocket message for a while: read /queue every 2 s so the step and time stay right.
    private func pollQueue(_ client: ComfyClient) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard Date().timeIntervalSince(lastEventAt) > 4, let id = activePromptID,
                  let q = await client.queueState() else { continue }
            if let i = q.pending.firstIndex(of: id) {
                stage = partPrefix + "Waiting in queue (\(q.running.count + i) ahead)"
            } else if q.running.contains(id) && !serverStarted {
                stage = partPrefix + "Running on the Cloud GPU…"
            }
        }
    }

    private func firstFrame(_ job: VideoJob, existing: VideoItem?) async throws -> CGImage {
        if let e = existing {
            guard let f = await VideoFrames.lastFrame(e.url) else { throw VideoError.failed("The video's last frame couldn't be read.") }
            return f
        }
        guard let url = job.sourceImage, let img = UIImage(contentsOfFile: url.path)?.cgImage else {
            throw VideoError.failed("The picture couldn't be opened.")
        }
        return img
    }

    private func save(clip: URL, part: VideoPart, job: VideoJob, existing: VideoItem?, settings: VideoSettings,
                      frame: CGImage) async throws -> VideoItem {
        let seconds: Double = await VideoFrames.duration(clip)
        if var e = existing {
            // Extend: original + new clip as one MP4; the old version stays for "Undo extend".
            stage = "Joining…"
            let joined = VideoStore.folder.appendingPathComponent(UUID().uuidString + ".mp4")
            try await VideoFrames.join(e.url, clip, fps: e.fps, to: joined)
            try? FileManager.default.removeItem(at: clip)
            if let old = e.previousFileName { try? FileManager.default.removeItem(at: VideoStore.folder.appendingPathComponent(old)) }
            e.previousFileName = e.fileName
            e.previousSeconds = e.seconds
            e.fileName = joined.lastPathComponent
            e.seconds = await VideoFrames.duration(joined)
            e.parts.append(part)
            VideoStore.shared.update(e)
            SentJobStore.shared.attachCurrent(to: "video-" + e.id)
            return e
        }
        let size: CGSize = await VideoController.pixelSize(clip) ?? CGSize(width: frame.width, height: frame.height)
        let item = VideoItem(id: UUID().uuidString, fileName: clip.lastPathComponent, createdAt: Date(),
                             width: Int(size.width), height: Int(size.height), fps: settings.fps, sound: settings.sound,
                             seconds: seconds, parts: [part], model: settings.engine == .wan ? WanWorkflow.modelName : LTXWorkflow.modelName,
                             conversationID: job.conversationID, characterName: job.character?.name,
                             sourceImageID: job.sourceImageID, settings: settings)
        VideoStore.shared.add(item)
        SentJobStore.shared.attachCurrent(to: "video-" + item.id)
        return item
    }

    static func pixelSize(_ url: URL) async -> CGSize? {
        guard let track = try? await AVURLAssetTracks.video(url) else { return nil }
        return track
    }

    /// After the last video: ComfyUI frees the GPU, the chat model is loaded again, and
    /// picture models warm up again later.
    private func afterLastVideo() async {
        // The video models stay cached. Only when a chat message or a picture is waiting do
        // they leave (never free_memory); the chat model loads with the next message.
        guard waiting > 0, !BigGPUMode.active, let server = PCLink.shared.activeServer, let client = ComfyClient(address: server.comfyAddress) else { return }
        let body = try? JSONSerialization.data(withJSONObject: ["unload_models": true, "free_memory": false])
        _ = try? await client.data("/free", method: "POST", body: body, contentType: "application/json", timeout: 20)
        PCLink.shared.resetWarm(server.id)
    }

    // MARK: Progress

    private var partPrefix: String { totalParts > 1 ? "Part \(currentPart + 1)/\(totalParts) · " : "" }

    /// This part's progress (0…1) as a share of the whole job.
    private func overall(_ partProgress: Double) -> Double {
        let n = Double(max(1, totalParts))
        return min(0.99, (Double(currentPart) + max(0, min(1, partProgress))) / n)
    }

    /// The websocket's "executing" (which node) and "progress" (value / max) for this prompt.
    private func handle(_ e: ComfyEvent) {
        lastEventAt = Date()
        switch e {
        case .queued(let id):
            activePromptID = id
        case .started:
            serverStarted = true
            stage = partPrefix + "Loading video model…"
            progress = max(progress, overall(0.04))
        case .executing(let node):
            serverStarted = true
            let newPhase: Phase = VideoController.phase(node, engine: activeEngine)
            if newPhase != phase && newPhase != .other { mark(VideoController.stageName(newPhase, engine: activeEngine)) }
            phase = newPhase
            switch phase {
            case .loading: stage = partPrefix + "Loading video model…"; progress = max(progress, overall(0.05))
            case .enhancer: stage = partPrefix + "Writing prompt (LTX)…"
            case .first: stage = partPrefix + (activeEngine == .wan ? "Motion stage" : "Stage 1"); progress = max(progress, overall(0.1))
            case .second: stage = partPrefix + (activeEngine == .wan ? "Detail stage" : "Stage 2"); progress = max(progress, overall(0.55))
            case .decoding: stage = partPrefix + "Decoding…"; progress = max(progress, overall(0.88))
            case .other: break
            }
        case .progress(let step, let total):
            serverStarted = true
            let f = Double(step) / Double(max(1, total))
            switch phase {
            case .first:
                stage = partPrefix + (activeEngine == .wan ? "Motion stage \(step)/\(total)" : "Stage 1 · \(step)/\(total)")
                progress = max(progress, overall(0.1 + 0.45 * f))
            case .second:
                stage = partPrefix + (activeEngine == .wan ? "Detail stage \(step)/\(total)" : "Stage 2 · \(step)/\(total)")
                progress = max(progress, overall(0.55 + 0.3 * f))
            case .enhancer:
                stage = partPrefix + "Writing prompt (LTX)… \(step)/\(total)"
            default:
                break
            }
        default:
            break
        }
    }

    enum Phase { case loading, enhancer, first, second, decoding, other }

    /// Which part of the graph a node belongs to.
    static func phase(_ node: String, engine: VideoEngine) -> Phase {
        if engine == .wan {
            switch node {
            case "1", "2", "3", "4", "9", "10", "12", "13", "14": return .loading
            case "15": return .first
            case "16": return .second
            case "17", "18", "19": return .decoding
            default: return node.count == 3 ? .loading : .other
            }
        }
        switch node {
        case "398:380", "398:393": return .enhancer
        case "398:344": return .first
        case "398:368": return .second
        case "398:374", "398:358", "398:370", "75": return .decoding
        case "398:384", "398:387", "398:385", "398:386", "398:371", "398:364", "398:373": return .loading
        default: return .other
        }
    }

    // MARK: Chat messages

    private func markEntry(_ id: UUID, pending: Bool, note: String?) {
        CharacterStore.shared.update(id) { (e: inout ChatEntry) in
            e.videoPending = pending
            e.videoNote = note
        }
    }

    private func attach(_ videoID: String, to id: UUID) {
        CharacterStore.shared.update(id) { (e: inout ChatEntry) in
            e.videoID = videoID
            e.videoPending = false
            e.videoNote = nil
        }
    }
}

/// The video track's natural size (orientation applied).
enum AVURLAssetTracks {
    static func video(_ url: URL) async throws -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let t = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let size: CGSize = try await t.load(.naturalSize)
        let transform: CGAffineTransform = try await t.load(.preferredTransform)
        let r = CGRect(origin: .zero, size: size).applying(transform)
        return CGSize(width: abs(r.width), height: abs(r.height))
    }
}

// MARK: Opening the Animate sheet

extension VideoController {
    /// Animate a Gallery picture (or a chat picture: the video goes under that message).
    func animate(_ item: GalleryItem, entryID: UUID? = nil) {
        guard available else {
            PopupCenter.shared.notice("Needs Cloud GPU", message: "Videos are made on the Cloud GPU (LTX-2.5). Pick it in Settings › Servers.")
            return
        }
        var r = AnimateRequest(imageURL: item.imageURL, imageID: item.id)
        if let e = entryID, let found = CharacterStore.shared.entry(tag: e.uuidString) {
            r.entryID = e
            r.conversationID = found.conversationID
            r.character = CharacterStore.shared.effectiveCharacter(conversation: found.conversationID)
            r.history = VideoController.history(found.conversationID, before: e)
        }
        animateRequest = r
    }

    /// The last few chat messages ("Name: text") for automatic prompts.
    static func history(_ conv: UUID, before entry: UUID? = nil) -> [String] {
        let store = CharacterStore.shared
        var list: [ChatEntry] = store.entries(conversation: conv)
        if let e = entry, let i = list.firstIndex(where: { $0.id == e }) { list = Array(list[...i]) }
        let name: String = store.effectiveCharacter(conversation: conv)?.name ?? "Her"
        return list.suffix(6).compactMap { (x: ChatEntry) -> String? in
            let t = ChatPrompts.visibleText(x.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            return (x.role == .user ? "User: " : name + ": ") + String(t.prefix(300))
        }
    }
}

// MARK: Waiting for the video, time per stage

extension VideoController {
    /// Chat replies, the prompt helper, character writing and pictures wait while a video is
    /// queued or running (nothing talks to Ollama or starts a picture meanwhile).
    func waitIfBusy() async {
        guard isBusy, !BigGPUMode.active else { return }
        waiting += 1
        while isBusy && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        waiting = max(0, waiting - 1)
    }

    /// A picture job is held back until the video is done.
    func holdPicture() { waiting += 1 }
    func releasePicture() { waiting = max(0, waiting - 1) }

    /// Starts timing a stage (the previous one is closed); nil = stop.
    func mark(_ name: String?) {
        let now = Date()
        if let m = stageMark {
            let d = now.timeIntervalSince(m.at)
            if let i = stageTimes.firstIndex(where: { $0.0 == m.name }) {
                stageTimes[i].1 += d
            } else {
                stageTimes.append((m.name, d))
            }
        }
        stageMark = name.map { (name: $0, at: now) }
    }

    func resetStages() {
        stageTimes = []
        stageMark = nil
    }

    /// "Time per stage: Prompt writing 3.1 s · Freeing the GPU 0.8 s · …"
    func stageSummary(total: Double) -> String {
        let parts: [String] = stageTimes.filter { $0.1 >= 0.05 }.map { String(format: "%@ %.1f s", $0.0, $0.1) }
        return "Time per stage: " + parts.joined(separator: " · ") + String(format: " · total %.1f s", total)
    }
}

/// The last 3 real times per engine + quality + duration (the Animate sheet's estimate).
enum VideoTimeStats {
    private static func key(_ engine: VideoEngine, quality: String, duration: Int) -> String {
        "video.times.\(engine.rawValue).\(quality).\(duration)"
    }

    static func record(_ seconds: Double, engine: VideoEngine, quality: String, duration: Int) {
        let k = key(engine, quality: quality, duration: duration)
        var list: [Double] = (UserDefaults.standard.array(forKey: k) as? [Double]) ?? []
        list.append(seconds)
        UserDefaults.standard.set(Array(list.suffix(3)), forKey: k)
    }

    /// Average of the last 3 runs, else a first guess (Wan Fast 5 s ≈ 50 s, LTX Default 10 s ≈ 55 s).
    static func estimate(engine: VideoEngine, quality: String, duration: Int) -> (seconds: Double, measured: Bool) {
        let list: [Double] = (UserDefaults.standard.array(forKey: key(engine, quality: quality, duration: duration)) as? [Double]) ?? []
        if !list.isEmpty { return (list.reduce(0, +) / Double(list.count), true) }
        if engine == .wan {
            let perPart: Double = quality == "Fast" ? 50 : (quality == "High" ? 130 : 95)
            return (perPart * Double(max(1, Int((Double(duration) / 5).rounded(.up)))), false)
        }
        let base: Double = quality == "Fast" ? 40 : (quality == "High" ? 80 : 55)
        return (base * Double(max(1, duration)) / 10, false)
    }
}

extension VideoController {
    static func stageName(_ p: Phase, engine: VideoEngine) -> String {
        switch p {
        case .loading: return "Model loading"
        case .enhancer: return "LTX prompt enhancer"
        case .first: return engine == .wan ? "Motion stage" : "Stage 1"
        case .second: return engine == .wan ? "Detail stage" : "Stage 2"
        case .decoding: return "Decoding"
        case .other: return "Other"
        }
    }
}

extension VideoController {
    /// A simple motion prompt when nothing else is there (built from the picture's prompt).
    static func fallbackPrompt(_ job: VideoJob, engine: VideoEngine) -> String {
        var scene = ""
        if let id = job.sourceImageID,
           let json = try? Data(contentsOf: AppPaths.generatedFolder.appendingPathComponent((id as NSString).deletingPathExtension + ".json")),
           let obj = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
           let p = obj["prompt"] as? String {
            scene = ScenePic.naturalSentence(p)
        }
        let motion = "She moves naturally: she breathes softly, shifts her weight, tilts her head and smiles at the camera, her hair moving slightly. The camera slowly pushes in."
        let sound = engine == .ltx ? " Soft breathing and quiet room sound." : ""
        return (scene.isEmpty ? "" : scene + " ") + motion + sound
    }

    /// "big" for turning, changing position, standing up, lying down, undressing; else "small".
    static func motion(of prompt: String) -> String {
        let p = prompt.lowercased()
        let big: [String] = ["turns around", "turn around", "turns her", "stands up", "stand up", "lies down", "lie down",
                             "lying down", "gets down", "kneels", "undress", "takes off", "strips", "removes her",
                             "changes position", "rolls over", "walks", "spins", "bends over", "sits down"]
        return big.contains { p.contains($0) } ? "big" : "small"
    }
}
