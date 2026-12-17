import SwiftUI
import UIKit
import os

/// One image being made (a batch of 2 has two jobs).
struct GenerationJob: Identifiable {
    enum State { case waiting, running, done, failed }

    let id = UUID()
    var index: Int
    var seed: UInt32
    var step: Int = 0
    var total: Int
    var preview: UIImage?
    var startedAt: Date?
    var state: State = .waiting
}

/// A Send that waits its turn: a full copy of everything at the moment of tapping Send
/// (later changes to settings, LoRAs or the photo don't affect it).
struct QueuedGeneration: Identifiable {
    let id = UUID()
    let prompt: String
    let mode: GenerationMode
    let inputImage: UIImage?
    let mask: UIImage?
    let settings: GenerationSettings
    let model: ImportedModel?
    let loras: [ImportedLoRA]
    let hiddenSuffix: String?
    let isExtend: Bool
    /// Chat: the message this picture belongs to, and the character (saved in Info).
    var tag: String? = nil
    var characterName: String? = nil
    /// Chat: the outfit / pose the app worked out (shown in Info).
    var promptNotes: String? = nil
    /// Chat: time and free memory of the reply and prompt steps (shown in Info).
    var stageNotes: String? = nil
    /// Prompt helper (auto-improve): what was typed before the helper rewrote it.
    var originalPrompt: String? = nil
    let queuedAt = Date()

    var modelName: String { model?.displayName ?? "Preview" }
    var size: (Int, Int) {
        if let locked = model?.lockedSize { return (locked.width, locked.height) }
        return (settings.width, settings.height)
    }
}

/// Runs generations. Engines do the heavy work on background threads;
/// this class lives on the main actor and only updates UI state.
@MainActor
final class GenerationController: ObservableObject {
    @Published var isGenerating: Bool = false
    @Published var jobs: [GenerationJob] = []
    @Published var activePrompt: String = ""
    @Published var activeInfo: String = ""
    @Published var activeWidth: Int = 512
    @Published var activeHeight: Int = 512
    @Published var statusText: String = ""
    @Published var errorMessage: String?
    /// Short messages for a toast (e.g. the prompt was cut at 77 tokens).
    @Published var notice: String?
    /// Background loading state of the selected model (shown next to the model chip).
    @Published private(set) var modelState: ModelLoadState = .idle

    private var engine: ImageGenerationEngine?
    private var engineKind: EngineKind?
    private var loadedModelPath: String?
    var runTask: Task<Void, Never>?
    /// Models that already made an image this session (their first run is slower).
    private var warmedModels: Set<String> = []
    private var preloadTask: Task<Void, Never>?
    /// True while the current run includes a hi-res pass (for the card text).
    @Published private(set) var activeHires = false
    /// e.g. "About 2 min per image" (SDXL, from measured speed), shown in the card info.
    @Published private(set) var activeEstimate: String?
    /// SDXL quantization of the model making the current image (for Info).
    private var activeQuantLabel: String?

    static func minutesText(_ seconds: Double) -> String {
        if seconds < 90 { return "\(Int(seconds.rounded())) s" }
        return String(format: "%.1f min", seconds / 60)
    }
    private var preloadedKey: String?
    /// Called before any image work (generation, upscale): the chat frees its model.
    var onWillUseGPU: (() -> Void)?
    /// Chat pictures: the tag of the image being made, and finished / failed results by tag.
    @Published var activeTag: String?
    @Published var taggedResults: [String: GalleryItem] = [:]
    @Published var taggedFailures: [String: String] = [:]
    /// Avatar options made in ONE job (batch 4): all previews at once, by tag; the job's seconds.
    @Published var taggedBatches: [String: [GalleryItem]] = [:]
    var taggedBatchSeconds: [String: Double] = [:]
    var activeCharacterName: String?
    var activePromptNotes: String?
    /// Edit / Extend: "Original W×H → made at X×Y" (Info).
    private var activeEditNote: String?
    /// Inpaint Pro preparation: 0…1 while it runs (nil = not preparing).
    @Published private(set) var inpaintPrep: Double?
    @Published private(set) var inpaintPrepModel: String?
    private var prepCancel: UpscaleCancel?
    /// Capped edit: the size the result is upscaled to afterwards.
    private var activeUpscaleTarget: (Int, Int)?
    /// Inpaint Pro folder for this Repaint / Extend job (nil = Standard).
    private var activeInpaintPro: URL?
    /// What the engine reported about the edit engine (Info).
    private var activeEditReport: String?
    /// Repaint / Extend with a speed LoRA: "1 (speed LoRA)" (Info › CFG scale).
    private var activeCFGNote: String?
    /// "Use my PC": the stuck-job card (watchdog), the running PC request and what to do
    /// after it was stopped from that card.
    @Published var pcStuck: PCStuck?
    var pcRequest: PCRequest?
    var pcClient: ComfyClient?
    var pcAfterStop: PCAfterStop?
    /// Extend: the canvas, mask and auto description of the running job (paste-back, Info).
    var activeExtend: ExtendInfo?
    /// Set by ChatController: a short tag description of a picture from a vision chat model.
    var describeForExtend: ((UIImage) async -> String?)?
    /// Chat character pictures: what each job (by tag) needs beyond the prompt.
    var chatExtras: [String: ChatPictureExtra] = [:]
    /// Seconds the Auto server check took (Info › Getting ready).
    var pendingServerCheck: Double?
    /// A Qwen edit from the Edit screen failed: the retry uses SDXL once.
    var qwenSkipOnce = false
    /// The running server job: its prompt id, whether the server started it, and "don't
    /// interrupt" (it was only taken out of the queue).
    var pcPromptID: String?
    var pcServerStarted = false
    var pcSkipInterrupt = false
    /// Pictures are held until the running video is done.
    var videoHold = false
    /// Privacy: what the running server job left on the Cloud GPU, and the pictures saved.
    var pcCleanup = CleanupJob()
    var pcSavedIDs: [String] = []
    var pcCleanupBlocked = false
    /// Opens Settings (Servers) — set by RootView ("Edit address").
    var onOpenServers: (() -> Void)?
    /// Saves a size the person accepted in the "too small for SDXL" popup (set by RootView).
    var onUseSize: ((Int, Int) -> Void)?
    var activeStageNotes: String?
    var activeOriginalPrompt: String?

    // MARK: Queue

    /// Jobs waiting for their turn (the running one isn't in here).
    @Published private(set) var queue: [QueuedGeneration] = []
    /// True while the app is in the background: the next job waits for the app to return.
    @Published private(set) var queuePaused = false
    static var maxQueue: Int { RulesStore.shared.int("num.queue.max") }
    weak var queueGallery: GalleryStore?
    /// "Upscale" requests waiting for the current image to finish.
    @Published fileprivate(set) var pendingUpscales: [UpscaleRequest] = []
    /// Progress of the running upscale (nil when none runs).
    @Published var upscaleStatus: UpscaleStatus?
    fileprivate var upscaleCancel: UpscaleCancel?
    /// Set when an upscale was saved (new id each time).
    @Published var lastUpscaled: UpscaleDone?

