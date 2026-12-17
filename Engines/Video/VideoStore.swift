import Foundation
import AVFoundation
import UIKit

/// One generated part of a video (the first clip, then each Extend).
struct VideoPart: Codable, Hashable {
    var prompt: String
    var automatic: Bool
    var seed1: UInt32
    var seed2: UInt32
    var seconds: Int
    var strength: Double
    /// "queue 2.1 s · unloading chat 1.0 s · sampling 38 s · decoding 6 s · download 2 s"
    var timing: String
    var totalSeconds: Double
    /// What the person typed (before "Improve my video prompt") and why the strength.
    var userPrompt: String? = nil
    var strengthReason: String? = nil
    /// Video LoRAs used ("name 0.50").
    var loras: [String]? = nil
    /// LoRA trigger words added at the start of the prompt.
    var triggerWords: [String]? = nil
    /// "written by chat model" / "your text" / "fallback (reason)".
    var promptSource: String? = nil
}

/// A video in the app (Documents/Videos/<id>.mp4), shown in the Gallery and in chat.
struct VideoItem: Codable, Identifiable, Hashable {
    var id: String
    var fileName: String
    var createdAt: Date
    var width: Int
    var height: Int
    var fps: Int
    var sound: Bool
    var seconds: Double
    var parts: [VideoPart]
    var model: String
    /// Before the last Extend (for "Undo extend").
    var previousFileName: String? = nil
    var previousSeconds: Double? = nil
    var conversationID: UUID? = nil
    var characterName: String? = nil
    /// The picture it was made from (Gallery id).
    var sourceImageID: String? = nil
    var settings: VideoSettings

    var url: URL { VideoStore.folder.appendingPathComponent(fileName) }

    /// "0:10"
    var lengthText: String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The last part's prompt (Make another / Extend).
    var lastPrompt: String { parts.last?.prompt ?? "" }

    /// Info text: every part, settings, timing.
    var info: String {
        var lines: [String] = []
        lines.append("Model: \(model) · \(width)×\(height) · \(fps) fps · \(lengthText) · sound \(sound ? "on" : "off")")
        for (i, p) in parts.enumerated() {
            lines.append("")
            lines.append(parts.count > 1 ? "Part \(i + 1) (\(p.seconds) s)" : "Duration: \(p.seconds) s")
            if let u = p.userPrompt, !u.isEmpty, u != p.prompt { lines.append("Your prompt — " + u) }
            lines.append("Prompt sent" + (p.automatic ? " (automatic)" : "") + " — " + (p.prompt.isEmpty ? "(none)" : p.prompt))
            lines.append("Seed 1: \(p.seed1) · seed 2: \(p.seed2) · first-frame strength \(String(format: "%.2f", p.strength))"
                         + (p.strengthReason.map { " (" + $0 + ")" } ?? ""))
            lines.append("Video LoRAs: " + ((p.loras ?? []).isEmpty ? "none" : (p.loras ?? []).joined(separator: ", ")))
            if let s = p.promptSource { lines.append("Prompt source: " + s) }
            if let t = p.triggerWords, !t.isEmpty { lines.append("Trigger words added: " + t.joined(separator: ", ")) }
            lines.append("Time on server: " + p.timing)
            lines.append(String(format: "Total time: %.1f s", p.totalSeconds))
        }
        return lines.joined(separator: "\n")
    }
}

@MainActor
final class VideoStore: ObservableObject {
    static let shared = VideoStore()
    @Published private(set) var items: [VideoItem] = []

    nonisolated static var folder: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Videos", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var listURL: URL { VideoStore.folder.appendingPathComponent("videos.json") }

