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

    private var stageIndex = 0
    private var lastStep = 0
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
            runner?.cancel()
            if let s = PCLink.shared.activeServer, let c = ComfyClient(address: s.comfyAddress) {
                Task.detached { await c.interrupt() }
            }
        }
    }

    func cancel(entry: UUID) {
        queue.removeAll { $0.entryID == entry }
        if active?.entryID == entry {
            runner?.cancel()
            if let s = PCLink.shared.activeServer, let c = ComfyClient(address: s.comfyAddress) {
                Task.detached { await c.interrupt() }
            }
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
        stageIndex = 0
        lastStep = 0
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
            var existing: VideoItem? = nil
            if case .extend(let vid) = job.kind {
                existing = VideoStore.shared.item(vid)
                if let e = existing {
                    // Same size / fps / sound / seed mode as the original.
                    settings.fps = e.fps
                    settings.sound = e.sound
                    settings.megapixels = e.settings.megapixels
                    settings.randomSeed = e.settings.randomSeed
                    settings.fixedSeed = e.settings.fixedSeed
                }
            }
            // 1) The first frame: the picture, or the video's exact last frame.
            stage = "Preparing the first frame…"
            let frame: CGImage = try await firstFrame(job, existing: existing)
            guard let png = UIImage(cgImage: frame).pngData() else { throw VideoError.failed("The first frame couldn't be prepared.") }
            // 2) An empty prompt: written by the chat model BEFORE it leaves the GPU.
            var prompt: String = job.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            var automatic = false
            var useEnhancer = false
            let userPrompt: String = prompt
            var motion: String? = nil
            if prompt.isEmpty {
                switch settings.emptyPrompt {
                case .writeFromPicture:
                    stage = "Writing prompt…"
                    if let written = await VideoPromptWriter.compose(image: frame, idea: "", character: job.character,
                                                                     history: job.history, previous: existing?.lastPrompt) {
                        prompt = written.prompt
                        motion = written.motion
                        automatic = true
                    } else {
                        useEnhancer = true
                    }
                case .ltxEnhancer:
                    useEnhancer = true
                case .none:
                    break
                }
            } else if settings.improve {
                // "Improve my video prompt": the chat model rewrites it into LTX's format.
                stage = "Writing prompt…"
                if let written = await VideoPromptWriter.compose(image: frame, idea: prompt, character: job.character,
                                                                 history: job.history, previous: existing?.lastPrompt) {
                    prompt = written.prompt
                    motion = written.motion
                    automatic = true
                }
            }
            if automatic {
                writtenPrompts[job.id] = prompt
                if let src = job.sourceImageID ?? existing?.id { lastPromptForSource[src] = prompt }
            }
            // 3) The chat model leaves the GPU (LTX and the chat model don't fit together).
            stage = "Unloading the chat model…"
            let unloadStart = Date()
            _ = await VideoPromptWriter.setChatLoaded(false)
            let unloadTime = Date().timeIntervalSince(unloadStart)
            // 4) Check the server, upload the frame (PNG), send the job.
            stage = "Checking the Cloud GPU…"
            let aspect: String = try await LTXServerCheck.shared.check(client, key: server.id, width: frame.width, height: frame.height,
                                                                       loras: settings.loraList.map { $0.name })
            let name = try await client.upload(png: png, name: "maceit-frame-" + String(UUID().uuidString.prefix(8)).lowercased() + ".png",
                                               temp: true)
            let seed1: UInt32 = settings.randomSeed ? UInt32.random(in: 1...UInt32.max) : UInt32(max(1, settings.fixedSeed))
            let seed2: UInt32 = settings.randomSeed ? UInt32.random(in: 1...UInt32.max) : seed1 &+ 1
            // First-frame strength: Auto from the motion (small 0.7, big 0.45), or the manual value.
            var strength: Double = existing != nil ? settings.extendStrength : settings.strength
            var strengthReason: String = existing != nil ? "extend" : "manual"
            if existing == nil, settings.strengthAuto, let m = motion {
                strength = m == "big" ? 0.45 : 0.7
                strengthReason = "auto: " + m + " motion"
            } else if existing == nil, settings.strengthAuto {
                strengthReason = "auto: motion unknown, manual value"
            }
            let ltx = LTXJob(imageName: name, aspectOption: aspect, prompt: prompt, useEnhancer: useEnhancer,
                             settings: settings, strength: strength, seed1: seed1, seed2: seed2)
            let ahead: Int = await client.queueState().map { $0.running.count + $0.pending.count } ?? 0
            stage = ahead > 0 ? "Waiting in queue (\(ahead) ahead)" : "Starting on the Cloud GPU…"
            let steps1: Int = max(1, settings.sigmas1.split(separator: ",").count - 1)
            let steps2: Int = max(1, settings.sigmas2.split(separator: ",").count - 1)
            let result: ComfyRunResult = try await client.runJob(LTXWorkflow.graph(ltx), previews: false) { [weak self] (e: ComfyEvent) in
                Task { @MainActor in self?.handle(e, steps1: steps1, steps2: steps2) }
            }
            guard let file = result.files.first else { throw VideoError.failed("No video came back.") }
            stage = "Downloading…"
            progress = 0.95
            let downloadStart = Date()
            let data = try await client.download(file, preview: nil, timeout: 300)
            let downloadTime = Date().timeIntervalSince(downloadStart)
            await client.deleteHistory(result.promptID)
            let ext: String = (file.filename as NSString).pathExtension.isEmpty ? "mp4" : (file.filename as NSString).pathExtension
            let clipURL = VideoStore.folder.appendingPathComponent(UUID().uuidString + "." + ext)
            try data.write(to: clipURL)
            // 5) Timing for Info.
            let queueTime: Double = result.started.map { $0.timeIntervalSince(result.sent) } ?? 0
            let sampling: Double = result.sampling.map { result.finished.timeIntervalSince($0) } ?? result.finished.timeIntervalSince(result.sent)
            let timing = String(format: "queue %.1f s · unloading chat %.1f s · sampling + decoding %.1f s · download %.1f s",
                                queueTime, unloadTime, sampling, downloadTime)
            var part = VideoPart(prompt: prompt, automatic: automatic, seed1: seed1, seed2: seed2, seconds: settings.duration,
                                 strength: strength, timing: timing, totalSeconds: Date().timeIntervalSince(started))
            part.userPrompt = userPrompt
            part.strengthReason = strengthReason
            part.loras = settings.loraList.map { (l: (name: String, strength: Double)) -> String in
                PCLink.displayName(l.name) + " " + String(format: "%.2f", l.strength)
            }
            let item: VideoItem = try await save(clip: clipURL, part: part, job: job, existing: existing, settings: settings, frame: frame)
            if let e = job.entryID { attach(item.id, to: e) }
            justFinished = item
            CloudCostReminder.shared.touch()
        } catch is CancellationError {
            if let e = job.entryID { markEntry(e, pending: false, note: "The video was stopped.") }
        } catch {
            let message: String = (error as? ComfyError)?.message ?? error.localizedDescription
            if let e = job.entryID { markEntry(e, pending: false, note: message) }
            PopupCenter.shared.notice("The video couldn't be made", message: message)
        }
        active = nil
        stage = ""
        progress = 0
        startedAt = nil
        if queue.isEmpty {
            await afterLastVideo()
        }
        startNext()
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
            return e
        }
        let size: CGSize = await VideoController.pixelSize(clip) ?? CGSize(width: frame.width, height: frame.height)
        let item = VideoItem(id: UUID().uuidString, fileName: clip.lastPathComponent, createdAt: Date(),
                             width: Int(size.width), height: Int(size.height), fps: settings.fps, sound: settings.sound,
                             seconds: seconds, parts: [part], model: LTXWorkflow.modelName,
                             conversationID: job.conversationID, characterName: job.character?.name,
                             sourceImageID: job.sourceImageID, settings: settings)
        VideoStore.shared.add(item)
        return item
    }

    static func pixelSize(_ url: URL) async -> CGSize? {
        guard let track = try? await AVURLAssetTracks.video(url) else { return nil }
        return track
    }

    /// After the last video: ComfyUI frees the GPU, the chat model is loaded again, and
    /// picture models warm up again later.
    private func afterLastVideo() async {
        guard let server = PCLink.shared.activeServer, let client = ComfyClient(address: server.comfyAddress) else { return }
        let body = try? JSONSerialization.data(withJSONObject: ["unload_models": true, "free_memory": true])
        _ = try? await client.data("/free", method: "POST", body: body, contentType: "application/json", timeout: 20)
        PCLink.shared.resetWarm(server.id)
        _ = await VideoPromptWriter.setChatLoaded(true)
    }

    // MARK: Progress

    /// Stage 1 (the first sigmas), stage 2 (the second), then decoding — from the websocket.
    private func handle(_ e: ComfyEvent, steps1: Int, steps2: Int) {
        switch e {
        case .started:
            stage = "Loading the video model…"
            progress = max(progress, 0.05)
        case .progress(let step, let total):
            if total == steps1 && stageIndex <= 1 {
                stageIndex = 1
                stage = "Stage 1 · \(step)/\(total)"
                progress = 0.08 + 0.6 * Double(step) / Double(max(1, total))
            } else if total == steps2 && stageIndex >= 1 {
                stageIndex = 2
                stage = step >= total ? "Decoding…" : "Stage 2 · \(step)/\(total)"
                progress = step >= total ? 0.9 : 0.7 + 0.2 * Double(step) / Double(max(1, total))
            } else {
                stage = stageIndex == 0 ? "Writing the prompt (LTX)… \(step)/\(total)" : "Decoding…"
            }
            lastStep = step
        default:
            break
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