    /// Send: starts right away when nothing is running, otherwise waits in the queue.
    /// Returns false when the queue is full.
    @discardableResult
    func enqueue(prompt: String, mode: GenerationMode, inputImage: UIImage?, mask: UIImage?,
                 settings: GenerationSettings, model: ImportedModel?, loras: [ImportedLoRA],
                 gallery: GalleryStore, hiddenSuffix: String? = nil, isExtend: Bool = false,
                 tag: String? = nil, characterName: String? = nil, promptNotes: String? = nil,
                 stageNotes: String? = nil, first: Bool = false, originalPrompt: String? = nil) -> Bool {
        queueGallery = gallery
        let job = QueuedGeneration(prompt: prompt, mode: mode, inputImage: inputImage, mask: mask,
                                   settings: settings, model: model, loras: loras,
                                   hiddenSuffix: hiddenSuffix, isExtend: isExtend,
                                   tag: tag, characterName: characterName, promptNotes: promptNotes,
                                   stageNotes: stageNotes, originalPrompt: originalPrompt)
        if !isGenerating && queue.isEmpty && !queuePaused {
            run(job)
            return true
        }
        guard queue.count < GenerationController.maxQueue else {
            notice = "The queue is full (\(GenerationController.maxQueue) waiting). Wait for one to finish."
            return false
        }
        // Character-sheet avatars go first (they're small and the person is waiting).
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            if first { queue.insert(job, at: 0) } else { queue.append(job) }
        }
        Haptics.light()
        return true
    }

    private func run(_ job: QueuedGeneration) {
        guard let gallery = queueGallery else { return }
        start(prompt: job.prompt, mode: job.mode, inputImage: job.inputImage, mask: job.mask,
              settings: job.settings, model: job.model, loras: job.loras, gallery: gallery,
              hiddenSuffix: job.hiddenSuffix, isExtend: job.isExtend,
              tag: job.tag, characterName: job.characterName, promptNotes: job.promptNotes,
              stageNotes: job.stageNotes, originalPrompt: job.originalPrompt)
    }

    /// Starts the next waiting job (skipping any that can't start, e.g. a deleted model).
    func startNextIfIdle() {
        // A video is queued or running on the Cloud GPU: pictures wait and start after it.
        if VideoController.shared.isBusy && PCLink.shared.isCloud && !BigGPUMode.active && (!queue.isEmpty || !pendingUpscales.isEmpty) {
            if !videoHold {
                videoHold = true
                VideoController.shared.holdPicture()
                VideoController.shared.onIdle = { [weak self] in
                    VideoController.shared.releasePicture()
                    self?.videoHold = false
                    self?.startNextIfIdle()
                }
            }
            return
        }
        if !isGenerating && !queuePaused && !pendingUpscales.isEmpty {
            runUpscale(pendingUpscales.removeFirst())
            return
        }
        while !isGenerating && !queuePaused && !queue.isEmpty {
            let next = queue.removeFirst()
            run(next)
        }
    }

    func removeFromQueue(_ id: UUID) {
        for job in queue where job.id == id { reportStopped(job.tag) }
        withAnimation { queue.removeAll { $0.id == id } }
    }

    /// A chat picture that was removed before it ran.
    private func reportStopped(_ tag: String?) {
        guard let t = tag, taggedResults[t] == nil else { return }
        taggedFailures[t] = "The picture was stopped."
    }

    func moveInQueue(_ id: UUID, by offset: Int) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        let j = min(queue.count - 1, max(0, i + offset))
        guard i != j else { return }
        withAnimation { queue.swapAt(i, j) }
    }

    func moveQueue(from source: IndexSet, to destination: Int) {
        queue.move(fromOffsets: source, toOffset: destination)
    }

    func clearQueue() {
        for job in queue { reportStopped(job.tag) }
        withAnimation { queue.removeAll() }
    }

    /// Stops the current image and empties the queue.
    func stopAll() {
        pendingUpscales.removeAll()
        clearQueue()
        stop()
    }

    /// App went to the background: don't start new jobs until it's back.
    func pauseQueue() { queuePaused = true }

    func resumeQueue() {
        queuePaused = false
        startNextIfIdle()
    }

    var visibleJobs: [GenerationJob] {
        return jobs.filter { $0.state != .done }
    }

    func start(prompt: String,
               mode: GenerationMode,
               inputImage: UIImage?,
               mask: UIImage? = nil,
               settings: GenerationSettings,
               model: ImportedModel?,
               loras: [ImportedLoRA],
               gallery: GalleryStore,
               hiddenSuffix: String? = nil,
               isExtend: Bool = false,
               tag: String? = nil,
               characterName: String? = nil,
               promptNotes: String? = nil,
               stageNotes: String? = nil,
               originalPrompt: String? = nil,
               standardOnly: Bool = false,
               extendDescription: String? = nil,
               route: EngineRoute? = nil) {
        guard !isGenerating else { return }
        // Chat character pictures: 832×1216 / 1216×832 from the framing tags (SDXL / server).
        var settings = settings
        if let t = tag, let x = chatExtras[t], let size = x.size, PCLink.shared.isActive || model?.isSDXL == true {
            settings.width = size.0
            settings.height = size.1
        }
        activeTag = tag
        activeCharacterName = characterName
        activePromptNotes = promptNotes
        activeStageNotes = stageNotes
        activeOriginalPrompt = originalPrompt
        // A chat picture that can't start is reported back to the chat.
        var started = false
        defer {
            if !started, let t = tag {
                taggedFailures[t] = errorMessage ?? "The picture couldn't start."
                activeTag = nil
            }
        }
        // Extend: first a short description of the ORIGINAL picture (person, clothing with
        // colours, room, light) from a vision chat model (PC LM Studio or the iPhone), so the
        // new area continues the same outfit and room.
        if isExtend && mode == .edit && extendDescription == nil, let photo = inputImage, let m = mask?.cgImage,
           let canvas = photo.cgImage, let describe = describeForExtend,
           let original = ExtendSeam.originalCrop(canvas, mask: m) {
            started = true
            isGenerating = true
            statusText = "Describing the picture…"
            Task { [weak self] in
                let d: String = await describe(UIImage(cgImage: original)) ?? ""
                guard let self = self else { return }
                self.isGenerating = false
                self.statusText = ""
                self.start(prompt: prompt, mode: mode, inputImage: inputImage, mask: mask, settings: settings, model: model,
                           loras: loras, gallery: gallery, hiddenSuffix: hiddenSuffix, isExtend: isExtend, tag: tag,
                           characterName: characterName, promptNotes: promptNotes, stageNotes: stageNotes,
                           originalPrompt: originalPrompt, standardOnly: standardOnly, extendDescription: d, route: route)
            }
            return
        }
        // "Use my PC" (Settings › Engine): ComfyUI on the person's PC makes it instead.
        if routeToPC(prompt: prompt, mode: mode, inputImage: inputImage, mask: mask, settings: settings, model: model,
                     loras: loras, gallery: gallery, hiddenSuffix: hiddenSuffix, isExtend: isExtend, tag: tag,
                     characterName: characterName, promptNotes: promptNotes, stageNotes: stageNotes,
                     originalPrompt: originalPrompt, extendDescription: extendDescription, route: route) {
            started = true
            return
        }
        // The chat model and an image model are never in memory together.
        onWillUseGPU?()
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // PromptBuilder makes what the engine really gets, the same way for every path:
        // automatic prompts' hidden wording, the global positive prompt (chat pictures add
        // their own style instead), Safe mode words, nudity handling and the negative prompt.
        // Repaint / Extend: prompts that match the model's style, like the Prompt helper
        // (Auto → the model's style): anime models get the anime negative (never "anime" or
        // "drawing" in it) and anime quality words for automatic prompts.
        var promptSettings: GenerationSettings = settings
        var enginePrompt: String = text
        var engineSuffix: String? = hiddenSuffix
        var addGlobal: Bool = tag == nil
        if mode == .edit && inputImage != nil {
            let isAuto: Bool = hiddenSuffix == AutoPrompt.continuation
            let styleText: String = isAuto ? "" : text
            if isAuto && EditPrompt.isAnime(model: model, prompt: styleText) {
                enginePrompt = EditPrompt.animeVisible(text)
                engineSuffix = EditPrompt.animeContinuation
                addGlobal = false
            }
            promptSettings.negativePrompt = EditPrompt.negative(user: settings.negativePrompt, model: model, prompt: styleText)
            // Extend: framing that fits the new canvas, same outfit / room, the description,
            // and no text, logos or ghosting.
            if isExtend, let m = mask?.cgImage {
                enginePrompt = ExtendPrompt.adjust(enginePrompt, mask: m, description: extendDescription)
                promptSettings.negativePrompt = PromptHelper.mergeTags(promptSettings.negativePrompt,
                                                                       extra: PromptHelper.tags(ExtendPrompt.negative))
            }
        }
        let built: BuiltPrompt = PromptBuilder.engine(prompt: enginePrompt, hiddenSuffix: engineSuffix, settings: promptSettings,
                                                      addGlobalPositive: addGlobal)
        // Auto quality tags for the model family (Pony / Illustrious-NoobAI), Settings › Generation.
        let tagged = QualityTags.apply(positive: built.positive, negative: built.negative,
                                       name: (model?.displayName ?? "") + " " + (model?.name ?? ""), style: model?.sdxlStyle)
        let engineText: String = tagged.positive
        let engineNegative: String = tagged.negative

        var s = settings
        s.clamp()
        let kind = model?.engine ?? .preview
        // Speed-LoRA settings (few steps, CFG 1) without that LoRA really applied here (not
        // an MLX model, or the LoRA doesn't fit it): use normal settings instead of blurry ones.
        if let speedID = FastSettings.activeLoRAID, s.steps < 15,
           !(kind == .mlx && loras.contains(where: { $0.id == speedID })) {
            s.steps = 20
            s.cfgScale = max(s.cfgScale, 6)
            if s.sampler.isFastSampler,
               let normal = kind.supportedSamplers.first(where: { (x: Sampler) -> Bool in !x.isFastSampler }) {
                s.sampler = normal
            }
            notice = "The speed LoRA can't be used here, so normal settings (20 steps) were used."
        }
        if !kind.supportedSamplers.contains(s.sampler), let first = kind.supportedSamplers.first {
            s.sampler = first
        }
        // Core ML models only work at the size they were built for (usually 512×512).
        if let locked = model?.lockedSize {
            s.width = locked.width
            s.height = locked.height
        }
        // Extend: the new area starts from its edge-continued fill at strength 93 % (so
        // colours and light carry on). Steps: the speed LoRA's own count when one is on,
        // otherwise at least 20 (ExtendTuning.steps; the panel text uses the same rule). The Strength slider only affects Repaint / painted areas.
        if isExtend && mode == .edit && mask != nil {
            s.strength = ExtendTuning.strength
            s.steps = ExtendTuning.steps(s.steps, speedLoRA: kind == .mlx && loras.contains { $0.speed != nil })
            // Extend with a speed LoRA on its preset: 10 steps · CFG 1.5, so the negative works.
            if kind == .mlx, let sp = loras.first(where: { $0.speed != nil })?.speed, sp.matches(s) {
                s.steps = ExtendSeam.speedSteps
                s.cfgScale = ExtendSeam.speedCFG
            }
        }
        activeCFGNote = nil
        // (The speed LoRA's preset is only a default set when it's turned on; the
        // person's own steps / CFG / sampler are always used as they are.)
        // SDXL (MLX): no hi-res fix (already high resolution) and SDXL-sized images.
        let isXL = model?.isSDXL == true
        if isXL && kind == .mlx {
            if s.hiresFix {
                s.hiresFix = false
                notice = "Hi-res fix is off for SDXL: it already makes high-resolution images."
            }
            if mode != .edit && (max(s.width, s.height) < 640 || min(s.width, s.height) < 512) {
                let size = SizePresets.adapt(width: s.width, height: s.height, sdxl: true)
                let fixed = (min(size.0, size.1) < 512) ? AspectRatio.nearest(width: s.width, height: s.height).size(sdxl: true) : (width: size.0, height: size.1)
                if tag != nil {
                    // Chat pictures: just use a size SDXL can make.
                    s.width = fixed.width
                    s.height = fixed.height
                } else {
                    // Imagine: ask (themed) instead of failing.
                    var retry = settings
                    retry.width = fixed.width
                    retry.height = fixed.height
                    let w = fixed.width, h = fixed.height
                    PopupCenter.shared.choice("This size is too small for SDXL",
                                              message: "\(s.width)×\(s.height) is below what SDXL can make (at least 512 on each side; best around 1024×1024).",
                                              confirmTitle: "Use \(w)×\(h)", cancelTitle: "Cancel",
                                              onConfirm: { [weak self] in
                        self?.onUseSize?(w, h)
                        self?.start(prompt: prompt, mode: mode, inputImage: inputImage, mask: mask, settings: retry,
                                    model: model, loras: loras, gallery: gallery, hiddenSuffix: hiddenSuffix,
                                    isExtend: isExtend, tag: tag, characterName: characterName,
                                    promptNotes: promptNotes, stageNotes: stageNotes, originalPrompt: originalPrompt)
                    }, onCancel: {})
                    activeTag = nil
                    return
                }
            }
        }
        if isXL, let model = model {
            // An honest estimate before the first SDXL image with this model.
            let key = "sdxlEstimateShown." + model.id.uuidString
            if !UserDefaults.standard.bool(forKey: key) {
                UserDefaults.standard.set(true, forKey: key)
                notice = "SDXL is slower: about 1–3 minutes per image on this phone (\(s.width)×\(s.height), \(s.steps) steps). The first image also loads the model."
            } else if let t = TimingStore.shared.timings[model.id.uuidString], t.samples > 0 {
                let scale = Double(s.width * s.height) / Double(512 * 512)
                let seconds = t.secondsPerStep512 * scale * Double(s.steps) + t.overheadSeconds
                if seconds > 45 { activeEstimate = "About \(GenerationController.minutesText(seconds)) per image" }
            }
        }
        if let model = model, model.needsConversion {
            errorMessage = "“\(model.displayName)” needs to be converted for MLX once. Open Models and tap “Convert for MLX”."
            return
        }
        if mode == .edit, let model = model, !model.canEditPictures {
            errorMessage = "“\(model.displayName)” can't edit pictures because it has no VAEEncoder. Switch to Generate, or pick a model that includes VAEEncoder.mlmodelc."
            return
        }
        let baseSeed: UInt32 = s.seed < 0 ? UInt32.random(in: 0...UInt32.max) : UInt32(s.seed)
        var input: CGImage? = (mode == .edit) ? inputImage?.cgImage : nil
        var paddedMask: CGImage? = nil
        var editMask: CGImage? = mask?.cgImage
        var region: EditRegion? = nil
        activeEditNote = nil
        activeUpscaleTarget = nil
        // Edit Picture / Repaint / Extend: the full-resolution photo, scaled to the model's
        // working size (its own shape; never below what the model needs).
        if let photo = inputImage, mode == .edit {
            var px = CGSize(width: photo.size.width * photo.scale, height: photo.size.height * photo.scale)
            // Only what's needed: the painted area / new area + context, not the whole
            // canvas (all-around extends and big painted areas still use the whole canvas).
            if kind == .mlx, let cg = input, let m = editMask, cg.width > 0,
               let found = EditRegion.find(image: cg, mask: m, isExtend: isExtend),
               let ci = found.cropImage(), let cm = found.cropMask() {
                region = found
                input = ci
                editMask = cm
                px = CGSize(width: ci.width, height: ci.height)
                PendingDecode.preNote(found.label)
            }
            // Made at most ~1.05 MP (smaller after a crash or when memory is short), then
            // upscaled back to the full canvas size afterwards. A small Repaint region is
            // scaled up to about 1 MP for detail; an Extend region works at its own size.
            let loraBytes: Double = kind == .mlx ? Double(loras.reduce(Int64(0)) { $0 + $1.sizeBytes }) : 0
            var plan = EditSizing.plan(forPhoto: px, model: model, lowMemory: EditSizing.lowMemory, extraBytes: loraBytes)
            if region != nil && isExtend {
                plan = EditRegion.extendPlan(region: px, plan: plan, sdxl: isXL && kind == .mlx)
            }
            let size = plan.work
            s.width = size.0
            s.height = size.1
            s.tiledVAE = true                       // the engine reports what it really did
            activeUpscaleTarget = region == nil ? plan.target : nil
            activeEditNote = (region.map { (r: EditRegion) -> String in r.label + " · " } ?? "") + EditSizing.label(original: px, plan: plan)
            if let reason = plan.reason {
                notice = "This edit is made at \(size.0)×\(size.1) (\(reason)), then upscaled."
            }
            UserDefaults.standard.set(true, forKey: "edit.inProgress")
            PendingDecode.preNote("edit: original \(Int(px.width))×\(Int(px.height)) → made at \(size.0)×\(size.1): \(PendingDecode.free())")
            // A very long / wide canvas is padded to the working shape (the padding is
            // painted too when there's a mask), never stretched.
            if kind == .mlx, let cg = input, let m = editMask,
               let padded = EditPadding.pad(image: cg, mask: m, width: size.0, height: size.1) {
                input = padded.image
                paddedMask = padded.mask
                PendingDecode.preNote("edge padding done: \(PendingDecode.free())")
            }
            if kind == .coreML, abs(px.width / max(1, px.height) - 1) > 0.02 {
                notice = s.coreMLPhotoPad
                    ? "Core ML models work at \(size.0)×\(size.1), so your photo was fitted with padding."
                    : "Core ML models work at \(size.0)×\(size.1), so your photo was cropped to fit."
            }
        }
        // Painted area and hi-res fix are MLX features.
        let maskImage: CGImage? = (kind == .mlx && input != nil) ? (paddedMask ?? editMask) : nil
        activeExtend = (isExtend && mode == .edit && maskImage != nil)
            ? ExtendInfo(canvas: inputImage?.cgImage, mask: mask?.cgImage, description: extendDescription, strength: s.strength)
            : nil
        if maskImage == nil { region = nil }
        // Repaint / Extend on an SDXL MLX model: Inpaint Pro when it's installed and chosen.
        activeEditReport = nil
        activeInpaintPro = nil
        let wantsPro: Bool = mode == .edit && maskImage != nil && kind == .mlx && isXL && !standardOnly
            && EditingModels.shared.effective == .inpaintPro
        if wantsPro, let m = model {
            if InpaintProBuilder.isPrepared(m.url) {
                activeInpaintPro = EditingModels.folder
            } else if tag == nil {
                // Not prepared for this model yet: ask (one-time, ~2 min) instead of patching now.
                UserDefaults.standard.set(false, forKey: "edit.inProgress")
                PendingDecode.clear()
                activeTag = nil
                PopupCenter.shared.choice("Inpaint Pro needs a one-time preparation",
                                          message: "For \(m.displayName) (~2 min, saved on the iPhone). Nothing else runs meanwhile.",
                                          confirmTitle: "Prepare now", cancelTitle: "Use Standard this time",
                                          onConfirm: { [weak self] in
                    self?.prepareInpaintPro(m) { [weak self] in
                        self?.start(prompt: prompt, mode: mode, inputImage: inputImage, mask: mask, settings: settings,
                                    model: model, loras: loras, gallery: gallery, hiddenSuffix: hiddenSuffix,
                                    isExtend: isExtend, tag: tag, characterName: characterName, promptNotes: promptNotes,
                                    stageNotes: stageNotes, originalPrompt: originalPrompt)
                    }
                }, onCancel: { [weak self] in
                    self?.start(prompt: prompt, mode: mode, inputImage: inputImage, mask: mask, settings: settings,
                                model: model, loras: loras, gallery: gallery, hiddenSuffix: hiddenSuffix,
                                isExtend: isExtend, tag: tag, characterName: characterName, promptNotes: promptNotes,
                                stageNotes: stageNotes, originalPrompt: originalPrompt, standardOnly: true)
                })
                return
            }
        }
        if mask != nil && input != nil && kind == .coreML {
            notice = "Painted areas need an MLX model, so the whole picture was edited."
        }
        if maskImage != nil && mode == .edit && settings.strength < 0.3 {
            notice = "Strength is low, so the painted area will barely change."
        }
        if kind == .mlx && s.hiresFix && maskImage == nil {
            activeHires = true
        } else {
            activeHires = false
        }
        let modelName = model?.displayName ?? "Preview"
        activeQuantLabel = kind == .mlx ? model?.quantLabel : nil

        // LoRAs only apply to MLX models (Phase 4).
        let loraSelections: [LoRASelection] = (kind == .mlx)
            ? loras.map { LoRASelection(name: $0.displayName, fileURL: $0.url, weight: $0.weight) }
            : []

        jobs = (0..<s.batchSize).map { i in
            GenerationJob(index: i, seed: baseSeed &+ UInt32(i), total: s.steps)
        }
        activePrompt = text
        activeWidth = s.width
        activeHeight = s.height
        activeInfo = "\(modelName) · \(s.steps) steps · CFG \(activeCFGNote ?? GenerationController.format(s.cfgScale)) · \(s.sampler.displayName)"
        if !loraSelections.isEmpty { activeInfo += " · \(loraSelections.count) LoRA" + (loraSelections.count == 1 ? "" : "s") }
        if kind == .mlx && s.hiresFix && !(mode == .edit && mask != nil) { activeInfo += " · hi-res" }
        if let e = activeEstimate { activeInfo += " · " + e }
        activeEstimate = nil
        statusText = kind == .preview ? "Loading model…" : preparingText(kind: kind, modelPath: model?.url.path)
        errorMessage = nil
        started = true
        isGenerating = true

        let descriptor: EngineModelDescriptor? = model.map { GenerationController.descriptor(for: $0, settings: s) }

        runTask = Task { [weak self] in
            guard let self = self else { return }
            await self.run(text: text, engineText: engineText, engineNegative: engineNegative, isExtend: isExtend && kind == .mlx, mode: mode, input: input, mask: maskImage, settings: s, kind: kind,
                           descriptor: descriptor, modelName: modelName,
                           modelKey: model?.id.uuidString ?? "preview",
                           loras: loraSelections, gallery: gallery, region: region)
        }
    }

    func stop() {
        upscaleCancel?.cancel()
        prepCancel?.cancel()
        engine?.cancel()
        runTask?.cancel()
        statusText = "Stopping…"
    }

    /// "Finish last image": decodes the SDXL latents saved before the app was closed and
    /// adds the picture to the gallery. Returns a short message for a toast.
    func finishPending(_ info: PendingDecodeInfo, gallery: GalleryStore) async -> String {
        guard !isGenerating else { return "Wait for the current image to finish first." }
        isGenerating = true
        statusText = "Finishing last image…"
        defer { isGenerating = false; statusText = ""; startNextIfIdle() }
        let folder = AppPaths.modelsFolder.appendingPathComponent(info.modelFolderName)
        guard let engine = obtainEngine(kind: .mlx, modelPath: folder.path) as? MLXEngine else {
            return "Couldn't start the MLX engine."
        }
        do {
            let started = Date()
            let image = try await engine.decodePending(info)
            let metadata = ImageMetadata(
                prompt: info.prompt, negativePrompt: info.negativePrompt,
                width: image.width, height: image.height, steps: info.steps, cfgScale: info.cfgScale,
                sampler: info.sampler, seed: info.seed, strength: nil, mode: .generate,
                modelName: info.modelName, engine: .mlx, clipSkip: info.clipSkip, tiledVAE: true,
                loras: [], createdAt: Date(), durationSeconds: Date().timeIntervalSince(started),
                appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                decodeSeconds: Date().timeIntervalSince(started))
            _ = try await gallery.add(image: image, metadata: metadata, original: nil)
            PendingDecode.clear()
            Haptics.success()
            return "Last image finished and saved"
        } catch {
            return "Couldn't finish the last image: \(error.localizedDescription)"
        }
    }

    private func obtainEngine(kind: EngineKind, modelPath: String?) -> ImageGenerationEngine {
        if let existing = engine, engineKind == kind, loadedModelPath == modelPath {
            return existing
        }
        engine?.unload()
        let fresh = EngineFactory.makeEngine(for: kind)
        engine = fresh
        engineKind = kind
        loadedModelPath = modelPath
        return fresh
    }

    private func run(text: String, engineText: String, engineNegative: String, isExtend: Bool, mode: GenerationMode, input: CGImage?, mask: CGImage?, settings s: GenerationSettings,
                     kind: EngineKind, descriptor: EngineModelDescriptor?, modelName: String, modelKey: String,
                     loras: [LoRASelection], gallery: GalleryStore, region: EditRegion? = nil) async {
        // A new image model: every other model out first, then check the free memory.
        let reusing: Bool = self.engine != nil && engineKind == kind && loadedModelPath == descriptor?.url.path
        if !reusing && kind != .preview {
            JobBreadcrumb.update(stage: "Getting ready")
            await freeModelsForUpscale()
            let needed: Double = ModelMemoryManager.imageNeeds(sdxl: s.width * s.height > 520_000)
            guard await ModelMemoryManager.shared.prepare(for: .image, needed: needed, showMessage: activeTag == nil) else {
                if let t = activeTag { taggedFailures[t] = ModelMemoryManager.lowMemoryMessage }
                else { errorMessage = ModelMemoryManager.lowMemoryMessage }
                finish(unloadEngine: true)
                return
            }
        }
        let engine = obtainEngine(kind: kind, modelPath: descriptor?.url.path)
        // If the model is already in memory (kept, or preloaded in the background)
        // this returns almost instantly; otherwise it waits for the load.
        let loadStarted = Date()
        if kind != .preview { modelState = .loading(modelName) }
        do {
            try await engine.load(model: descriptor)
        } catch {
            errorMessage = error.localizedDescription
            modelState = .failed(error.localizedDescription)
            finish(unloadEngine: true)
            return
        }
        var loadSeconds: Double = Date().timeIntervalSince(loadStarted)
        let freeAfterLoad: Double = ModelMemoryManager.freeBytes()
        if kind != .preview { modelState = .ready }
        if let d = descriptor, kind != .preview { preloadedKey = CoreMLEngine.loadKey(d) }

        // One by one (default), or several in one batch when "Generate at the same time"
        // is on and memory allows it.
        var groups: [[Int]] = jobs.indices.map { [$0] }
        if s.parallelBatch && jobs.count > 1 {
            let allowed = GenerationController.maxParallel(kind: kind, width: s.width, height: s.height)
            if allowed >= jobs.count {
                groups = [Array(jobs.indices)]
            } else {
                notice = "Not enough free memory for \(jobs.count) at once, so the images are made one by one."
            }
        }
        let hiresRun = (kind == .mlx && s.hiresFix && mask == nil)
            ? GenerationSettings.stepsRun(steps: s.hiresSteps, strength: s.hiresStrength) : 0

        var queue = groups
        while !queue.isEmpty {
            let group = queue.removeFirst()
            if Task.isCancelled { break }
            let first = group[0]
            guard first < jobs.count else { break }
            let jobStarted = Date()
            for i in group where i < jobs.count {
                jobs[i].state = .running
                jobs[i].startedAt = jobStarted
            }
            statusText = preparingText(kind: kind, modelPath: descriptor?.url.path)
            var firstStepAt: Date?
            var firstStep = 0
            var lastStepAt: Date?
            var lastStep = 0
            var stepsTotal = s.steps
            var loraReports: [String: (Int, Int)] = [:]
            /// Preparation steps reported by the engine (Info: what takes the time before step 1).
            var prepLines: [String] = []

            let request = GenerationRequest(
                prompt: engineText,
                // Built by PromptBuilder (Safe mode words are added there, never shown in the prompt box).
                negativePrompt: engineNegative,
                width: s.width,
                height: s.height,
                steps: s.steps,
                cfgScale: s.cfgScale,
                sampler: s.sampler,
                seed: jobs[first].seed,
                strength: input == nil ? 1.0 : s.strength,
                inputImage: input,
                loras: loras,
                clipSkip: s.clipSkip,
                tiledVAE: s.tiledVAE,
                previewEvery: s.previewEvery,
                mask: mask,
                hiresFix: kind == .mlx && s.hiresFix,
                hiresSteps: s.hiresSteps,
                hiresStrength: s.hiresStrength,
                batchCount: group.count,
                photoPad: s.coreMLPhotoPad,
                safeMode: s.safeMode,
                isExtend: isExtend && mask != nil,
                fastDecode: kind == .mlx && s.fastDecode,
                keepModelLoaded: s.keepModelInMemory,
                modelName: modelName,
                inpaintPro: activeInpaintPro
            )

            var finished: [CGImage] = []
            var freeAtDecode: Double? = nil
            var freeAtSampling: Double? = nil
            var peakMemory: Int64? = nil
            var blockedCount = 0
            var finishedAt: Date?
            var failure: String?
            var vaeTiled: Bool? = nil
            for await event in engine.generate(request) {
                switch event {
                case .progress(let step, let total, let preview):
                    stepsTotal = total
                    if step > 0 && step == total - 1 && freeAtSampling == nil { freeAtSampling = ModelMemoryManager.freeBytes() }
                    if step > 0 {
                        let now = Date()
                        if firstStepAt == nil {
                            firstStepAt = now
                            firstStep = step
                            JobBreadcrumb.update(stage: "Sampling")
                        }
                        lastStepAt = now
                        lastStep = step
                    }
                    for i in group where i < jobs.count && jobs[i].state == .running {
                        jobs[i].step = step
                        jobs[i].total = total
                        if let preview = preview { jobs[i].preview = UIImage(cgImage: preview) }
                    }
                case .finished(let image):
                    if freeAtDecode == nil { freeAtDecode = ModelMemoryManager.freeBytes() }
                    finished.append(image)
                    finishedAt = Date()
                case .failed(let message):
                    failure = message
                case .notice(let message):
                    notice = message
                case .loraReport(let name, let applied, let total):
                    loraReports[name] = (applied, total)
                    lastLoRAReports[name] = (applied, total)
                case .blocked:
                    blockedCount += 1
                case .memory(let bytes):
                    peakMemory = bytes
                case .editReport(let text):
                    activeEditReport = text
                case .status(let text):
                    statusText = text
                case .tiledVAE(let on):
                    vaeTiled = on
                case .timing(let name, let seconds):
                    prepLines.append(GenerationController.stageLine("  · " + name, seconds, ModelMemoryManager.freeBytes()))
                case .imagePreview(let k, let image):
                    // Batch: each card gets its own image's preview.
                    if k < group.count, group[k] < jobs.count {
                        jobs[group[k]].preview = UIImage(cgImage: image)
                    }
                }
            }

            if Task.isCancelled { break }
            if let failure = failure {
                if group.count > 1 {
                    // A batch failed (often memory): fall back to one image at a time.
                    notice = "Making several at once failed, so the images are made one by one."
                    for i in group where i < jobs.count { jobs[i].state = .waiting; jobs[i].step = 0 }
                    queue.insert(contentsOf: group.map { [$0] }, at: 0)
                    continue
                }
                if let t = activeTag { taggedFailures[t] = failure } else { errorMessage = failure }
                if first < jobs.count { jobs[first].state = .failed }
                break
            }
            // Safe mode: hide images the Core ML safety checker blocked or Apple's
            // on-device check flags (blurred copy in the gallery; original kept privately).
            var hiddenFlags = [Bool](repeating: false, count: finished.count)
            var originals = [CGImage?](repeating: nil, count: finished.count)
            if s.safeMode {
                for k in finished.indices {
                    if await SafeMode.isSensitive(finished[k]) == true,
                       let hidden = SafeMode.hiddenVersion(of: finished[k], width: s.width, height: s.height) {
                        originals[k] = finished[k]
                        finished[k] = hidden
                        hiddenFlags[k] = true
                    }
                }
                for _ in 0..<blockedCount {
                    if let placeholder = SafeMode.hiddenVersion(of: nil, width: s.width, height: s.height) {
                        finished.append(placeholder)
                        hiddenFlags.append(true)
                        originals.append(nil)
                    }
                }
                if blockedCount > 0 || hiddenFlags.contains(true) {
                    notice = "Safe mode hid an image."
                }
            }
            if finished.isEmpty { break }
            if let path = descriptor?.url.path { warmedModels.insert(path) }
            var secondsPerStep: Double? = nil
            if let a = firstStepAt, let b = lastStepAt, lastStep > firstStep {
                secondsPerStep = b.timeIntervalSince(a) / Double(lastStep - firstStep)
            }
            let firstStepSeconds = firstStepAt.map { $0.timeIntervalSince(jobStarted) }
            let decodeSeconds: Double? = {
                guard let a = lastStepAt, let b = finishedAt else { return nil }
                return b.timeIntervalSince(a)
            }()

            // Time and free memory per stage (Info).
            var stageLines: [String] = []
            if let chat = activeStageNotes { stageLines.append(chat) }
            stageLines.append(GenerationController.stageLine("Model load", loadSeconds, freeAfterLoad))
            if let first = firstStepSeconds { stageLines.append(String(format: "Before first step: %.1f s", first)) }
            stageLines.append(contentsOf: prepLines)
            if let a = firstStepAt, let b = lastStepAt {
                stageLines.append(GenerationController.stageLine("Sampling (\(stepsTotal) steps)", b.timeIntervalSince(a) + (firstStepSeconds ?? 0),
                                                                 freeAtSampling ?? freeAfterLoad))
            }
            if let d = decodeSeconds {
                stageLines.append(GenerationController.stageLine("Decode", d, freeAtDecode ?? ModelMemoryManager.freeBytes()))
            }
            if let note = activeCFGNote { stageLines.append("CFG " + note) }
            if let t = vaeTiled { stageLines.append(t ? "Tiled VAE: On (low memory)" : "Tiled VAE: Off (enough memory)") }
            if let x = activeExtend { stageLines.append(contentsOf: x.lines) }
            let stageText: String = stageLines.joined(separator: "\n")
            // Capped edits: upscale back to the full canvas size (high-quality resample).
            if let t = activeUpscaleTarget {
                finished = finished.map { (img: CGImage) -> CGImage in EditPadding.resample(img, width: t.0, height: t.1) ?? img }
            }
            // Region edits: back onto the full canvas through the soft mask.
            if let r = region {
                finished = finished.map { (img: CGImage) -> CGImage in r.paste(img) ?? img }
            }
            // Extend: the original pixels exactly as they were (pixel-perfect paste-back).
            if let x = activeExtend, let c = x.canvas, let m = x.mask {
                finished = finished.map { (img: CGImage) -> CGImage in ExtendSeam.pasteBack(img, canvas: c, mask: m) ?? img }
            }
            for (n, image) in finished.enumerated() {
                let jobIndex = n < group.count ? group[n] : group[group.count - 1]
                var metadata = ImageMetadata(
                    prompt: text,
                    negativePrompt: s.negativePrompt,
                    width: image.width,
                    height: image.height,
                    steps: s.steps,
                    cfgScale: s.cfgScale,
                    sampler: s.sampler,
                    seed: jobIndex < jobs.count ? jobs[jobIndex].seed : request.seed &+ UInt32(n),
                    strength: input == nil ? nil : s.strength,
                    mode: input == nil ? .generate : mode,
                    modelName: modelName,
                    engine: kind,
                    clipSkip: s.clipSkip,
                    tiledVAE: vaeTiled ?? s.tiledVAE,
                    loras: loras.map { l in
                        let r = loraReports[l.name]
                        return ImageMetadata.LoRAUse(name: l.name, weight: l.weight,
                                                     appliedLayers: r?.0, totalLayers: r?.1)
                    },
                    createdAt: Date(),
                    durationSeconds: Date().timeIntervalSince(jobStarted) / Double(max(1, finished.count)),
                    appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                    stepsRun: stepsTotal,
                    secondsPerStep: secondsPerStep,
                    loadSeconds: loadSeconds,
                    firstStepSeconds: firstStepSeconds,
                    decodeSeconds: decodeSeconds,
                    computeUnits: GenerationController.computeDescription(kind: kind, settings: s),
                    hiresFix: hiresRun > 0 ? true : nil,
                    paintedArea: mask != nil ? true : nil,
                    safeMode: s.safeMode ? true : nil,
                    safeHidden: (n < hiddenFlags.count && hiddenFlags[n]) ? true : nil,
                    hiresStepsRun: hiresRun > 0 ? hiresRun : nil,
                    quantization: activeQuantLabel,
                    peakMemoryBytes: peakMemory,
                    fastDecode: (kind == .mlx && s.fastDecode) ? true : nil
                )
                metadata.characterName = activeCharacterName
                metadata.promptNotes = activePromptNotes
                if let note = activeEditNote {
                    metadata.workingSize = note
                    let usedPro: Bool = activeEditReport?.hasPrefix("Inpaint Pro") == true
                    metadata.editEngine = usedPro ? "Inpaint Pro (experimental)" : "Standard"
                    metadata.editReport = activeEditReport
                }
                metadata.stageTimes = stageText
                if let t = vaeTiled { metadata.tiledVAENote = t ? "On (low memory)" : "Off (enough memory)" }
                metadata.cfgNote = activeCFGNote
                if let o = activeOriginalPrompt {
                    metadata.originalPrompt = o
                    metadata.helperPrompt = text
                }
                metadata.finalPrompt = engineText
                metadata.finalNegativePrompt = engineNegative
                loadSeconds = 0 // later images reuse the loaded model
                do {
                    let saved = try await gallery.add(image: image, metadata: metadata,
                                                      original: n < originals.count ? originals[n] : nil)
                    if let t = activeTag, taggedResults[t] == nil { taggedResults[t] = saved }
                    if jobIndex < jobs.count {
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                            jobs[jobIndex].state = .done
                        }
                    }
                } catch {
                    errorMessage = "Couldn't save the image: \(error.localizedDescription)"
                }
            }

            // Learn this phone's speed for the quality-level time estimates.
            if let sps = secondsPerStep, hiresRun == 0, input == nil, group.count == 1 {
                TimingStore.shared.record(modelKey: modelKey, secondsPerStep: sps,
                                          width: s.width, height: s.height,
                                          overhead: (firstStepSeconds ?? 0) + (decodeSeconds ?? 0))
            }
        }
        finish(unloadEngine: !s.keepModelInMemory)
    }

    /// How many images may run in one batch, from the memory the app can still use.
    /// Rough per-image working memory: MLX ≈ 1.1 GB, Core ML ≈ 0.6 GB at 512×512.
    static func maxParallel(kind: EngineKind, width: Int, height: Int) -> Int {
        let available = Double(os_proc_available_memory())
        guard available > 0 else { return 1 }
        let scale = Double(width * height) / Double(512 * 512)
        let perImage: Double
        switch kind {
        case .mlx: perImage = 1.1e9 * scale
        case .coreML: perImage = 0.6e9 * scale
        case .preview: perImage = 0.05e9 * scale
        }
        let reserve = 0.8e9
        let extra = Int((available - reserve) / perImage)
        return max(1, min(4, 1 + extra))
    }

    /// LoRA layer counts from the most recent MLX generation (for the LoRA cards).
    @Published private(set) var lastLoRAReports: [String: (Int, Int)] = [:]

    // MARK: Test LoRA

    /// Per LoRA: "Testing…", or the result of the last test.
    @Published private(set) var loraTestResults: [UUID: String] = [:]

    /// Makes the same small image with the LoRA off and at weight 1.0 (same seed) and
    /// reports how different they are. Nothing is saved to the gallery.
    func testLoRA(_ lora: ImportedLoRA, model: ImportedModel?, settings: GenerationSettings, prompt: String) {
        guard !isGenerating else {
            notice = "Wait for the current image to finish first."
            return
        }
        guard let model = model, model.engine == .mlx, !model.needsConversion else {
            loraTestResults[lora.id] = "Select an MLX model to test LoRAs."
            return
        }
        var s = settings
        let side = model.isSDXL ? 768 : 512
        s.width = side
        s.height = side
        s.steps = min(max(s.steps, 10), model.isSDXL ? 12 : 15)
        s.hiresFix = false
        s.clamp()
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ((lora.triggerWords?.first.map { "\($0), " } ?? "") + "portrait photo of a person, detailed face")
            : prompt
        isGenerating = true
        loraTestResults[lora.id] = "Testing… (two small images)"
        let descriptor = GenerationController.descriptor(for: model, settings: s)
        let selection = LoRASelection(name: lora.displayName, fileURL: lora.url, weight: 1.0)
        runTask = Task { [weak self] in
            guard let self = self else { return }
            let engine = self.obtainEngine(kind: .mlx, modelPath: model.url.path)
            do {
                try await engine.load(model: descriptor)
            } catch {
                self.loraTestResults[lora.id] = "Test failed: \(error.localizedDescription)"
                self.isGenerating = false
                return
            }
            var images: [CGImage] = []
            var applied = ""
            for loras in [[LoRASelection](), [selection]] {
                let request = GenerationRequest(prompt: text, negativePrompt: s.negativePrompt, width: side, height: side,
                                                steps: s.steps, cfgScale: s.cfgScale, sampler: s.sampler, seed: 1234,
                                                strength: 1.0, inputImage: nil, loras: loras, clipSkip: s.clipSkip,
                                                tiledVAE: false, previewEvery: 0)
                for await event in engine.generate(request) {
                    switch event {
                    case .finished(let image): images.append(image)
                    case .loraReport(_, let a, let t): applied = " (\(a) of \(t) layers applied)"
                    default: break
                    }
                }
                if Task.isCancelled { break }
            }
            if images.count == 2 {
                let diff = GenerationController.difference(images[0], images[1])
                let percent = String(format: "%.1f", diff * 100)
                self.loraTestResults[lora.id] = diff > 0.02
                    ? "Works: the image changed by \(percent)%\(applied)."
                    : "No visible change (\(percent)%)\(applied). The LoRA may not suit this model."
            } else {
                self.loraTestResults[lora.id] = "Test stopped."
            }
            self.isGenerating = false
            self.runTask = nil
            self.startNextIfIdle()
        }
    }

    /// Mean absolute pixel difference (0…1) of two images, compared at 64×64.
    static func difference(_ a: CGImage, _ b: CGImage) -> Double {
        func pixels(_ image: CGImage) -> [UInt8] {
            var buffer = [UInt8](repeating: 0, count: 64 * 64 * 4)
            let space = CGColorSpaceCreateDeviceRGB()
            buffer.withUnsafeMutableBytes { raw in
                if let ctx = CGContext(data: raw.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                       space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
                }
            }
            return buffer
        }
        let pa = pixels(a), pb = pixels(b)
        var sum = 0.0
        for i in 0..<pa.count where i % 4 != 3 { sum += abs(Double(pa[i]) - Double(pb[i])) }
        return sum / Double(64 * 64 * 3) / 255.0
    }

    /// Text shown on the card until the first step arrives.
    private func preparingText(kind: EngineKind, modelPath: String?) -> String {
        guard kind != .preview else { return "Starting…" }
        if let path = modelPath, warmedModels.contains(path) {
            return "Preparing model…"
        }
        return "Preparing model… (first run takes longer)"
    }

    func finish(unloadEngine: Bool) {
        // The job ended normally (no crash): no crash note, normal edit sizes again.
        if UserDefaults.standard.bool(forKey: "edit.inProgress") {
            UserDefaults.standard.set(false, forKey: "edit.inProgress")
            if errorMessage == nil { EditSizing.safeSize = false }
        }
        activeUpscaleTarget = nil
        PendingDecode.clear()
        if let t = activeTag, taggedResults[t] == nil, taggedFailures[t] == nil {
            taggedFailures[t] = "The picture was stopped."
        }
        activeTag = nil
        activeCharacterName = nil
        activePromptNotes = nil
        activeStageNotes = nil
        if unloadEngine {
            engine?.unload()
            engine = nil
            engineKind = nil
            loadedModelPath = nil
            preloadedKey = nil
            if case .failed = modelState {} else { modelState = .idle }
        }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            jobs = []
            isGenerating = false
        }
        statusText = ""
        runTask = nil
        Haptics.light()
        // Next queued job (after this update finishes).
        DispatchQueue.main.async { [weak self] in self?.startNextIfIdle() }
    }

    /// Frees the model from memory (Settings › Keep model in memory off, or memory warning).
    func unloadModel() {
        guard !isGenerating else { return }
        preloadTask?.cancel()
        preloadTask = nil
        preloadedKey = nil
        modelState = .idle
        engine?.unload()
        engine = nil
        engineKind = nil
        loadedModelPath = nil
    }

    // MARK: Background loading

    /// Starts loading the selected Core ML model in the background (when "Keep model
    /// in memory" is on), so the first image doesn't wait for it. Safe to call often:
    /// it does nothing if that exact model + configuration is already loaded.
    func preload(model: ImportedModel?, settings: GenerationSettings) {
        guard let model = model, model.engine == .coreML || (model.engine == .mlx && model.isConvertedMLX) else {
            if case .loading = modelState {} else { modelState = .idle }
            return
        }
        guard settings.keepModelInMemory, !isGenerating else { return }
        let descriptor = GenerationController.descriptor(for: model, settings: settings)
        let key = CoreMLEngine.loadKey(descriptor)
        if preloadedKey == key, case .ready = modelState { return }
        if preloadedKey == key, case .loading = modelState { return }

        let engine = obtainEngine(kind: model.engine, modelPath: model.url.path)
        preloadedKey = key
        modelState = .loading(model.displayName)
        preloadTask = Task { [weak self] in
            do {
                try await engine.load(model: descriptor)
                guard let self = self, self.preloadedKey == key else { return }
                if !self.isGenerating { self.modelState = .ready }
            } catch {
                guard let self = self, self.preloadedKey == key else { return }
                self.preloadedKey = nil
                self.modelState = .failed(error.localizedDescription)
            }
        }
    }

    static func descriptor(for model: ImportedModel, settings: GenerationSettings) -> EngineModelDescriptor {
        return EngineModelDescriptor(name: model.name, url: model.url, engine: model.engine,
                                     keepResident: settings.keepModelInMemory,
                                     compute: settings.coreMLCompute,
                                     safetyChecker: settings.safeMode)
    }

    static func computeDescription(kind: EngineKind, settings: GenerationSettings) -> String {
        switch kind {
        case .coreML: return settings.coreMLCompute.displayName
        case .mlx: return "GPU (MLX)"
        case .preview: return "CPU (preview painter)"
        }
    }

    static func format(_ value: Double) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.1f", value)
    }
}