    private init() {
        if let d = try? Data(contentsOf: listURL), let list = try? JSONDecoder().decode([VideoItem].self, from: d) {
            items = list.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: listURL, options: .atomic) }
    }

    func item(_ id: String?) -> VideoItem? {
        guard let id = id else { return nil }
        return items.first { $0.id == id }
    }

    func add(_ item: VideoItem) {
        items.insert(item, at: 0)
        save()
    }

    func update(_ item: VideoItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i] = item
        save()
    }

    func delete(_ item: VideoItem) {
        try? FileManager.default.removeItem(at: item.url)
        if let p = item.previousFileName { try? FileManager.default.removeItem(at: VideoStore.folder.appendingPathComponent(p)) }
        items.removeAll { $0.id == item.id }
        save()
    }

    /// "Undo extend": the previous version comes back.
    func undoExtend(_ item: VideoItem) {
        guard var v = self.item(item.id), let prev = v.previousFileName else { return }
        try? FileManager.default.removeItem(at: v.url)
        v.fileName = prev
        v.seconds = v.previousSeconds ?? v.seconds
        v.previousFileName = nil
        v.previousSeconds = nil
        if v.parts.count > 1 { v.parts.removeLast() }
        update(v)
    }
}

// MARK: Frames and joining (on the phone)

enum VideoFrames {
    /// The exact last frame (end time, zero tolerance, full size).
    static func lastFrame(_ url: URL) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        gen.maximumSize = .zero
        if let img = try? await gen.image(at: duration).image { return img }
        // Some files have no frame exactly at the end: one frame earlier.
        let back = CMTimeSubtract(duration, CMTime(value: 1, timescale: 24))
        return try? await gen.image(at: back).image
    }

    /// A still for thumbnails (first frame).
    static func poster(_ url: URL) async -> UIImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 600, height: 600)
        guard let img = try? await gen.image(at: .zero).image else { return nil }
        return UIImage(cgImage: img)
    }

    static func duration(_ url: URL) async -> Double {
        guard let d = try? await AVURLAsset(url: url).load(.duration) else { return 0 }
        return d.seconds.isFinite ? d.seconds : 0
    }

    /// Original + new clip as one MP4: the new clip's first frame is dropped (no repeat),
    /// with a short audio crossfade (0.15 s) at the join.
    static func join(_ first: URL, _ second: URL, fps: Int, to out: URL) async throws {
        let a = AVURLAsset(url: first)
        let b = AVURLAsset(url: second)
        let comp = AVMutableComposition()
        guard let videoTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoError.failed("Couldn't join the videos.")
        }
        let aDur: CMTime = try await a.load(.duration)
        let bDur: CMTime = try await b.load(.duration)
        let frame = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        let aVideo: [AVAssetTrack] = try await a.loadTracks(withMediaType: .video)
        let bVideo: [AVAssetTrack] = try await b.loadTracks(withMediaType: .video)
        guard let av = aVideo.first, let bv = bVideo.first else { throw VideoError.failed("A clip has no video track.") }
        try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: aDur), of: av, at: .zero)
        let bRange = CMTimeRange(start: frame, duration: CMTimeSubtract(bDur, frame))
        try videoTrack.insertTimeRange(bRange, of: bv, at: aDur)
        videoTrack.preferredTransform = try await av.load(.preferredTransform)
        // Audio on two tracks so they can be faded across the join.
        let aAudio: [AVAssetTrack] = try await a.loadTracks(withMediaType: .audio)
        let bAudio: [AVAssetTrack] = try await b.loadTracks(withMediaType: .audio)
        var params: [AVMutableAudioMixInputParameters] = []
        let fade = CMTime(seconds: 0.15, preferredTimescale: 600)
        if let aa = aAudio.first, let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try t.insertTimeRange(CMTimeRange(start: .zero, duration: aDur), of: aa, at: .zero)
            let p = AVMutableAudioMixInputParameters(track: t)
            p.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: CMTimeSubtract(aDur, fade), duration: fade))
            params.append(p)
        }
        if let ba = bAudio.first, let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try t.insertTimeRange(bRange, of: ba, at: aDur)
            let p = AVMutableAudioMixInputParameters(track: t)
            p.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: aDur, duration: fade))
            params.append(p)
        }
        guard let export = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else {
            throw VideoError.failed("Couldn't export the joined video.")
        }
        if !params.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = params
            export.audioMix = mix
        }
        try? FileManager.default.removeItem(at: out)
        try await export.export(to: out, as: .mp4)
    }
}

struct VideoError: LocalizedError {
    let message: String
    static func failed(_ m: String) -> VideoError { VideoError(message: m) }
    var errorDescription: String? { message }
}
