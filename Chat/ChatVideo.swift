import Foundation

/// The hidden <vid>…</vid> line of a character reply (a video of the scene).
struct VidLine: Equatable {
    enum Mode: String { case new, extend }
    var mode: Mode
    let text: String
}

enum ChatVideo {
    /// The first complete <vid …>…</vid>.
    static func parse(_ raw: String) -> VidLine? {
        guard let open = raw.range(of: "<vid", options: .caseInsensitive),
              let tagEnd = raw.range(of: ">", range: open.upperBound..<raw.endIndex),
              let close = raw.range(of: "</vid>", options: .caseInsensitive, range: tagEnd.upperBound..<raw.endIndex) else { return nil }
        let attrs = String(raw[open.upperBound..<tagEnd.lowerBound]).lowercased()
        let body = String(raw[tagEnd.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return VidLine(mode: attrs.contains("extend") ? .extend : .new, text: String(body.prefix(1500)))
    }

    private static let videoWords: [String] = ["video", "videos", "clip", "film", "record yourself", "record a", "animate",
                                               "make it move", "moving picture", "gif"]
    private static let continueWords: [String] = ["continue", "keep going", "go on", "carry on", "and then", "what next",
                                                  "more of that", "don't stop", "dont stop", "extend"]

    static func asksForVideo(_ text: String) -> Bool {
        let l = " " + text.lowercased() + " "
        return videoWords.contains { l.contains($0) }
    }

    static func asksToContinue(_ text: String) -> Bool {
        let l = " " + text.lowercased() + " "
        return continueWords.contains { l.contains($0) }
    }

    /// Added to the character's system prompt when the user asks for a video (or to continue one).
    static func instruction(extend: Bool) -> String {
        var lines: [String] = []
        lines.append("The user wants a video of you. Reply normally, then end your reply with exactly one hidden video line.")
        if extend {
            lines.append("The user wants the last video to continue: <vid mode=\"extend\">what happens next</vid>.")
        } else {
            lines.append("<vid>the video description</vid>. If the video needs a different picture than the last one (a new place, different clothes), also start your reply with a <pic mode=\"new\"> picture line for its first frame.")
        }
        lines.append("Inside the video line: " + VideoPromptWriter.format)
        lines.append("Never mention the video line in your message.")
        return lines.joined(separator: "\n")
    }
}

extension ChatController {
    /// The video rule for this reply's system prompt ("" = no video asked).
    func videoInstruction(_ replyID: UUID) -> String {
        guard VideoController.shared.available, let found = CharacterStore.shared.entry(tag: replyID.uuidString) else { return "" }
        let entries: [ChatEntry] = CharacterStore.shared.entries(conversation: found.conversationID)
        guard let i = entries.firstIndex(where: { $0.id == replyID }),
              let user = entries[..<i].last(where: { $0.role == .user }) else { return "" }
        let recentVideo: Bool = entries[..<i].suffix(4).contains { $0.videoID != nil }
        let extend: Bool = recentVideo && ChatVideo.asksToContinue(user.text) && !ChatVideo.asksForVideo(user.text)
        guard extend || ChatVideo.asksForVideo(user.text) else { return "" }
        // A first-frame picture line may come with it.
        if !extend { picEnabled.insert(replyID) }
        return "\n\n" + ChatVideo.instruction(extend: extend)
    }

    /// The reply's <vid> line: Extend the chat's last video, or Animate a picture (the one this
    /// reply is making, else the chat's last picture).
    func startVideo(replyID: UUID, line: VidLine, frame: GalleryItem? = nil) {
        guard let found = CharacterStore.shared.entry(tag: replyID.uuidString) else { return }
        let conv: UUID = found.conversationID
        let character: ChatCharacter? = CharacterStore.shared.effectiveCharacter(conversation: conv)
        let settings: VideoSettings = VideoSettings.forCharacter(character)
        let history: [String] = VideoController.history(conv, before: replyID)
        let entries: [ChatEntry] = CharacterStore.shared.entries(conversation: conv)
        if line.mode == .extend,
           let last = entries.last(where: { $0.videoID != nil && $0.id != replyID }),
           let v = VideoStore.shared.item(last.videoID) {
            let job = VideoJob(kind: .extend(videoID: v.id), sourceImage: nil, sourceImageID: v.sourceImageID, prompt: line.text,
                               settings: settings, character: character, conversationID: conv, entryID: replyID, history: history)
            VideoController.shared.enqueue(job)
            return
        }
        // This reply makes a picture first: the video starts when it's ready.
        if frame == nil, found.entry.imageStatus == .queued {
            videoAfterPicture[replyID] = line
            CharacterStore.shared.update(replyID) { (e: inout ChatEntry) in
                e.videoPending = true
                e.videoNote = nil
            }
            return
        }
        let picture: GalleryItem? = frame ?? ChatPictureSettings.shared.state(conv).lastPictureID.flatMap { (id: String) -> GalleryItem? in
            chatGallery?.items.first { $0.id == id }
        }
        guard let item = picture else {
            CharacterStore.shared.update(replyID) { (e: inout ChatEntry) in
                e.videoNote = "No picture to animate yet: ask for a picture first."
            }
            return
        }
        let job = VideoJob(kind: .animate, sourceImage: item.imageURL, sourceImageID: item.id, prompt: line.text,
                           settings: settings, character: character, conversationID: conv, entryID: replyID, history: history)
        VideoController.shared.enqueue(job)
    }

    /// While a video records, the chat model is out of the GPU: messages wait.
    func waitForVideo(name: String) async {
        let videos = VideoController.shared
        if videos.isBusy && !BigGPUMode.active {
            status = "Waiting for the video to finish…"
            await videos.waitIfBusy()
        }
        // The chat model was unloaded for the video: it loads now with this message.
        if videos.chatUnloaded && PCChat.shared.activeCloudServer != nil || videos.chatUnloaded && PCLink.shared.isCloud {
            status = "Loading chat…"
            videos.chatUnloaded = false
        } else {
            status = ""
        }
    }
}

extension ChatController {
    /// The reply (or describe) finished: the GPU / CPU split is read, the next request may go.
    func releaseOllamaGate() {
        guard ollamaGateHeld else { return }
        ollamaGateHeld = false
        Task { @MainActor in
            await OllamaGate.shared.check()
            OllamaGate.shared.release()
        }
    }
}