/// Loading state of the selected model, shown next to the model chip.
enum ModelLoadState: Equatable {
    case idle
    case loading(String)
    case ready
    case failed(String)
}

// MARK: - Upscaling

/// One "Upscale" request (waits in line while an image is being made).
struct UpscaleRequest: Identifiable {
    let id = UUID()
    let item: GalleryItem
    let factor: Int
    let upscaler: ImportedUpscaler

    /// Final size (capped at 4096 px on the longest side).
    var target: (width: Int, height: Int, capped: Bool) {
        UpscaleRunner.targetSize(width: item.metadata.width, height: item.metadata.height, factor: factor)
    }
}

/// The NEW image being made by an upscale (shown like a generating image).
struct UpscaleStatus: Equatable {
    let id: UUID
    var factor: Int
    var modelName: String
    var done: Int
    var total: Int
    var width: Int
    var height: Int
    /// Blurred copy of the original that fills in sharp, tile by tile.
    var preview: UIImage?
    var startedAt: Date

    var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }
    var percent: Int { Int((fraction * 100).rounded()) }
}

/// Sent once when an upscale was saved (for the "Upscaled 4x · Saved — View" toast).
struct UpscaleDone: Equatable {
    let id: UUID
    let item: GalleryItem
    let factor: Int
    /// The 4096 px limit made it smaller than asked.
    var capped: Bool = false

    var toastText: String {
        capped ? "Upscaled \(factor)x · Saved (max 4096 px)" : "Upscaled \(factor)x · Saved"
    }
}

extension GenerationController {
    /// Starts now, or waits in the queue when an image is being made.
    func upscale(_ item: GalleryItem, factor: Int, upscaler: ImportedUpscaler?, gallery: GalleryStore) {
        guard let upscaler = upscaler else {
            notice = UpscaleActions.noUpscalerNote
            return
        }
        queueGallery = gallery
        let request = UpscaleRequest(item: item, factor: factor, upscaler: upscaler)
        if isGenerating || queuePaused {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { pendingUpscales.append(request) }
            Haptics.light()
            return
        }
        runUpscale(request)
    }

    func removePendingUpscale(_ id: UUID) {
        withAnimation { pendingUpscales.removeAll { $0.id == id } }
    }

    func runUpscale(_ request: UpscaleRequest) {
        guard let gallery = queueGallery else { return }
        guard let source = UIImage(contentsOfFile: request.item.imageURL.path)?.cgImage else {
            notice = "Couldn't open the image to upscale."
            DispatchQueue.main.async { [weak self] in self?.startNextIfIdle() }
            return
        }
        onWillUseGPU?()
        isGenerating = true
        statusText = "Upscaling…"
        let cancel = UpscaleCancel()
        upscaleCancel = cancel
        let target = request.target
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            upscaleStatus = UpscaleStatus(id: request.id, factor: request.factor, modelName: request.upscaler.displayName,
                                          done: 0, total: 0, width: target.width, height: target.height,
                                          preview: nil, startedAt: Date())
        }
        runTask = Task { [weak self] in
            guard let self = self else { return }
            await self.freeModelsForUpscale()
            guard await ModelMemoryManager.shared.prepare(for: .upscaler, needed: 0.8e9) else {
                self.notice = ModelMemoryManager.lowMemoryMessage
                self.finishUpscale()
                return
            }
            let started = Date()
            let controller: GenerationController = self
            do {
                let outcome = try await UpscaleRunner.run(
                    image: source, modelURL: request.upscaler.url, info: request.upscaler.info,
                    factor: request.factor, cancel: cancel,
                    progress: { (done: Int, total: Int, preview: CGImage?) in
                        let picture: UIImage? = preview.map { (cg: CGImage) -> UIImage in UIImage(cgImage: cg) }
                        DispatchQueue.main.async {
                            guard controller.upscaleStatus?.id == request.id else { return }
                            controller.upscaleStatus?.done = done
                            controller.upscaleStatus?.total = total
                            if let p = picture { controller.upscaleStatus?.preview = p }
                        }
                    })
                let metadata = GenerationController.upscaledMetadata(request, image: outcome.image,
                                                                     capped: outcome.capped, seconds: Date().timeIntervalSince(started))
                let saved = try await gallery.add(image: outcome.image, metadata: metadata, original: nil)
                Haptics.light()
                self.lastUpscaled = UpscaleDone(id: UUID(), item: saved, factor: request.factor, capped: outcome.capped)
            } catch is CancellationError {
                self.notice = "Upscale stopped. The original is unchanged."
            } catch {
                self.notice = "Upscale failed: \(error.localizedDescription)"
            }
            self.finishUpscale()
        }
    }

    /// Builds the Inpaint Pro UNet for this model on disk (once), with every other model
    /// unloaded first. Runs as a job (the queue waits); Stop / Cancel pauses it and the next
    /// start resumes where it stopped. `then` runs when it's ready.
    func prepareInpaintPro(_ model: ImportedModel, then next: (() -> Void)? = nil) {
        guard !isGenerating else {
            notice = "Wait for the current picture to finish, then prepare Inpaint Pro."
            return
        }
        guard EditingModels.shared.installed else {
            notice = "Download Inpaint Pro first (Models › Editing)."
            return
        }
        isGenerating = true
        let name = model.displayName
        statusText = "Preparing Inpaint Pro for \(name)… 0%"
        inpaintPrep = 0
        inpaintPrepModel = name
        let cancel = UpscaleCancel()
        prepCancel = cancel
        let modelFolder = model.url
        let patchFolder = EditingModels.folder
        // Keep the screen awake while preparing (it takes a while).
        let wasIdleDisabled: Bool = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        runTask = Task { [weak self] in
            defer { UIApplication.shared.isIdleTimerDisabled = wasIdleDisabled }
            guard let self = self else { return }
            // Nothing else in memory: chat model, image model, upscaler.
            self.onWillUseGPU?()
            await self.freeModelsForUpscale()
            MLXEngine.clearMemoryCache()
            PendingDecode.preNote("Inpaint Pro prepare start (\(name)): \(PendingDecode.free())")
            let result: Result<InpaintProBuilder.Report, Error> = await Task.detached(priority: .userInitiated) { () -> Result<InpaintProBuilder.Report, Error> in
                do {
                    let report = try InpaintProBuilder.build(modelFolder: modelFolder, patchFolder: patchFolder,
                                                             isCancelled: { cancel.isCancelled },
                                                             progress: { (f: Double, _: String) in
                        Task { @MainActor [weak self] in
                            self?.inpaintPrep = f
                            self?.statusText = "Preparing Inpaint Pro for \(name)… \(Int(f * 100))%"
                        }
                    })
                    return .success(report)
                } catch {
                    return .failure(error)
                }
            }.value
            self.isGenerating = false
            self.statusText = ""
            self.inpaintPrep = nil
            self.inpaintPrepModel = nil
            self.prepCancel = nil
            PendingDecode.clear()
            switch result {
            case .success(let r) where r.ok:
                self.notice = r.unmatched.isEmpty ? "Inpaint Pro is ready for \(name)."
                    : "Inpaint Pro is ready for \(name) (\(r.unmatched.count) small layers skipped)."
                next?()
            case .success(let r):
                let first: String = r.unmatched.prefix(5).map { (u: String) -> String in "• " + u }.joined(separator: "\n")
                PopupCenter.shared.notice("Inpaint Pro isn't compatible with this model (\(r.unmatched.count) unmatched)",
                                          message: "\(r.unmatched.count) of \(r.total) layers didn't fit \(name), so nothing was saved and Standard editing is used.\n\nFirst ones:\n\(first)")
            case .failure(let e):
                if case InpaintProBuilder.BuildError.lowMemory(let mb) = e {
                    PopupCenter.shared.notice("Preparing paused",
                                              message: "Memory got low (\(mb) MB free), so Inpaint Pro stopped safely before the app could close. Close other apps, then tap Prepare again: it continues from the last finished layer.")
                } else if e is CancellationError {
                    self.notice = "Inpaint Pro preparation paused. It continues where it stopped next time."
                } else {
                    self.notice = "Inpaint Pro couldn't be prepared: \(e.localizedDescription)"
                }
            }
            self.startNextIfIdle()
        }
    }

    /// "Sampling (8 steps): 27.9 s · 2.1 GB free"
    static func stageLine(_ name: String, _ seconds: Double, _ free: Double) -> String {
        String(format: "%@: %.1f s · %@ free", name, seconds, ModelMemoryManager.gb(free))
    }

    /// No SD model may be in memory while upscaling: unload the engine completely first.
    private func freeModelsForUpscale() async {
        preloadTask?.cancel()
        preloadTask = nil
        if let mlx = engine as? MLXEngine {
            await mlx.unloadAndWait()
        } else {
            engine?.unload()
        }
        engine = nil
        engineKind = nil
        loadedModelPath = nil
        preloadedKey = nil
        modelState = .idle
    }

    private func finishUpscale() {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            upscaleStatus = nil
            isGenerating = false
        }
        upscaleCancel = nil
        statusText = ""
        runTask = nil
        DispatchQueue.main.async { [weak self] in self?.startNextIfIdle() }
    }

    func stopUpscale() {
        upscaleCancel?.cancel()
        statusText = "Stopping…"
    }

    static func upscaledMetadata(_ request: UpscaleRequest, image: CGImage, capped: Bool, seconds: Double) -> ImageMetadata {
        var m = request.item.metadata
        let original = "\(m.width)×\(m.height)"
        m.width = image.width
        m.height = image.height
        m.createdAt = Date()
        m.durationSeconds = seconds
        m.upscaledWith = request.upscaler.displayName
        m.upscaleFactor = request.factor
        m.upscaledFrom = original
        m.upscaleNote = capped ? "Capped at \(UpscaleRunner.maxSide) px" : nil
        m.safeHidden = nil
        m.appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return m
    }
}

extension GenerationController {
    /// Chat: frees the image model completely before the chat model loads
    /// (only when nothing is being made; returns false otherwise).
    func freeImageModelForChat() async -> Bool {
        guard !isGenerating else { return false }
        await freeModelsForUpscale()
        return true
    }

    /// True while a picture with this tag is waiting in the queue.
    func isQueued(tag: String) -> Bool {
        queue.contains { $0.tag == tag }
    }
}

extension GenerationController {
    /// Stops every job whose tag starts with `prefix` except `keep` (running or waiting).
    func cancelTags(prefix: String, except keep: String? = nil) {
        for job in queue where (job.tag ?? "").hasPrefix(prefix) && job.tag != keep {
            removeFromQueue(job.id)
        }
        if isGenerating, let t = activeTag, t.hasPrefix(prefix), t != keep {
            stop()
        }
    }

    /// True while a job whose tag starts with `prefix` is waiting.
    func isQueued(prefix: String) -> Bool {
        queue.contains { ($0.tag ?? "").hasPrefix(prefix) }
    }

    /// Stops one chat picture: the running one, or removes it from the queue.
    /// The chat card then shows "The picture was stopped." with Retry.
    func cancelTagged(_ tag: String) {
        if isGenerating && activeTag == tag {
            stop()
            return
        }
        if let job = queue.first(where: { $0.tag == tag }) {
            removeFromQueue(job.id)
        }
    }
}
