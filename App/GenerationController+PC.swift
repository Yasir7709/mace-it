import Vision
import SwiftUI
import UIKit
import CoreImage

/// Everything needed to make (or retry) one send on the PC.
struct PCRequest {
    var prompt: String
    var text: String
    var positive: String
    var negative: String
    var mode: GenerationMode
    var input: UIImage?
    var mask: UIImage?
    var settings: GenerationSettings
    var model: ImportedModel?
    var loras: [ImportedLoRA]
    var gallery: GalleryStore
    var hiddenSuffix: String?
    var isExtend: Bool
    var tag: String?
    var characterName: String?
    var promptNotes: String?
    var stageNotes: String?
    var originalPrompt: String?
    /// Extend: the auto description of the original picture ("" = none).
    var extendDescription: String? = nil
    /// Chat character picture: Qwen edit, fast preset, size, face reference.
    var chatExtra: ChatPictureExtra? = nil
    /// "Getting ready" steps measured before the job (e.g. the server check).
    var prepLines: [String] = []
    /// Imagine Edit / Extend / img2img: built by the selected model's family (nil = not an edit).
    var editRoute: PCEditRoute? = nil
    /// "Z-Image Turbo can't edit pictures — using …" (Info).
    var editNote: String? = nil
}

/// What the PC will be asked to do (worked out on the iPhone, before sending).
struct PCPlan {
    var spec: ComfyJobSpec
    var count: Int
    var baseSeed: UInt32
    var workflowText: String?
    var workflowName: String?
    /// Repaint / Extend: the full canvas and mask (pasted back after) and the uploads.
    var canvas: CGImage?
    var canvasMask: CGImage?
    var imagePNG: Data?
    var maskPNG: Data?
    var gpu: String
    var speedNote: String?
    /// Made on a Cloud GPU: temp outputs / uploads, history deleted afterwards.
    var cloud: Bool = false
    /// "Cloud GPU" / "My PC" (Info).
    var serverName: String = "My PC"
    /// Chat picture: a Qwen Image Edit of the previous picture (the uploaded image).
    var qwenInstruction: String? = nil
    var qwenLists: ComfyLists? = nil
    /// IP-Adapter face reference to upload (the character's avatar).
    var faceRefPNG: Data? = nil
    /// Qwen Image 2.1 text-to-image (the Qwen model is picked, or a chat "new" picture).
    var qwenGenerate: Bool = false
    /// Images > 1: one job with batch_size = Images instead of several jobs.
    var batchTogether: Bool = false
    /// Uploaded while getting ready (at the same time): the Qwen source picture and the
    /// face reference (avatar). `existingImageName` = already on the server (no upload).
    var qwenSourceURL: URL? = nil
    var qwenSourceImage: UIImage? = nil
    var faceSourceURL: URL? = nil
    var faceHeadCrop: Bool = false
    var existingImageName: String? = nil
    /// Z-Image Turbo / Krea 2 Turbo text-to-image (Imagine only).
    var turbo: TurboModel? = nil
    /// A chat edit / remix: SDXL img2img from the previous picture.
    var chatImg2img: Bool = false
    /// Qwen chat edit: the previous picture shows the face (no avatar sent).
    var faceShown: Bool? = nil
    /// Qwen chat edit values (steps, CFG, sampler, sigmas, resolution).
    var qwenConfig: QwenPictureConfig? = nil
    /// Picture family, hires upscaler fallback (Info).
    var familyNotes: [String] = []

    /// The model family this job loads (warm-ups for another one are stopped).
    var engine: ServerEngine {
        if qwenInstruction != nil || qwenGenerate { return .qwen }
        return turbo?.engine ?? .sdxl
    }

    func graph(_ spec: ComfyJobSpec) throws -> [String: Any] {
        let g: [String: Any]
        if let t = turbo, let l = qwenLists, let image = spec.imageName {
            // Z-Image / Krea edit: their own loaders (never CheckpointLoaderSimple).
            guard let eg = t.editGraph(lists: l, prompt: spec.positive, image: image, mask: spec.maskName,
                                       width: spec.width, height: spec.height, seed: spec.seed, denoise: spec.denoise) else {
                throw ComfyError(kind: .bad, message: "\(t.title)'s files aren't all on the server, so it can't edit this picture.")
            }
            return cloud ? ComfyWorkflow.toTemp(eg) : eg
        }
        if let t = turbo, let l = qwenLists,
           let tg = t.graph(lists: l, prompt: spec.positive, width: spec.width, height: spec.height,
                            batch: spec.batch, seed: spec.seed) {
            return cloud ? ComfyWorkflow.toTemp(tg) : tg
        }
        if qwenGenerate, let l = qwenLists,
           let qg = ComfyWorkflow.qwenGenerate(lists: l, prompt: spec.positive, width: spec.width, height: spec.height,
                                               batch: spec.batch, seed: spec.seed) {
            return qg
        }
        if let q = qwenInstruction, let l = qwenLists, let image = spec.imageName,
           let qg = ComfyWorkflow.qwenEdit(lists: l, image: image, instruction: q, seed: spec.seed, face: spec.faceRefName,
                                           config: qwenConfig ?? QwenPictureConfig()) {
            return cloud ? ComfyWorkflow.toTemp(qg) : qg
        }
        if let text = workflowText, spec.imageName == nil {
            g = try ComfyWorkflow.fill(text, j: spec)
        } else {
            g = spec.imageName == nil ? ComfyWorkflow.txt2img(spec) : ComfyWorkflow.inpaint(spec)
        }
        return cloud ? ComfyWorkflow.toTemp(g) : g
    }
}

/// The watchdog's card: the PC said nothing for a long time.
struct PCStuck: Equatable {
    let promptID: String
    let lastStatus: String
    let seconds: Double
    let seed: UInt32
}

/// What to do after a stuck job was stopped from the card.
enum PCAfterStop {
    case phone(seed: UInt32)
    case restart(seed: UInt32)
}

/// Sent → started on PC → finished on PC → preview shown → original downloaded (Info).
struct PCTiming {
    var sent: Date
    var started: Date?
    var finished: Date
    var previewShown: Date?
    var originalDone: Date? = nil
    var connection: String
    /// The first sampling step (from the WebSocket progress).
    var sampling: Date? = nil
    /// "batch 2 of 4" when several were made in one job.
    var batchLabel: String? = nil
    /// Getting ready: server check, avatar crop, uploads, building, sending.
    var prep: [String] = []
    /// The full file: its size and how long it took (download speed in Info).
    var originalBytes: Int? = nil
    var originalSeconds: Double? = nil
    /// GET /queue before sending: jobs ahead; warm-ups removed / stopped.
    var ahead: Int? = nil
    var queueLines: [String] = []

    /// "Loading models" (execution_start → first sampler step) over 3 s: ComfyUI reloaded.
    var reloaded: Bool {
        guard let s = started, let p = sampling else { return false }
        return p.timeIntervalSince(s) > 3
    }

    var lines: [String] {
        var out: [String] = []
        if let b = batchLabel { out.append("Made together: " + b) }
        if !prep.isEmpty { out.append("Getting ready:"); out.append(contentsOf: prep.map { "  · " + $0 }) }
        if let a = ahead { out.append("Ahead in queue: \(a)") }
        out.append(contentsOf: queueLines)
        if let s = started {
            out.append(String(format: "Waiting in queue: %.1f s", s.timeIntervalSince(sent)))
            if let p = sampling {
                out.append(String(format: "Loading models: %.1f s", p.timeIntervalSince(s)))
                if reloaded { out.append("Model was reloaded (engine switched)") }
                out.append(String(format: "Sampling → finished on PC: %.1f s", finished.timeIntervalSince(p)))
            } else {
                out.append(String(format: "Started → finished on PC: %.1f s", finished.timeIntervalSince(s)))
            }
        } else if let p = sampling {
            out.append(String(format: "Waiting in queue + loading models: %.1f s", p.timeIntervalSince(sent)))
            out.append(String(format: "Sampling → finished on PC: %.1f s", finished.timeIntervalSince(p)))
        } else {
            out.append(String(format: "Sent → finished on PC: %.1f s", finished.timeIntervalSince(sent)))
        }
        if let p = previewShown { out.append(String(format: "Preview shown after %.1f s", p.timeIntervalSince(finished))) }
        if let o = originalDone { out.append(String(format: "Full file after %.1f s", o.timeIntervalSince(finished))) }
        if let b = originalBytes, let s = originalSeconds, s > 0 {
            out.append(String(format: "Download speed %.1f MB/s (%.1f MB)", Double(b) / 1_048_576 / s, Double(b) / 1_048_576))
        }
        out.append("Connection: \(connection)")
        return out
    }
}

/// Pictures for the PC: scaled uploads, soft masks and pasting the original back.
enum PCImages {
    /// The compressed quick preview (webp;90, else jpeg;90). Only shown, never saved.
    static func quickPreview(_ client: ComfyClient, _ file: ComfyFile) async -> UIImage? {
        for format in ["webp;90", "jpeg;90"] {
            if let d = try? await client.download(file, preview: format, timeout: 20), let image = UIImage(data: d) {
                return image
            }
        }
        return nil
    }

    static func png(_ image: CGImage) -> Data? { UIImage(cgImage: image).pngData() }

    /// The mask at width × height, softened a little (Extend: feathered edge).
    static func mask(_ mask: CGImage, width: Int, height: Int, sigma: Double) -> CGImage? {
        guard let g = MLXImage.fitted(mask, width: width, height: height, gray: true) else { return nil }
        guard sigma > 0 else { return g }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let blurred = CIImage(cgImage: g).clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: rect)
        return CIContext(options: nil).createCGImage(blurred, from: rect) ?? g
    }

    /// The PC's result on the full canvas: only the masked area changes (soft seam).
    static func pasteBack(_ result: CGImage, canvas: CGImage, mask: CGImage) -> CGImage? {
        guard let scaled = EditPadding.resample(result, width: canvas.width, height: canvas.height) else { return nil }
        return MLXImage.composite(generated: scaled, original: canvas, mask: mask,
                                  feather: max(4, 0.012 * Double(min(canvas.width, canvas.height))))
    }

    /// The standard size (SDXL: 1024×1024, 832×1216, 1216×832, 768×1344, 1344×768 and the
    /// Fast sizes) closest in shape, then in area, to width × height.
    static func nearestTableSize(width: Int, height: Int, sdxl: Bool) -> (Int, Int) {
        let ratio = Double(max(1, width)) / Double(max(1, height))
        let area = Double(max(1, width * height))
        let choices: [SizeChoice] = SizeTable.choices(sdxl: sdxl)
        let best: SizeChoice? = choices.min { (a: SizeChoice, b: SizeChoice) -> Bool in
            score(a, ratio: ratio, area: area) < score(b, ratio: ratio, area: area)
        }
        guard let c = best else { return (width, height) }
        return (c.width, c.height)
    }

    private static func score(_ c: SizeChoice, ratio: Double, area: Double) -> Double {
        let r = Double(c.width) / Double(max(1, c.height))
        return abs(log(r / ratio)) * 10 + abs(log(Double(c.width * c.height) / area))
    }

    /// Size within the model's best area (~1 MP SDXL, ~0.6 MP SD 1.5), multiples of 64.
    static func capped(width: Int, height: Int, sdxl: Bool) -> (Int, Int) {
        let cap: Double = sdxl ? 1_100_000 : 650_000
        let area = Double(width * height)
        guard area > cap else { return (width / 64 * 64, height / 64 * 64) }
        let k = (cap / area).squareRoot()
        return (max(256, Int(Double(width) * k) / 64 * 64), max(256, Int(Double(height) * k) / 64 * 64))
    }
}

extension GenerationController {
    /// "Use my PC": true when the PC takes this send (or a quick check of the PC runs
    /// first in Auto); false = make it on the iPhone as usual.
    func routeToPC(prompt: String, mode: GenerationMode, inputImage: UIImage?, mask: UIImage?,
                   settings: GenerationSettings, model: ImportedModel?, loras: [ImportedLoRA],
                   gallery: GalleryStore, hiddenSuffix: String?, isExtend: Bool, tag: String?,
                   characterName: String?, promptNotes: String?, stageNotes: String?,
                   originalPrompt: String?, extendDescription: String? = nil, route: EngineRoute?) -> Bool {
        let pc = PCLink.shared
        var usePC = false
        switch route {
        case .pc?: usePC = true
        case .phone?: usePC = false
        case nil:
            switch pc.mode {
            case .phone: usePC = false
            case .pc: usePC = true
            case .auto:
                guard let fresh = pc.freshReachability else {
                    // Auto: check the PC (fast, cached 30 s), then start on the PC or the iPhone.
                    isGenerating = true
                    statusText = "Checking server…"
                    let checkStarted = Date()
                    Task { [weak self] in
                        let ok: Bool = await pc.checkReachable()
                        guard let self = self else { return }
                        self.pendingServerCheck = Date().timeIntervalSince(checkStarted)
                        self.isGenerating = false
                        self.statusText = ""
                        self.start(prompt: prompt, mode: mode, inputImage: inputImage, mask: mask, settings: settings,
                                   model: model, loras: loras, gallery: gallery, hiddenSuffix: hiddenSuffix,
                                   isExtend: isExtend, tag: tag, characterName: characterName, promptNotes: promptNotes,
                                   stageNotes: stageNotes, originalPrompt: originalPrompt,
                                   extendDescription: extendDescription, route: ok ? .pc : .phone)
                    }
                    return true
                }
                usePC = fresh
            }
        }
        guard usePC else { return false }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        // Extend: framing for the new canvas, same outfit / room, the auto description, and
        // no text, logos or ghosting.
        var pcText: String = text
        var pcSettings: GenerationSettings = settings
        if isExtend && mode == .edit, let m = mask?.cgImage {
            pcText = ExtendPrompt.adjust(text, mask: m, description: extendDescription)
            pcSettings.negativePrompt = PromptHelper.mergeTags(settings.negativePrompt, extra: PromptHelper.tags(ExtendPrompt.negative))
        }
        let built: BuiltPrompt = PromptBuilder.engine(prompt: pcText, hiddenSuffix: hiddenSuffix, settings: pcSettings,
                                                      addGlobalPositive: tag == nil)
        // Chat pictures: the server's SDXL checkpoint; quality tags last; every tag once.
        let isChat: Bool = tag.flatMap { chatExtras[$0] }?.isChat == true
        let tagModel: String = tag.flatMap { chatExtras[$0] }?.serverModel ?? (isChat ? pc.chatSDXLModel : pc.effectiveModel) ?? ""
        let tagged = QualityTags.apply(positive: built.positive, negative: built.negative, name: tagModel, atEnd: isChat)
        let request = PCRequest(prompt: prompt, text: text, positive: ScenePic.dedupeTags(tagged.positive), negative: tagged.negative,
                                mode: mode, input: mode == .edit ? inputImage : nil, mask: mode == .edit ? mask : nil,
                                settings: settings, model: model, loras: loras, gallery: gallery,
                                hiddenSuffix: hiddenSuffix, isExtend: isExtend, tag: tag, characterName: characterName,
                                promptNotes: promptNotes, stageNotes: stageNotes, originalPrompt: originalPrompt,
                                extendDescription: extendDescription,
                                chatExtra: tag.flatMap { chatExtras[$0] } ?? editScreenQwen(mode: mode, input: inputImage, mask: mask, text: text))
        var withPrep = request
        if let s = pendingServerCheck {
            withPrep.prepLines.append(String(format: "Server check: %.1f s", s))
            pendingServerCheck = nil
        } else {
            withPrep.prepLines.append("Server check: cached (no request)")
        }
        startOnPC(withPrep)
        return true
    }

    /// Edit Picture with "Qwen edit" on (no mask) and Qwen 2.1 on the active server: the
    /// prompt is the instruction for the picture.
    func editScreenQwen(mode: GenerationMode, input: UIImage?, mask: UIImage?, text: String) -> ChatPictureExtra? {
        if qwenSkipOnce {
            qwenSkipOnce = false
            return nil
        }
        guard mode == .edit, mask == nil, let photo = input, QwenEditOption.enabled, PCLink.shared.lists.qwenReady else { return nil }
        var x = ChatPictureExtra()
        x.qwenInstruction = text
        x.sourceImage = photo
        x.fast = false
        return x
    }

    /// Works out the PC job (model, LoRAs, speed-LoRA settings, size, uploads).
    func planForPC(_ r: PCRequest, model: String, pc: PCLink) -> PCPlan {
        var s = r.settings
        s.clamp()
        let xl = PCLink.isSDXLName(model)
        // The person's own steps / CFG / sampler, exactly (a speed LoRA's preset is only
        // the default set when it's turned on).
        var steps = s.steps
        var cfg = s.cfgScale
        // Extend with a speed LoRA on its preset: 10 steps · CFG 1.5 so the negative works.
        if r.isExtend && r.input != nil, let sp = pc.speedLoRA, sp.matches(s) {
            steps = ExtendSeam.speedSteps
            cfg = ExtendSeam.speedCFG
        }
        var mapped = ComfyWorkflow.sampler(s.sampler)
        var speedNote: String? = nil
        // Chat character pictures: the fast preset (a DMD2 / Hyper speed LoRA, its steps / CFG).
        var loraList: [(name: String, weight: Double)] = pc.enabledLoRAs
        if let x = r.chatExtra, x.fast, x.qwenInstruction == nil {
            let current: String? = loraList.first { SpeedLoRAInfo.detect(($0.name as NSString).lastPathComponent) != nil }?.name
            let pick: String? = current ?? pc.lists.loras.first { $0.lowercased().contains("dmd2") }
                ?? pc.lists.loras.first { SpeedLoRAInfo.detect(($0 as NSString).lastPathComponent)?.kind == .hyper }
            if let name = pick, let sp = SpeedLoRAInfo.detect((name as NSString).lastPathComponent) {
                if current == nil { loraList.append((name: name, weight: 1.0)) }
                steps = sp.steps
                cfg = sp.cfg
                mapped = ComfyWorkflow.sampler(sp.sampler)
                speedNote = "Chat picture fast preset: \(sp.kind.label) · \(sp.steps) steps · CFG \(GenerationController.format(sp.cfg))"
            }
        }
        // Simple › Quality on the server (new pictures): its own presets, never the iPhone's
        // LoRA switches. Fast = the server's speed LoRA; the others none, family CFG / sampler.
        var hires = false
        if let level = s.qualityLevel, r.input == nil, r.chatExtra == nil {
            let p = ServerQuality.preset(level, model: model, loras: pc.lists.loras)
            steps = p.steps
            cfg = p.cfg
            mapped = (name: p.sampler, scheduler: p.scheduler)
            loraList = loraList.filter { SpeedLoRAInfo.detect(($0.name as NSString).lastPathComponent) == nil }
            if let l = p.speedLoRA { loraList.append((name: l, weight: 1.0)) }
            hires = p.hires
            speedNote = "\(level.displayName) on \(pc.serverName): " + p.detail
                + (p.speedLoRA.map { " · " + PCLink.displayName($0) } ?? "")
        }
        if speedNote == nil, let speed = pc.speedLoRA {
            speedNote = speed.matches(s) ? "\(speed.kind.label) speed LoRA · recommended settings"
                : "\(speed.kind.label) speed LoRA · your settings (recommended: \(speed.steps) steps · CFG \(GenerationController.format(speed.cfg)) · \(speed.sampler.displayName))"
        }
        var width = s.width, height = s.height
        if xl && (min(width, height) < 512 || max(width, height) < 640) {
            let size = AspectRatio.nearest(width: width, height: height).size(sdxl: true)
            width = size.width
            height = size.height
        }
        var canvas: CGImage? = nil
        var canvasMask: CGImage? = nil
        var imagePNG: Data? = nil
        var maskPNG: Data? = nil
        var denoise: Double = 1
        var qwen: String? = nil
        var faceRef: Data? = nil
        var faceSource: URL? = nil
        var faceHead = false
        var qwenURL: URL? = nil
        var qwenImage: UIImage? = nil
        var existing: String? = nil
        var faceShown: Bool? = nil
        let isChat: Bool = r.chatExtra?.isChat == true
        if let x = r.chatExtra {
            let size: (Int, Int)? = x.sourceImage.map { (i: UIImage) -> (Int, Int) in
                (Int(i.size.width * i.scale), Int(i.size.height * i.scale))
            } ?? x.previousImage.flatMap { PCImages.pixelSize($0) }
            if let ins = x.qwenInstruction, pc.lists.qwenReady, let sz = size {
                // Qwen Image 2.1 edit: the previous chat picture (or the Edit picture), same
                // size. Chat: when the previous picture shows the face, no avatar ("keep the
                // same person"); otherwise the avatar (head and neck only) as image_2. Both are
                // prepared while getting ready, at the same time; a file already on the server is reused.
                let shown: Bool = isChat && x.previousImage.map { PCImages.showsFace($0) } == true
                faceShown = isChat ? shown : nil
                faceSource = shown ? nil : x.faceRef
                faceHead = true
                qwen = ComfyWorkflow.qwenInstruction(isChat ? ScenePic.naturalSentence(ins) : ins,
                                                     withFace: faceSource != nil, samePerson: isChat)
                qwenURL = x.sourceImage == nil ? x.previousImage : nil
                qwenImage = x.sourceImage
                existing = x.previousImage.flatMap { serverFile(for: $0, key: pc.activeKey) }
                width = sz.0
                height = sz.1
            } else if let face = x.faceRef, isChat ? pc.lists.faceRefReady : pc.lists.ipAdapter == true {
                // SDXL: the avatar's face crop as the IP-Adapter face reference.
                faceSource = face
                faceHead = isChat
            }
        }
        // Chat picture settings: every SDXL value exactly as set; a speed LoRA only when chosen.
        var chatHires: (scale: Double, steps: Int, denoise: Double)? = nil
        var clipSkip: Int = max(1, s.clipSkip)
        if isChat, qwen == nil, let c = r.chatExtra?.config?.sdxl {
            steps = c.steps
            cfg = c.cfg
            mapped = (name: c.sampler, scheduler: c.scheduler)
            clipSkip = max(1, c.clipSkip)
            loraList = loraList.filter { SpeedLoRAInfo.detect(($0.name as NSString).lastPathComponent) == nil }
            speedNote = nil
            if c.speedLoRA != .none {
                let want: SpeedLoRAKind = c.speedLoRA == .dmd2 ? .dmd2 : .hyper
                if let file = pc.lists.loras.first(where: { SpeedLoRAInfo.detect(($0 as NSString).lastPathComponent)?.kind == want }) {
                    loraList.append((name: file, weight: c.speedLoRAStrength))
                    speedNote = "Chat speed LoRA: \(PCLink.displayName(file)) · strength \(GenerationController.format(c.speedLoRAStrength))"
                } else {
                    speedNote = "Chat speed LoRA \(c.speedLoRA.title): not on \(pc.serverName)"
                }
            }
            if c.hires { chatHires = (scale: c.hiresScale, steps: c.hiresSteps, denoise: c.hiresDenoise) }
        }
        // The Qwen 2.1 model picked in the model menu: Edit Picture (no mask) = an edit,
        // new pictures (and chat "new" pictures with Qwen chosen) = Qwen text-to-image.
        // Chat pictures never use Imagine's Qwen / Z-Image / Krea model (always SDXL unless a Qwen edit).
        var qwenGen = false
        // Edits follow the route worked out before sending (a fallback may be Qwen edit).
        let wantsQwenEdit: Bool = r.editRoute.map { (e: PCEditRoute) -> Bool in e == .qwenEdit } ?? pc.usesQwenModel
        if qwen == nil, pc.lists.qwenReady, !isChat {
            if wantsQwenEdit, let photo = r.input?.cgImage, r.mask == nil {
                qwen = r.text
                imagePNG = PCImages.png(photo)
                width = photo.width
                height = photo.height
            } else if r.input == nil && (pc.usesQwenModel || r.chatExtra?.qwenGenerate == true) {
                qwenGen = true
                faceRef = nil
                width = max(256, width / 16 * 16)
                height = max(256, height / 16 * 16)
            }
        }
        // Chat edit / remix: SDXL img2img from the previous picture, at its size (the file
        // already on the server is reused).
        var chatImg2img = false
        var scaleSource: (Int, Int)? = nil
        if qwen == nil, !qwenGen, isChat, let x = r.chatExtra, let src = x.sdxlSource, let sz = PCImages.pixelSize(src) {
            chatImg2img = true
            qwenURL = src
            existing = serverFile(for: src, key: pc.activeKey)
            // The full-quality previous picture is scaled to SDXL's base size (never made
            // directly above it), then the hires fix brings it back up.
            let base: (Int, Int) = PCImages.nearestTableSize(width: sz.0, height: sz.1, sdxl: true)
            width = base.0
            height = base.1
            scaleSource = base
            denoise = min(1, max(0.05, x.denoise ?? 0.45))
        }
        // Z-Image Turbo / Krea 2 Turbo (Imagine new pictures): their own recommended settings.
        var turbo: TurboModel? = nil
        let turboAllowed: Bool = r.input == nil || r.editRoute == .turbo
        if !isChat, turboAllowed, qwen == nil, !qwenGen, let t = pc.turboModel {
            turbo = t
            // Its own sizes (1:1, 2:3, 3:2), else Imagine's shape at its default area.
            // (Edits: the picture's own size, set below.)
            if r.input != nil {
                // size set from the picture
            } else if let own = ServerSizes.turbo(t).first(where: { $0.width == s.width && $0.height == s.height }) {
                (width, height) = (own.width, own.height)
            } else {
                (width, height) = t.size(width: s.width, height: s.height)
            }
            steps = t.steps
            cfg = 1
            mapped = (name: t.sampler, scheduler: t.scheduler)
            loraList = []
            hires = false
            speedNote = "\(t.title) recommended settings: " + t.recommended
        }
        if qwen != nil || qwenGen || chatImg2img || (turbo != nil && r.input == nil) {
            // (size and upload set above)
        } else if let photo = r.input?.cgImage {
            canvas = photo
            if turbo != nil {
                // Z-Image / Krea edit: the picture's own size, rounded to steps of 64.
                (width, height) = PCEditSize.rounded64(width: photo.width, height: photo.height)
            } else {
                let work = EditSizing.working(for: CGSize(width: photo.width, height: photo.height), sdxl: xl, lowMemory: false)
                let cappedWork = PCImages.capped(width: work.0, height: work.1, sdxl: xl)
                // The PC prepares once per picture size: use the nearest standard size (the
                // result is scaled back to the exact size and pasted with the soft seam).
                (width, height) = PCImages.nearestTableSize(width: cappedWork.0, height: cappedWork.1, sdxl: xl)
            }
            // The WHOLE canvas is sent (scaled, never cropped), so the model sees all of the
            // original as context. Extend: the new area is pre-filled with the stretched edge,
            // strongly blurred, so colours and light continue.
            var sent: CGImage? = EditPadding.resample(photo, width: width, height: height)
            if r.isExtend, let m = r.mask?.cgImage, let s0 = sent {
                sent = ExtendBlend.prefill(s0, mask: m) ?? s0
            }
            imagePNG = sent.flatMap { PCImages.png($0) }
            if let m = r.mask?.cgImage {
                canvasMask = m
                // Extend: the new area + a 48 px overlap into the original (scaled to the size sent).
                let overlap: Int = max(8, Int((Double(ExtendBlend.overlapPx) * Double(width) / Double(max(1, photo.width))).rounded()))
                let maskImage: CGImage? = r.isExtend ? ExtendBlend.overlapMask(m, width: width, height: height, overlap: overlap)
                    : PCImages.mask(m, width: width, height: height, sigma: 0)
                maskPNG = maskImage.flatMap { PCImages.png($0) }
            }
            denoise = r.isExtend ? ExtendTuning.strength : min(1, max(0.05, s.strength))
        } else {
            (width, height) = PCImages.capped(width: width, height: height, sdxl: xl)
            // Illustrious never generates below ~1 MP before hires.
            if xl && !qwenGen && turbo == nil { (width, height) = PictureFamily.of(model).minimumSize(width: width, height: height) }
        }
        var seed: UInt32 = s.seed < 0 ? UInt32.random(in: 0...UInt32.max) : UInt32(s.seed)
        // Qwen chat edit: its seed mode (new each time / same as the previous picture / fixed).
        let qwenConfig: QwenPictureConfig? = (isChat && qwen != nil) ? r.chatExtra?.config?.qwen : nil
        if let q = qwenConfig {
            switch q.seedMode {
            case .random: seed = UInt32.random(in: 0...UInt32.max)
            case .fixed: seed = UInt32(max(0, min(Int(UInt32.max), q.fixedSeed)))
            case .previous:
                if let prev = r.chatExtra?.previousImage, let item = r.gallery.items.first(where: { $0.imageURL == prev }) {
                    seed = item.metadata.seed
                }
            }
        }
        // Qwen / Z-Image / Krea (natural language): exactly your words (weights removed) — no
        // tags, quality or style words (not the Settings positive prompt either), no negative.
        let natural: Bool = qwenGen || turbo != nil
        let spec = ComfyJobSpec(model: model, loras: loraList, positive: natural ? PromptWeights.strip(r.text) : r.positive,
                                negative: turbo != nil ? "" : r.negative,
                                width: width, height: height, steps: steps, cfg: cfg, sampler: mapped.name,
                                scheduler: mapped.scheduler, seed: seed, clipSkip: clipSkip, denoise: denoise,
                                inpaintConditioning: r.mask != nil)  // standard ComfyUI inpaint (InpaintModelConditioning), never Fooocus on the server
        let count: Int = max(1, min(4, s.batchSize))
        let together: Bool = count > 1 && qwen == nil && (r.chatExtra == nil || r.chatExtra?.avatarBatch == true) && r.input == nil
        var spec2 = spec
        spec2.hires = (hires || chatHires != nil) && !qwenGen && turbo == nil
        // Imagine on a server: "Full quality" SDXL sizes = base size + hires fix ×1.5 (its own steps / denoise).
        if !isChat, chatHires == nil, s.hiresFix, xl, r.input == nil, !qwenGen, turbo == nil, pc.activeWorkflow == nil {
            spec2.hires = true
            spec2.hiresScale = ServerImageSettings.current.hiresScale
            spec2.hiresSteps = max(1, s.hiresSteps)
            spec2.hiresDenoise = min(1, max(0.05, s.hiresStrength))
        }
        if let h = chatHires {
            spec2.hiresScale = h.scale
            spec2.hiresSteps = h.steps
            spec2.hiresDenoise = h.denoise
        }
        if let fw = r.chatExtra?.config?.sdxl.faceWeight, isChat { spec2.faceWeight = fw }
        let family: PictureFamily = PictureFamily.of(model)
        var familyNotes: [String] = []
        if isChat, let c = r.chatExtra?.config?.sdxl {
            spec2.faceEnd = c.faceEndValue(family)
            spec2.faceWeightType = c.faceTypeValue(family)
        }
        // SDXL: hires method (upscale model in pixel space, or latent) and the fp16-fix VAE —
        // the chat's / character's values for chat pictures, Imagine's for the rest.
        if xl && qwen == nil && !qwenGen && turbo == nil {
            let server = ServerImageSettings.current
            let chatCfg: SDXLPictureConfig? = isChat ? r.chatExtra?.config?.sdxl : nil
            let method: HiresMethod = chatCfg?.hiresMethodValue ?? server.hiresMethod
            if spec2.hires && method == .pixel {
                // The family's upscaler (anime: RealESRGAN_x4plus_anime_6B; realism: RealESRGAN_x4plus;
                // photo: 4x-UltraSharp); missing → RealESRGAN_x4plus, said in Info.
                let up = family.upscaler(pc.lists)
                spec2.hiresUpscaler = up.file
                if let n = up.note { familyNotes.append(n) }
            }
            // The family's prompt words (only added; Illustrious never gets the photo words).
            let words = family.adjust(positive: spec2.positive, negative: spec2.negative)
            spec2.positive = words.positive
            spec2.negative = words.negative
            familyNotes.insert("Family: " + family.title, at: 0)
            // Chat pictures: the request wins (outfit state, one hairstyle, requested pose / view,
            // Illustrious tag order).
            if isChat, let facts = r.chatExtra?.facts {
                let fixed = ChatPromptFinal.fix(spec2.positive, facts: facts, family: family)
                spec2.positive = fixed.positive
                if !facts.outfitChange.isEmpty { familyNotes.append("Outfit before → after: " + facts.outfitChange) }
                if !fixed.removed.isEmpty { familyNotes.append("Removed contradicting tags: " + fixed.removed.joined(separator: ", ")) }
                if facts.nude {
                    let neg: [String] = RulesStore.shared.list("chat.removedClothesNegative")
                    spec2.negative = PromptHelper.mergeTags(spec2.negative, extra: neg)
                }
            }
            if let custom = r.chatExtra?.customRules, !custom.isEmpty {
                familyNotes.append("Custom rules used: " + custom.joined(separator: ", "))
            }
            if chatCfg?.useFixVAE ?? server.vaeFix { spec2.vaeName = ServerImageSettings.fixVAE(pc.lists) }
            // Realistic models: the default negative when there's none of it yet.
            if ServerImageSettings.isRealistic(model) && !spec2.negative.lowercased().contains("lowres"),
               isChat || r.settings.negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                spec2.negative = PromptHelper.mergeTags(spec2.negative, extra: PromptHelper.tags(server.realisticNegative))
            }
        }
        // app fix › final templates per family (the originals "{prompt}" / "{negative}" change nothing).
        if let q = qwen {
            qwen = DevPromptTemplates.apply(key: "qwenEdit", positive: q, negative: "", facts: r.chatExtra?.facts,
                                            userText: r.text).positive
        } else {
            let tKey: String = DevPromptTemplates.key(family: family, turbo: turbo, qwenGenerate: qwenGen,
                                                      avatar: r.chatExtra?.avatarBatch == true)
            let tpl: (positive: String, negative: String) = DevPromptTemplates.apply(key: tKey, positive: spec2.positive,
                                                                                     negative: spec2.negative,
                                                                                     facts: r.chatExtra?.facts, userText: r.text)
            spec2.positive = tpl.positive
            spec2.negative = tpl.negative
        }
        spec2.scaleSourceTo = scaleSource
        spec2.batch = together ? count : 1
        let workflow: CustomWorkflow? = (r.input == nil && !qwenGen && turbo == nil && !isChat) ? pc.activeWorkflow : nil
        return PCPlan(spec: spec2, count: count, baseSeed: seed,
                      workflowText: workflow.flatMap { pc.workflowText($0.id) }, workflowName: workflow?.name,
                      canvas: canvas, canvasMask: canvasMask, imagePNG: imagePNG, maskPNG: maskPNG,
                      gpu: pc.system?.gpu ?? (pc.isCloud ? "GPU" : "PC"), speedNote: speedNote,
                      cloud: pc.isCloud, serverName: pc.serverName,
                      qwenInstruction: qwen, qwenLists: (qwen == nil && !qwenGen && turbo == nil) ? nil : pc.lists,
                      faceRefPNG: faceRef, qwenGenerate: qwenGen, batchTogether: together,
                      qwenSourceURL: qwenURL, qwenSourceImage: qwenImage, faceSourceURL: faceSource,
                      faceHeadCrop: faceHead, existingImageName: existing, turbo: turbo, chatImg2img: chatImg2img,
                      faceShown: faceShown, qwenConfig: qwenConfig, familyNotes: familyNotes)
    }

    func startOnPC(_ request: PCRequest) {
        var r: PCRequest = request
        let pc = PCLink.shared
        guard let client = pc.client else {
            failOnPC("Add your PC's address in Settings › Engine (e.g. 100.101.102.103:8188).", tag: r.tag)
            return
        }
        // Chat pictures: always the server's SDXL checkpoint (same model every time, nothing reloads).
        let isChat: Bool = r.chatExtra?.isChat == true
        // Chat pictures and avatars: the character's model (Realistic → Lustify, Anime → WAI).
        guard let selectedModel = r.chatExtra?.serverModel ?? (isChat ? pc.chatSDXLModel : pc.effectiveModel) else {
            failOnPC("No PC model yet. Open Settings › Engine and tap Test connection to read your PC's models.", tag: r.tag)
            return
        }
        var model: String = selectedModel
        // Edit / Extend / img2img from Imagine: built by the selected model's family (its own
        // loaders); a family that can't edit falls back to Qwen edit or the last SDXL model.
        if !isChat, r.input != nil, r.chatExtra?.qwenInstruction == nil {
            let pick: (choice: PCEditChoice?, failure: String?) = PCEditRouter.choose(selected: selectedModel,
                                                                                      hasMask: r.mask != nil, pc: pc)
            guard let c = pick.choice else {
                failOnPC(pick.failure ?? "This model can't edit pictures.", tag: r.tag)
                return
            }
            r.editRoute = c.route
            r.editNote = c.note
            model = c.model
            if let n = c.note { notice = n }
        }
        // Z-Image / Krea: the nodes must exist on this server's ComfyUI.
        if !isChat, r.input == nil || r.editRoute == .turbo, let t = pc.turboModel, let missing = t.missingMessage(pc.lists) {
            failOnPC(missing + ".", tag: r.tag)
            return
        }
        var plan: PCPlan = planForPC(r, model: model, pc: pc)
        if let n = r.editNote { plan.familyNotes.insert(n, at: 0) }
        jobs = (0..<plan.count).map { (i: Int) -> GenerationJob in
            GenerationJob(index: i, seed: plan.baseSeed &+ UInt32(i), total: plan.spec.steps)
        }
        activePrompt = r.text
        activeWidth = plan.spec.width
        activeHeight = plan.spec.height
        activeInfo = "\(pc.serverName) · \(plan.engine == .qwen ? "Qwen Image 2.1 Turbo" : PCLink.displayName(model)) · \(plan.spec.steps) steps · CFG \(GenerationController.format(plan.spec.cfg))"
        if !plan.spec.loras.isEmpty { activeInfo += " · \(plan.spec.loras.count) LoRA" + (plan.spec.loras.count == 1 ? "" : "s") }
        statusText = "Sending to your PC…"
        errorMessage = nil
        isGenerating = true
        let sendRequest: PCRequest = r
        let sendPlan: PCPlan = plan
        runTask = Task { [weak self] in
            await self?.runOnPC(sendRequest, client: client, plan: sendPlan)
        }
    }

    private func failOnPC(_ message: String, tag: String?) {
        if let t = tag { taggedFailures[t] = message }
        activeTag = nil
        PopupCenter.shared.notice("Can't use your PC yet", message: message)
    }

    func runOnPC(_ r: PCRequest, client: ComfyClient, plan: PCPlan) async {
        var spec = plan.spec
        pcRequest = r
        pcClient = client
        pcAfterStop = nil
        pcStuck = nil
        pcCleanup = CleanupJob()
        pcSavedIDs = []
        pcCleanupBlocked = false
        do {
            // Deletes that failed before are retried first.
            if plan.cloud { await ServerCleanup.shared.flush(client) }
            // 8 GB GPU: the PC chat model (LM Studio) goes out before the image model loads.
            if PCChat.shared.chatRanSinceImage && !PCLink.shared.isCloud && PCChat.shared.activeCloudServer == nil {
                statusText = "Switching to image model…"
                await PCChat.shared.unloadForPicture()
            }
            var prep: [String] = r.prepLines
            // Cloud GPU: the chat model stays for SDXL pictures; it leaves only for big engines
            // (Z-Image, Qwen, Krea) on GPUs under 80 GB.
            if plan.cloud && (PCChat.shared.activeCloudServer != nil || PCLink.shared.activeServer?.chatRoot != nil) {
                let big: Bool = plan.turbo != nil || plan.qwenGenerate || plan.qwenInstruction != nil
                if BigGPUMode.active {
                    prep.append("Chat model: kept (Big GPU)")
                } else if big {
                    statusText = "Unloading chat model…"
                    let freed = await VideoPromptWriter.freeGPU()
                    prep.append(freed.models.isEmpty ? "Chat model: not loaded"
                                : String(format: "Chat model: unloaded (big engine on a GPU under 80 GB, %.1f s)", freed.seconds))
                } else {
                    prep.append("Chat model: kept (SDXL picture)")
                }
            }
            if plan.faceSourceURL != nil || plan.qwenSourceURL != nil || plan.qwenSourceImage != nil {
                // The avatar step and the previous-picture step at the same time.
                statusText = "Uploading picture…"
                async let face: PCUpload? = prepareFace(plan, client: client)
                async let source: PCUpload? = prepareQwenSource(plan, client: client)
                let f: PCUpload? = try await face
                let s: PCUpload? = try await source
                if let f = f { spec.faceRefName = f.name; prep.append(contentsOf: f.lines) }
                if let s = s { spec.imageName = s.name; prep.append(contentsOf: s.lines) }
            }
            if let image = plan.imagePNG {
                statusText = "Uploading picture…"
                let started = Date()
                let stem = "maceit-" + String(UUID().uuidString.prefix(8)).lowercased()
                spec.imageName = try await client.uploadRetrying(png: image, name: stem + ".png", temp: plan.cloud)
                if let n = spec.imageName { pcCleanup.addUpload(n) }
                prep.append(String(format: "Upload of the picture: %.1f s", Date().timeIntervalSince(started)))
                if let mask = plan.maskPNG {
                    spec.maskName = try await client.uploadRetrying(png: mask, name: stem + "-mask.png", temp: plan.cloud)
                    if let n = spec.maskName { pcCleanup.addUpload(n) }
                }
            }
            let previews: Bool = PCLink.shared.previewsEnabled
            // Images > 1: one job makes them together (batch); otherwise one job each.
            let rounds: Int = plan.batchTogether ? 1 : jobs.count
            for i in 0..<rounds {
                if Task.isCancelled { break }
                if plan.batchTogether {
                    for k in jobs.indices { jobs[k].state = .running; jobs[k].startedAt = Date() }
                } else {
                    jobs[i].state = .running
                    jobs[i].startedAt = Date()
                }
                spec.seed = jobs[i].seed
                // A black picture is made again once (fp16-fix VAE + tiled decode).
                var blackTries = 0
                while true {
                statusText = "PC is loading the model…"
                statusText = "Building workflow…"
                let built = Date()
                let builtGraph: [String: Any] = try plan.graph(spec)
                // app fix › Workflows: an edited JSON template replaces the app's graph for this kind.
                let devKind: DevJobKind = GenerationController.devKind(plan: plan, r: r)
                var devValues: [String: Any] = DevJobs.values(spec)
                if let q = plan.qwenInstruction { devValues["instruction"] = q }
                let prepared: (graph: [String: Any], note: String?) = DevJobs.prepare(builtGraph, kind: devKind, values: devValues)
                let graph: [String: Any] = prepared.graph
                // Every model name must be in the server's list for its loader (a clear message
                // with the name instead of ComfyUI's raw error). Saved lists may be old: read once more.
                if ComfyModelCheck.firstMissing(graph, lists: PCLink.shared.lists) != nil {
                    statusText = "Checking the server's models…"
                    let fresh: ComfyLists? = try? await client.lists()
                    if let f = fresh, let still = ComfyModelCheck.firstMissing(graph, lists: f) {
                        PCLink.shared.refreshListsSoon()
                        throw ComfyError(kind: .comfy, message: PCEditRouter.missingModelMessage(still.name, loader: still.loader,
                                                                                                  server: plan.serverName))
                    }
                }
                let buildLine: String = String(format: "Building the workflow: %.2f s", Date().timeIntervalSince(built))
                    + (prepared.note.map { (n: String) -> String in " · " + n } ?? "")
                // Warm-ups waiting in the queue leave it; one running for another engine stops.
                statusText = "Checking the server queue…"
                let queueInfo: (ahead: Int?, lines: [String]) = await PCLink.shared.clearWarmUps(for: plan.engine, client: client)
                statusText = "Sending job…"
                let index: Int = i
                pcPromptID = nil
                pcServerStarted = false
                SentJobStore.shared.begin(devKind, graph: graph)
                let result: ComfyRunResult = try await client.runJob(graph, previews: previews) { [weak self] (event: ComfyEvent) in
                    Task { @MainActor in self?.pcEvent(event, index: index) }
                }
                pcCleanup.addPrompt(result.promptID)
                for file in result.files { pcCleanup.add(file) }
                pcStuck = nil
                PCChat.shared.imageRanSinceChat = true
                recordServerSpeed(result, steps: plan.qwenGenerate || plan.qwenInstruction != nil ? 8 : spec.steps)
                guard !result.files.isEmpty else { throw ComfyError(kind: .bad, message: "No picture came back.") }
                let files: [ComfyFile] = plan.batchTogether ? Array(result.files.prefix(jobs.count)) : [result.files[0]]
                do {
                    // Avatar options (one job, batch 4): the 4 previews first, shown together.
                    if plan.batchTogether && r.chatExtra?.avatarBatch == true {
                        var lines: [String] = prep + [buildLine]
                        if let q = result.queued { lines.append(String(format: "Sending the job: %.1f s", q.timeIntervalSince(result.sent))) }
                        await downloadAvatarBatch(files, r: r, plan: plan, spec: spec, result: result, client: client, prep: lines)
                    }
                    for (k, file) in files.enumerated() where !(plan.batchTogether && r.chatExtra?.avatarBatch == true) {
                        let slot: Int = plan.batchTogether ? k : index
                        var lines: [String] = prep + [buildLine]
                        if let q = result.queued { lines.append(String(format: "Sending the job: %.1f s", q.timeIntervalSince(result.sent))) }
                        try await downloadAndSave(file, slot: slot, of: files.count, r: r, plan: plan, spec: spec,
                                                  result: result, client: client, prep: lines, queue: queueInfo)
                    }
                } catch is BlackPictureError {
                    if plan.cloud { await client.deleteHistory(result.promptID) }
                    guard blackTries == 0, plan.qwenInstruction == nil, !plan.qwenGenerate, plan.turbo == nil else {
                        throw ComfyError(kind: .comfy, message: "The picture came out black, also after a retry with the fp16-fix VAE and tiled decoding. Try another sampler, or check the VAE setting.")
                    }
                    blackTries = 1
                    spec.blackRetried = true
                    spec.tiledDecode = true
                    if let v = ServerImageSettings.fixVAE(PCLink.shared.lists) { spec.vaeName = v }
                    PCLink.shared.logPC("Black picture detected, retried with the fp16-fix VAE and tiled decode")
                    statusText = "Black picture, trying again…"
                    continue
                }
                if plan.cloud { await client.deleteHistory(result.promptID) }
                break
                }
                CloudCostReminder.shared.touch()
            }
            // Everything is saved on the phone: delete the whole job from the Cloud GPU.
            if plan.cloud && !pcCleanupBlocked && !pcSavedIDs.isEmpty {
                await ServerCleanup.shared.finish(pcCleanup, client: client, ids: pcSavedIDs)
            }
        } catch let e as ComfyError {
            if Task.isCancelled || pcAfterStop != nil {
                interruptUnlessSkipped(client)
            } else {
                handlePCError(e, r)
            }
        } catch is CancellationError {
            interruptUnlessSkipped(client)
        } catch {
            if Task.isCancelled || pcAfterStop != nil {
                interruptUnlessSkipped(client)
            } else {
                handlePCError(ComfyError(kind: .bad, message: error.localizedDescription), r)
            }
        }
        pcStuck = nil
        pcSkipInterrupt = false
        pcPromptID = nil
        let after: PCAfterStop? = pcAfterStop
        pcAfterStop = nil
        finish(unloadEngine: false)
        if let a = after { await continueAfterStuck(a, r: r, client: client) }
    }

    /// One finished picture: quick preview at once, the ORIGINAL PNG at the same time (the
    /// only thing saved). `slot` = which card / batch image.
    func downloadAndSave(_ file: ComfyFile, slot: Int, of total: Int, r: PCRequest, plan: PCPlan, spec: ComfyJobSpec,
                         result: ComfyRunResult, client: ComfyClient, prep: [String] = [],
                         queue: (ahead: Int?, lines: [String]) = (nil, [])) async throws {
        statusText = "Loading full quality…"
        let downloadStart = Date()
        async let originalData: Data = ComfyClient.original(client, file)
        var timing = PCTiming(sent: result.sent, started: result.started, finished: result.finished,
                              previewShown: nil, connection: PCLink.shared.connectionLabel)
        timing.sampling = result.sampling
        if total > 1 { timing.batchLabel = "batch \(slot + 1) of \(total)" }
        timing.prep = prep
        timing.ahead = queue.ahead
        timing.queueLines = queue.lines
        // A small preview first (webp 85): shown and saved at once, so the viewer, Save,
        // Share, Animate and Edit work right away; the full PNG replaces it when it arrives.
        var previewItem: GalleryItem? = nil
        if let pdata = try? await client.download(file, preview: "webp;85", timeout: 20), UIImage(data: pdata) != nil {
            if PCImages.isBlack(pdata) { throw BlackPictureError() }
            timing.previewShown = Date()
            previewItem = try await savePCPicture(pdata, r: r, plan: plan, spec: spec, timing: timing, index: slot, isPreview: true)
            if let p = previewItem { FullFiles.markPending(p.id) }
        }
        let original: Data
        do {
            original = try await originalData
            // Almost all black (VAE overflow): made again once by the caller.
            if PCImages.isBlack(original) {
                if let p = previewItem { FullFiles.done(p.id); r.gallery.delete(p) }
                throw BlackPictureError()
            }
        } catch let b as BlackPictureError {
            throw b
        } catch is CancellationError {
            if let p = previewItem { FullFiles.done(p.id) }
            throw CancellationError()
        } catch {
            // The original is still needed on the server for the Retry: no delete for this job.
            if let p = previewItem { FullFiles.done(p.id) }
            pcCleanupBlocked = true
            offerFullQualityRetry(r, plan: plan, spec: spec, file: file, client: client, timing: timing, preview: previewItem)
            return
        }
        timing.originalBytes = original.count
        timing.originalSeconds = Date().timeIntervalSince(downloadStart)
        _ = try await savePCPicture(original, r: r, plan: plan, spec: spec, timing: timing, index: slot, replacing: previewItem)
    }

    /// Avatar options from ONE job: every small webp preview first (all shown in the 2×2 grid at
    /// once), then each original PNG replaces its preview in place.
    func downloadAvatarBatch(_ files: [ComfyFile], r: PCRequest, plan: PCPlan, spec: ComfyJobSpec,
                             result: ComfyRunResult, client: ComfyClient, prep: [String]) async {
        statusText = "Loading the \(files.count) options…"
        var timing = PCTiming(sent: result.sent, started: result.started, finished: result.finished,
                              previewShown: nil, connection: PCLink.shared.connectionLabel)
        timing.sampling = result.sampling
        timing.prep = prep + [String(format: "%d options in one job: %.0f s", files.count, result.finished.timeIntervalSince(result.sent))]
        var previews: [GalleryItem?] = []
        for (k, file) in files.enumerated() {
            var t = timing
            t.batchLabel = "option \(k + 1) of \(files.count)"
            var item: GalleryItem? = nil
            if let data = try? await client.download(file, preview: "webp;85", timeout: 20), UIImage(data: data) != nil {
                t.previewShown = Date()
                item = try? await savePCPicture(data, r: r, plan: plan, spec: spec, timing: t, index: k, isPreview: true)
                if let p = item { FullFiles.markPending(p.id) }
            }
            previews.append(item)
        }
        if let tag = r.tag {
            taggedBatchSeconds[tag] = result.finished.timeIntervalSince(result.sent)
            taggedBatches[tag] = previews.compactMap { $0 }
        }
        statusText = "Loading full quality…"
        for (k, file) in files.enumerated() {
            if Task.isCancelled { break }
            var t = timing
            t.batchLabel = "option \(k + 1) of \(files.count)"
            let started = Date()
            do {
                let data = try await ComfyClient.original(client, file)
                t.originalBytes = data.count
                t.originalSeconds = Date().timeIntervalSince(started)
                let current: GalleryItem? = previews[k].flatMap { (p: GalleryItem) -> GalleryItem? in r.gallery.items.first { $0.id == p.id } }
                let saved: GalleryItem? = try await savePCPicture(data, r: r, plan: plan, spec: spec, timing: t, index: k, replacing: current)
                // No preview came: the full picture joins the grid now.
                if previews[k] == nil, let s = saved, let tag = r.tag { taggedBatches[tag, default: []].append(s) }
            } catch {
                // The preview stays; the server copy is kept (no delete for this job).
                if let p = previews[k] { FullFiles.done(p.id) }
                pcCleanupBlocked = true
            }
        }
    }

    /// Seconds per step on this server (Quality card estimates).
    func recordServerSpeed(_ result: ComfyRunResult, steps: Int) {
        guard let s = result.sampling, steps > 0 else { return }
        let sps = result.finished.timeIntervalSince(s) / Double(steps)
        ServerTiming.shared.record(key: PCLink.shared.activeKey, secondsPerStep: sps,
                                   overhead: s.timeIntervalSince(result.sent))
    }

    /// The original PNG → (pasted back for edits) → Gallery with the full Info.
    @discardableResult
    func savePCPicture(_ original: Data, r: PCRequest, plan: PCPlan, spec: ComfyJobSpec, timing: PCTiming,
                       index: Int?, isPreview: Bool = false, replacing: GalleryItem? = nil) async throws -> GalleryItem? {
        guard let picture = UIImage(data: original), var cg = picture.cgImage else {
            throw ComfyError(kind: .bad, message: "The picture from the PC couldn't be read.")
        }
        var colourMatched: Bool? = nil
        if let canvas = plan.canvas, let mask = plan.canvasMask {
            if r.isExtend {
                // Extend: colour match on the overlap, then a 48 px feathered join; the
                // original is exactly unchanged outside that band.
                if let blended = ExtendBlend.paste(cg, canvas: canvas, mask: mask) {
                    cg = blended.0
                    colourMatched = blended.1
                }
            } else {
                cg = PCImages.pasteBack(cg, canvas: canvas, mask: mask) ?? cg
            }
        } else if let canvas = plan.canvas {
            cg = EditPadding.resample(cg, width: canvas.width, height: canvas.height) ?? cg
        }
        var t = timing
        if !isPreview { t.originalDone = Date() }
        let metadata = pcMetadata(r, plan: plan, spec: spec, image: cg, seconds: t.finished.timeIntervalSince(t.sent), timing: t,
                                  colourMatched: colourMatched)
        let saved: GalleryItem
        if let old = replacing {
            saved = try await r.gallery.replace(old, image: cg, metadata: metadata)
        } else {
            saved = try await r.gallery.add(image: cg, metadata: metadata, original: nil)
        }
        // Info › Edit & resend: the exact job that made it.
        SentJobStore.shared.attachCurrent(to: saved.id)
        // Deleted from the server only after the FULL file is saved.
        if !isPreview { pcSavedIDs.append(saved.id) }
        if let tag = r.tag, taggedResults[tag] == nil { taggedResults[tag] = saved }
        if let i = index, i < jobs.count {
            jobs[i].preview = UIImage(cgImage: cg)
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { jobs[i].state = .done }
        }
        return saved
    }

    /// The original couldn't be downloaded (3 retries): one tap Retry replaces the preview IN PLACE
    /// (same Gallery item, never a second picture); Cancel keeps the preview.
    func offerFullQualityRetry(_ r: PCRequest, plan: PCPlan, spec: ComfyJobSpec, file: ComfyFile,
                               client: ComfyClient, timing: PCTiming, preview: GalleryItem? = nil) {
        PCLink.shared.logPC("Full quality not downloaded: \(file.filename)")
        PopupCenter.shared.choice("Full quality not downloaded",
                                  message: "The picture was made on your PC, but the full-quality file didn't arrive. Retry replaces the preview; Cancel keeps the preview.",
                                  confirmTitle: "Retry", cancelTitle: "Cancel",
                                  onConfirm: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                do {
                    if let p = preview { FullFiles.markPending(p.id) }
                    let data = try await ComfyClient.original(client, file)
                    let current: GalleryItem? = preview.flatMap { (p: GalleryItem) -> GalleryItem? in r.gallery.items.first { $0.id == p.id } }
                    try await self.savePCPicture(data, r: r, plan: plan, spec: spec, timing: timing, index: nil, replacing: current)
                    if let p = preview { FullFiles.done(p.id) }
                    Haptics.light()
                } catch {
                    if let p = preview { FullFiles.done(p.id) }
                    self.offerFullQualityRetry(r, plan: plan, spec: spec, file: file, client: client, timing: timing, preview: preview)
                }
            }
        }, onCancel: {})
    }

    /// Live progress from the PC: "PC is loading the model…" until the first step, then
    /// "Sampling 5/8" with the preview when ComfyUI sends one. The watchdog's card.
    func pcEvent(_ event: ComfyEvent, index: Int) {
        guard isGenerating, index < jobs.count else { return }
        switch event {
        case .queued(let id):
            pcStuck = nil
            pcPromptID = id
            if jobs[index].step == 0 { statusText = "Waiting in the server queue…" }
        case .started:
            pcServerStarted = true
            if jobs[index].step == 0 { statusText = "PC is loading the model…" }
        case .progress(let step, let total):
            pcServerStarted = true
            pcStuck = nil
            jobs[index].step = step
            jobs[index].total = total
            statusText = "Sampling \(step)/\(total)"
        case .preview(let data):
            if let image = UIImage(data: data) { jobs[index].preview = image }
        case .stuck(let id, let last, let idle):
            pcStuck = PCStuck(promptID: id, lastStatus: last, seconds: idle, seed: jobs[index].seed)
            PCLink.shared.logPC("PC seems stuck: no message for \(Int(idle)) s · last status: \(last) · job \(id)")
        case .executing:
            pcServerStarted = true
        }
    }

    // MARK: Watchdog actions ("Your PC seems stuck")

    func pcStuckKeepWaiting() {
        withAnimation(appSpring) { pcStuck = nil }
    }

    /// Stop it on the PC (interrupt + remove from the queue), then the same job on the iPhone.
    func pcStuckMakeOnIPhone() {
        guard let s = pcStuck, let client = pcClient else { return }
        pcAfterStop = .phone(seed: s.seed)
        withAnimation(appSpring) { pcStuck = nil }
        let id = s.promptID
        Task.detached {
            await client.interrupt()
            await client.deleteFromQueue(id)
        }
        runTask?.cancel()
    }

    /// ComfyUI-Manager restart, wait until it answers again, then retry on the PC.
    func pcStuckRestart() {
        guard let s = pcStuck, let client = pcClient else { return }
        withAnimation(appSpring) { pcStuck = nil }
        Task { [weak self] in
            let ok: Bool = await client.reboot()
            guard let self = self else { return }
            if ok {
                PCLink.shared.logPC("Restart ComfyUI requested (job \(s.promptID))")
                self.statusText = "Restarting ComfyUI on your PC…"
                self.pcAfterStop = .restart(seed: s.seed)
                self.runTask?.cancel()
            } else {
                PCLink.shared.logPC("Restart ComfyUI refused or not available (job \(s.promptID))")
                PopupCenter.shared.notice("Couldn't restart remotely",
                                          message: "Couldn't restart remotely — restart ComfyUI on the PC.")
            }
        }
    }

    private func continueAfterStuck(_ after: PCAfterStop, r: PCRequest, client: ComfyClient) async {
        switch after {
        case .phone(let seed):
            var again = r
            again.settings.seed = Int(seed)
            retry(again, route: .phone)
        case .restart(let seed):
            isGenerating = true
            statusText = "Restarting ComfyUI on your PC…"
            let up: Bool = await client.waitUntilUp(seconds: 120)
            isGenerating = false
            statusText = ""
            if up {
                var again = r
                again.settings.seed = Int(seed)
                retry(again, route: .pc)
            } else {
                PCLink.shared.logPC("ComfyUI didn't come back within 2 minutes")
                PopupCenter.shared.notice("ComfyUI didn't come back",
                                          message: "Couldn't restart remotely — restart ComfyUI on the PC.")
            }
        }
    }

    func handlePCError(_ e: ComfyError, _ r: PCRequest) {
        let full = e.details.isEmpty ? e.message : e.message + "\n\n" + e.details
        PCLink.shared.lastError = full
        if let t = activeTag { taggedFailures[t] = e.message }
        switch e.kind {
        case .unreachable, .timeout:
            PCLink.shared.markUnreachable(full)
            if PCLink.shared.isCloud {
                cloudOffline(r)
                return
            }
            PopupCenter.shared.choice("PC disconnected", message: e.message, confirmTitle: "Retry on PC",
                                      cancelTitle: "Make on iPhone",
                                      onConfirm: { [weak self] in self?.retry(r, route: .pc) },
                                      onCancel: { [weak self] in self?.retry(r, route: .phone) })
        case .comfy, .bad:
            // A missing node / model: read the server's lists again (in the background).
            let lower = e.message.lowercased() + " " + e.details.lowercased()
            if lower.contains("not in") || lower.contains("does not exist") || lower.contains("missing") || lower.contains("cannot find") {
                PCLink.shared.refreshListsSoon()
            }
            // The previous picture wasn't on the server any more: upload it and try Qwen again once.
            if var x = r.chatExtra, x.qwenInstruction != nil, let prev = x.previousImage,
               PCFileCache.shared.files[prev.lastPathComponent] != nil {
                PCFileCache.shared.files[prev.lastPathComponent] = nil
                PCLink.shared.serverSession.removeAll()
                PCLink.shared.logPC("Qwen edit: the server's copy of the previous picture was gone, uploaded it again: " + e.message)
                var again = r
                if let tag = r.tag { chatExtras[tag] = x }
                x.previousImage = prev
                again.chatExtra = x
                retry(again, route: .pc)
                return
            }
            // A Qwen edit failed: once more with SDXL (the scene tags), and log it.
            if var x = r.chatExtra, x.qwenInstruction != nil {
                PCLink.shared.logPC("Qwen 2.1 edit failed, retried once with SDXL: " + e.message)
                x.qwenInstruction = nil
                // Chat: SDXL img2img from the same previous picture instead.
                if x.isChat, let prev = x.previousImage {
                    x.sdxlSource = prev
                    x.denoise = x.denoise ?? 0.45
                    x.modeReason += " · Qwen failed, SDXL img2img instead"
                }
                var again = r
                if let tag = r.tag {
                    chatExtras[tag] = x
                    again.chatExtra = x
                } else {
                    qwenSkipOnce = true
                    again.chatExtra = nil
                }
                retry(again, route: .pc)
                return
            }
            PopupCenter.shared.notice("Your PC couldn't make it",
                                      message: e.message + "\n\nThe full error is in Settings › Engine › Last PC error.")
        }
    }

    /// The Cloud GPU doesn't answer (destroyed or stopped): never hang; pick another way.
    func cloudOffline(_ r: PCRequest) {
        let name: String = PCLink.shared.serverName
        PopupCenter.shared.choice3("\(name) offline",
                                   message: "\(name) didn't answer. It may have been stopped or destroyed, or its address changed.",
                                   confirmTitle: "Use My PC", secondaryTitle: "Edit address", cancelTitle: "Use iPhone",
                                   onConfirm: { [weak self] in
            PCLink.shared.activeCloudID = nil
            if PCLink.shared.mode == .phone { PCLink.shared.mode = .pc }
            self?.retry(r, route: .pc)
        }, onSecondary: { [weak self] in
            self?.onOpenServers?()
        }, onCancel: { [weak self] in
            self?.retry(r, route: .phone)
        })
    }

    private func retry(_ r: PCRequest, route: EngineRoute) {
        guard !isGenerating else {
            notice = "Wait for the current picture, then send it again."
            return
        }
        start(prompt: r.prompt, mode: r.mode, inputImage: r.input, mask: r.mask, settings: r.settings,
              model: r.model, loras: r.loras, gallery: r.gallery, hiddenSuffix: r.hiddenSuffix, isExtend: r.isExtend,
              tag: r.tag, characterName: r.characterName, promptNotes: r.promptNotes, stageNotes: r.stageNotes,
              originalPrompt: r.originalPrompt, extendDescription: r.extendDescription, route: route)
    }

    /// Info for a PC picture: engine and GPU, PC model, LoRAs, steps, CFG, sampler /
    /// scheduler, seed, size, time on the PC, the full prompts.
    func pcMetadata(_ r: PCRequest, plan: PCPlan, spec: ComfyJobSpec, image: CGImage, seconds: Double,
                    timing: PCTiming? = nil, colourMatched: Bool? = nil) -> ImageMetadata {
        // A Qwen edit or a chat img2img is an edit too (the Mode row says so).
        let edit = r.input != nil || plan.qwenInstruction != nil || plan.chatImg2img
        var m = ImageMetadata(prompt: r.text, negativePrompt: r.settings.negativePrompt, width: image.width, height: image.height,
                              steps: spec.steps, cfgScale: spec.cfg, sampler: r.settings.sampler, seed: spec.seed,
                              strength: edit && plan.qwenInstruction == nil ? spec.denoise : nil, mode: edit ? .edit : .generate,
                              modelName: PCLink.displayName(spec.model), engine: .mlx, clipSkip: spec.clipSkip,
                              tiledVAE: false,
                              loras: spec.loras.map { (l: (name: String, weight: Double)) -> ImageMetadata.LoRAUse in
                                  ImageMetadata.LoRAUse(name: PCLink.displayName(l.name), weight: l.weight,
                                                        appliedLayers: nil, totalLayers: nil)
                              },
                              createdAt: Date(), durationSeconds: seconds,
                              appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
        m.remoteEngine = "\(plan.serverName) · \(plan.gpu)"
        m.remoteSampler = "\(spec.sampler) · \(spec.scheduler)"
        m.remoteSeconds = seconds
        m.finalPrompt = spec.positive
        m.finalNegativePrompt = spec.negative
        // Chat pictures: the top Prompt section shows exactly what was sent.
        if r.chatExtra?.isChat == true {
            m.prompt = spec.positive
            m.negativePrompt = spec.negative
        }
        m.paintedArea = r.mask != nil ? true : nil
        m.characterName = r.characterName
        m.promptNotes = r.promptNotes
        if edit, let c = plan.canvas {
            m.workingSize = "Original \(c.width)×\(c.height) → made on the PC at \(spec.width)×\(spec.height)"
            m.editEngine = "My PC (ComfyUI)"
        }
        if let o = r.originalPrompt {
            m.originalPrompt = o
            m.helperPrompt = r.text
        }
        var lines: [String] = []
        if let chat = r.stageNotes { lines.append(chat) }
        lines.append(String(format: "Time on PC (queue → done): %.1f s", seconds))
        if let t = timing { lines.append(contentsOf: t.lines) }
        lines.append("PC model: \(spec.model)")
        if let w = plan.workflowName { lines.append("Custom workflow: \(w)") }
        if spec.blackRetried { lines.append("Black picture detected, retried (fp16-fix VAE, tiled decode)") }
        lines.append(contentsOf: addedWordsLines(r, plan: plan, spec: spec))
        lines.append(contentsOf: plan.familyNotes)
        if spec.hires {
            lines.append("Hires method: " + (spec.hiresUpscaler.map { "upscale model (" + PCLink.displayName($0) + ")" } ?? "latent"))
        }
        lines.append("VAE: " + (spec.vaeName.map { PCLink.displayName($0) + " (fp16-fix)" } ?? "the model's own") + (spec.tiledDecode ? " · tiled decode" : ""))
        if let note = plan.speedNote { lines.append(note) }
        // Qwen pictures: Qwen settings only (no SDXL model, CLIP skip, SDXL prompt / negative).
        if plan.qwenInstruction != nil || plan.qwenGenerate {
            let sent: String = plan.qwenInstruction ?? spec.positive
            m.modelName = "Qwen Image 2.1 Turbo"
            let speed: QwenSpeed = plan.qwenLists.map { QwenSpeed.detect($0) } ?? .turboModel
            let q: QwenPictureConfig = (plan.qwenConfig ?? QwenPictureConfig()).effective(speed)
            m.steps = q.manualSigmas ? 8 : q.steps
            lines.append("Edit model: " + (plan.qwenLists?.qwenUnet.map { PCLink.displayName($0) } ?? "Qwen Image 2.1"))
            lines.append("Speed LoRA: " + speed.label)
            lines.append(String(format: "Edit time: %.1f s", seconds))
            m.cfgScale = q.cfg
            m.remoteSampler = q.sampler + " · " + (q.manualSigmas ? "manual turbo sigmas" : q.scheduler)
            m.loras = []
            m.negativePrompt = ""
            m.finalPrompt = sent
            m.finalNegativePrompt = nil
            if r.chatExtra?.isChat == true { m.prompt = sent }
            m.qwen = true
            lines = lines.filter { !$0.hasPrefix("PC model:") && !$0.contains(" preset") && !$0.contains(" on \(plan.serverName):") }
            lines.append("Engine: Qwen Image 2.1 Turbo · \(m.steps) steps · \(m.remoteSampler ?? "") · CFG \(GenerationController.format(q.cfg))"
                         + (q.resolution > 0 ? " · resolution \(q.resolution)" : " · resolution: same as input"))
            lines.append((plan.qwenInstruction != nil ? "Instruction sent: " : "Prompt sent: ") + sent)
            if plan.qwenInstruction != nil && r.chatExtra?.isChat != true {
                lines.append("References: previous picture" + ((plan.faceSourceURL != nil || plan.faceRefPNG != nil) ? " + avatar (head and neck, face only)" : " · avatar: no"))
            }
            if r.chatExtra?.isChat != true { lines.append("Seed: \(spec.seed)") }
        }
        if let t = plan.turbo {
            m.modelName = t.title
            m.remoteSampler = "\(t.sampler) · \(t.scheduler)"
            m.loras = []
            m.negativePrompt = ""
            m.finalNegativePrompt = nil
            m.qwen = true
            lines = lines.filter { !$0.hasPrefix("PC model:") }
            lines.append("Engine: \(t.title) · \(t.steps) steps · \(t.sampler) · \(t.scheduler) · CFG 1")
            lines.append("Prompt sent: " + spec.positive)
            lines.append("Seed: \(spec.seed)")
        }
        if let x = r.chatExtra, x.isChat {
            lines.append(contentsOf: chatPictureLines(x, plan: plan, spec: spec))
        }
        if r.isExtend && r.mask != nil {
            lines.append("Extend context sent: whole canvas \(spec.width)×\(spec.height) (InpaintModelConditioning)")
            lines.append("Mask: new area + \(ExtendBlend.overlapPx) px overlap · feather \(ExtendBlend.featherPx) px")
            lines.append("Pre-fill: stretched edge, strongly blurred")
            lines.append("Colour match: " + ((colourMatched ?? false) ? "on" : "off"))
            lines.append(String(format: "Denoise: %.0f%%", spec.denoise * 100))
            lines.append("Extend quality: \(ExtendQuality.current.title)" + (ExtendQuality.current == .best ? " (CFG 1.5 · 10 steps)" : " (CFG 1 · 8 steps)"))
            if let d = r.extendDescription, !d.isEmpty { lines.append("Auto description: " + d) }
        }
        m.stageTimes = lines.joined(separator: "\n")
        return m
    }

    // MARK: Upscale on the PC

    /// Upscale on the server: the original PNG → the server's upscale model → ImageScaleBy
    /// (the chosen factor) → optional "Upscale + refine" (SDXL img2img 0.3, tiled VAE) → download.
    func upscaleOnPC(_ item: GalleryItem, factor: Int, gallery: GalleryStore) {
        let pc = PCLink.shared
        guard !isGenerating else {
            notice = "Wait for the current picture, then upscale on \(pc.serverName)."
            return
        }
        guard let client = pc.client, let model = pc.effectiveUpscaler else {
            notice = "\(pc.serverName) has no upscale models (ComfyUI/models/upscale_models)."
            return
        }
        guard let png: Data = try? Data(contentsOf: item.imageURL), let source = UIImage(data: png)?.cgImage else {
            notice = "Couldn't open the image to upscale."
            return
        }
        let refine: UpscaleRefine? = PCLink.upscaleRefine ? upscaleRefine(for: item, pc: pc) : nil
        let serverName: String = pc.serverName
        isGenerating = true
        statusText = "Upscaling on \(serverName)…"
        runTask = Task { [weak self] in
            guard let self = self else { return }
            let started = Date()
            do {
                let cloud: Bool = PCLink.shared.isCloud
                let pngData: Data = item.imageURL.pathExtension.lowercased() == "png" ? png : (PCImages.png(source) ?? png)
                if cloud { await ServerCleanup.shared.flush(client) }
                let name = try await client.uploadRetrying(png: pngData, name: "maceit-up-" + String(UUID().uuidString.prefix(8)).lowercased() + ".png",
                                                           temp: cloud)
                let builtUp: [String: Any] = ComfyWorkflow.serverUpscale(imageName: name, model: model, factor: Double(factor), refine: refine)
                let graph: [String: Any] = DevJobs.prepare(builtUp, kind: .upscale,
                                                           values: ["image": name, "model": model, "factor": factor]).graph
                SentJobStore.shared.begin(.upscale, graph: cloud ? ComfyWorkflow.toTemp(graph) : graph)
                let ran = try await client.runCollecting(cloud ? ComfyWorkflow.toTemp(graph) : graph) { [weak self] (e: ComfyEvent) in
                    Task { @MainActor in
                        if case .progress(let s, let t) = e { self?.statusText = "Upscaling on \(serverName)… \(s)/\(t)" }
                    }
                }
                var upJob: CleanupJob = ran.job
                upJob.addUpload(name)
                guard let d = ran.datas.first, let ui = UIImage(data: d), let big = ui.cgImage else {
                    throw ComfyError(kind: .bad, message: "The upscaled picture couldn't be read.")
                }
                let seconds: Double = Date().timeIntervalSince(started)
                var m = item.metadata
                m.upscaledFrom = "\(m.width)×\(m.height)"
                m.width = big.width
                m.height = big.height
                m.createdAt = Date()
                m.durationSeconds = seconds
                m.upscaledWith = PCLink.displayName(model) + " (\(serverName))"
                m.upscaleFactor = factor
                m.upscaleNote = "Upscaled on: \(serverName) · \(PCLink.displayName(model)) · ×\(factor) · "
                    + String(format: "%.1f s", seconds)
                    + (refine.map { " · refined (SDXL img2img, denoise \(GenerationController.format($0.denoise)), tiled VAE)" } ?? "")
                m.safeHidden = nil
                let saved = try await gallery.add(image: big, metadata: m, original: nil)
                SentJobStore.shared.attachCurrent(to: saved.id)
                if cloud { await ServerCleanup.shared.finish(upJob, client: client, ids: [saved.id]) }
                Haptics.light()
                CloudCostReminder.shared.touch()
                self.lastUpscaled = UpscaleDone(id: UUID(), item: saved, factor: factor, capped: false)
            } catch is CancellationError {
                Task.detached { await client.interrupt() }
                self.notice = "Upscale stopped. The original is unchanged."
            } catch let e as ComfyError {
                PCLink.shared.lastError = e.details.isEmpty ? e.message : e.message + "\n\n" + e.details
                if Task.isCancelled {
                    Task.detached { await client.interrupt() }
                } else {
                    PopupCenter.shared.notice(e.kind == .unreachable ? "\(serverName) not reachable" : "\(serverName) couldn't upscale it", message: e.message)
                }
            } catch {
                self.notice = "Upscale failed: \(error.localizedDescription)"
            }
            self.isGenerating = false
            self.statusText = ""
            self.runTask = nil
            self.startNextIfIdle()
        }
    }

    /// "Upscale + refine": the original prompt and model (when the server has it, else its
    /// SDXL checkpoint), denoise 0.3.
    func upscaleRefine(for item: GalleryItem, pc: PCLink) -> UpscaleRefine? {
        let m = item.metadata
        let byName: String? = pc.lists.checkpoints.first { PCLink.displayName($0) == m.modelName }
        guard let ckpt = byName ?? pc.chatSDXLModel else { return nil }
        let mapped = ComfyWorkflow.sampler(m.sampler)
        let positive: String = m.finalPrompt ?? m.prompt
        let negative: String = m.finalNegativePrompt ?? m.negativePrompt
        var r = UpscaleRefine(checkpoint: ckpt, positive: positive, negative: negative, steps: max(8, min(30, m.steps)),
                              cfg: m.cfgScale, sampler: mapped.name, scheduler: mapped.scheduler, seed: m.seed)
        if ServerImageSettings.current.vaeFix { r.vae = ServerImageSettings.fixVAE(pc.lists) }
        return r
    }
}

extension PCLink {
    /// "SDXL/waiIllustrious_v140.safetensors" → "waiIllustrious_v140"
    static func displayName(_ file: String) -> String {
        if file == PCLink.qwenModelID { return "Qwen Image 2.1 Turbo" }
        if let t = TurboModel(rawValue: file) { return t.title }
        return ((file as NSString).lastPathComponent as NSString).deletingPathExtension
    }
}

extension PCImages {
    /// The avatar cut to head and neck (no clothing visible): around the detected face,
    /// or the top-centre of the picture when no face is found.
    static func headCrop(_ image: CGImage) -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var rect = CGRect(x: w * 0.2, y: 0, width: w * 0.6, height: h * 0.45)
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        if (try? handler.perform([request])) != nil,
           let face = (request.results ?? []).max(by: { $0.boundingBox.width < $1.boundingBox.width }) {
            // Vision: normalised, origin bottom-left → pixels, origin top-left.
            let b = face.boundingBox
            let fx = b.minX * w, fw = b.width * w
            let fy = (1 - b.maxY) * h, fh = b.height * h
            let top = max(0, fy - fh * 0.45)
            let bottom = min(h, fy + fh * 1.3)          // chin + neck, stopping above the shoulders
            let left = max(0, fx - fw * 0.35), right = min(w, fx + fw * 1.35)
            rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
        return image.cropping(to: rect.integral) ?? image
    }
}

// MARK: Getting ready faster (cached crops, files already on the server, parallel uploads)

/// One prepared upload: the LoadImage name and the time lines for Info.
struct PCUpload {
    let name: String
    let lines: [String]
}

/// What's already done for the server: avatar crops (per character) and files known to be
/// on a server (chat pictures in ComfyUI's temp folder, uploaded avatars).
@MainActor
final class PCFileCache {
    static let shared = PCFileCache()
    /// Gallery id → (server key, LoadImage name like "MaceItAI_00012_.png [temp]").
    var files: [String: (key: String, name: String)] = [:]
    /// Avatar path + date → head-and-neck JPEG.
    var crops: [String: Data] = [:]
    /// Gallery file → the picture shows a face (Qwen chat edits: avatar only when it doesn't).
    var faces: [String: Bool] = [:]
    private init() {}
}

extension PCImages {
    /// JPEG at quality 92 (uploads are smaller and faster than PNG).
    static func jpeg(_ image: CGImage) -> Data? {
        UIImage(cgImage: image).jpegData(compressionQuality: 0.92)
    }

    /// Pixel size without decoding the picture.
    static func pixelSize(_ url: URL) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        return (w, h)
    }
}

extension GenerationController {
    /// The LoadImage name of a gallery picture still on this server (made there with
    /// PreviewImage), or nil.
    func serverFile(for url: URL, key: String) -> String? {
        // Privacy: files are deleted from the server after each job, so a file from an
        // earlier job is never reused: every step uploads from the phone again.
        nil
    }

    func recordServerFile(_ galleryID: String, file: ComfyFile) {
        let path = file.subfolder.isEmpty ? file.filename : file.subfolder + "/" + file.filename
        PCFileCache.shared.files[galleryID] = (PCLink.shared.activeKey, path + " [\(file.type)]")
    }

    /// The face reference: the head-and-neck crop is made once per character (avatar) and
    /// uploaded once per server session; later jobs reuse the server's file name.
    func prepareFace(_ plan: PCPlan, client: ComfyClient) async throws -> PCUpload? {
        guard let url = plan.faceSourceURL else { return nil }
        let date: Double = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let avatarKey = url.path + "#\(Int(date))#" + (plan.faceHeadCrop ? "head" : "full")
        let sessionKey = PCLink.shared.activeKey + "|" + avatarKey
        _ = sessionKey
        var lines: [String] = []
        let data: Data
        if let cached = PCFileCache.shared.crops[avatarKey] {
            data = cached
            lines.append("Avatar crop: reused")
        } else {
            let started = Date()
            let head: Bool = plan.faceHeadCrop
            let made: Data? = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let img = UIImage(contentsOfFile: url.path)?.cgImage else { return nil }
                return PCImages.jpeg(head ? PCImages.headCrop(img) : img)
            }.value
            guard let d = made else { return nil }
            data = d
            PCFileCache.shared.crops[avatarKey] = d
            lines.append(String(format: "Avatar crop: %.1f s", Date().timeIntervalSince(started)))
        }
        let up = Date()
        let name = try await client.uploadRetrying(png: data, name: "maceit-face-" + String(UUID().uuidString.prefix(8)).lowercased() + ".jpg",
                                           temp: plan.cloud)
        lines.append(String(format: "Upload of the avatar: %.1f s", Date().timeIntervalSince(up)))
        pcCleanup.addUpload(name)
        return PCUpload(name: name, lines: lines)
    }

    /// The picture Qwen edits: loaded straight from the server's temp folder when it was
    /// made there; otherwise uploaded once as a JPEG (quality 92, its own size).
    func prepareQwenSource(_ plan: PCPlan, client: ComfyClient) async throws -> PCUpload? {
        if let existing = plan.existingImageName {
            return PCUpload(name: existing, lines: ["Previous picture: already on the server (no upload)"])
        }
        let url: URL? = plan.qwenSourceURL
        let image: UIImage? = plan.qwenSourceImage
        guard url != nil || image != nil else { return nil }
        let started = Date()
        // Edits always start from the full-quality original, uploaded as PNG (never the preview).
        let data: Data? = await Task.detached(priority: .userInitiated) { () -> Data? in
            if let i = image { return i.pngData() }
            guard let u = url else { return nil }
            if u.pathExtension.lowercased() == "png", let raw = try? Data(contentsOf: u) { return raw }
            guard let img = UIImage(contentsOfFile: u.path)?.cgImage else { return nil }
            return PCImages.png(img)
        }.value
        guard let d = data else { return nil }
        let name = try await client.uploadRetrying(png: d, name: "maceit-" + String(UUID().uuidString.prefix(8)).lowercased() + ".png",
                                           temp: plan.cloud)
        pcCleanup.addUpload(name)
        return PCUpload(name: name, lines: [String(format: "Upload of the previous picture: %.1f s", Date().timeIntervalSince(started))])
    }
}

// MARK: One chat picture at a time per chat

extension GenerationController {
    /// Stops the server job without POST /interrupt when it was only taken out of the queue.
    func interruptUnlessSkipped(_ client: ComfyClient) {
        if pcSkipInterrupt {
            pcSkipInterrupt = false
            return
        }
        Task.detached { await client.interrupt() }
    }

    /// A newer chat message needs a picture: the running chat picture `tag` is dropped if the
    /// server hasn't started it yet (POST /queue delete; never an interrupt).
    func dropIfNotStartedOnServer(tag: String) {
        guard isGenerating, activeTag == tag, !pcServerStarted, let id = pcPromptID, let client = pcClient else { return }
        pcSkipInterrupt = true
        taggedFailures[tag] = "Skipped: a newer picture replaced it."
        Task.detached { await client.deleteFromQueue(id) }
        runTask?.cancel()
    }
}

extension PCImages {
    /// The picture shows a face (Vision), cached per file.
    @MainActor
    static func showsFace(_ url: URL) -> Bool {
        if let known = PCFileCache.shared.faces[url.lastPathComponent] { return known }
        var found = false
        if let image = UIImage(contentsOfFile: url.path)?.cgImage {
            let request = VNDetectFaceRectanglesRequest()
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            if (try? handler.perform([request])) != nil {
                found = (request.results ?? []).contains { $0.boundingBox.width > 0.04 }
            }
        }
        PCFileCache.shared.faces[url.lastPathComponent] = found
        return found
    }
}

extension GenerationController {
    /// Info for a chat picture: mode, the engine actually used, why that mode, references,
    /// denoise (edit / remix) and seed.
    func chatPictureLines(_ x: ChatPictureExtra, plan: PCPlan, spec: ComfyJobSpec) -> [String] {
        var out: [String] = []
        let mode: String = x.picMode?.rawValue ?? "new"
        out.append("Chat picture mode: \(mode) · chosen by: " + (x.modeReason.isEmpty ? "model" : x.modeReason))
        let engine: String
        if plan.qwenInstruction != nil {
            engine = "Qwen Image 2.1 Turbo (edit)"
        } else if plan.chatImg2img {
            engine = "SDXL img2img · " + PCLink.displayName(spec.model)
        } else {
            engine = "SDXL text-to-image · " + PCLink.displayName(spec.model)
        }
        out.append("Engine used: " + engine)
        if x.serverModel != nil { out.append("Model: " + PCLink.displayName(spec.model) + " (the character's model, its best settings)") }
        var refs: [String] = []
        if plan.qwenInstruction != nil || plan.chatImg2img { refs.append("previous picture") }
        if plan.qwenInstruction != nil {
            if plan.faceSourceURL != nil { refs.append("avatar face crop (image_2: the previous picture shows no face)") }
            else if plan.faceShown == true { refs.append("no avatar (the previous picture shows the face)") }
        } else if spec.faceRefName != nil {
            refs.append("avatar (IP-Adapter face)")
        }
        out.append("References: " + (refs.isEmpty ? "none" : refs.joined(separator: " + ")))
        if plan.chatImg2img { out.append(String(format: "Denoise: %.2f", spec.denoise)) }
        out.append("Outfit state: " + (x.outfitState.isEmpty ? "(not set)" : x.outfitState))
        out.append("Location: " + (x.location.isEmpty ? "(not set)" : x.location))
        if !x.extraNegative.isEmpty { out.append("Negative for removed clothes: " + x.extraNegative) }
        if plan.qwenInstruction == nil {
            let c: SDXLPictureConfig = x.config?.sdxl ?? SDXLPictureConfig()
            func src(_ key: String) -> String { x.configSources["sdxl." + key] ?? "character" }
            let face: String
            if !c.faceRef {
                face = "off (" + src("faceRef") + (PictureFamily.of(spec.model).isIllustrious ? "; Illustrious: off unless turned on by hand" : "") + ")"
            } else if spec.faceRefName != nil {
                face = "on (" + src("faceRef") + ") · weight \(GenerationController.format(spec.faceWeight)) · end \(Int(spec.faceEnd * 100))% · \(spec.faceWeightType) (avatar face crop, PLUS FACE)"
            } else {
                face = "not installed on server"
            }
            out.append("Face reference: " + face)
            if spec.hires {
                let fw = Int(Double(spec.width) * spec.hiresScale) / 8 * 8, fh = Int(Double(spec.height) * spec.hiresScale) / 8 * 8
                out.append("Hires fix: \(spec.width)×\(spec.height) → \(fw)×\(fh) · ×\(GenerationController.format(spec.hiresScale)) · "
                           + "\(spec.hiresSteps ?? max(10, spec.steps / 2)) steps · denoise \(GenerationController.format(spec.hiresDenoise))" + " (" + src("hires") + ")")
            } else {
                out.append("Hires fix: off (" + src("hires") + ") · \(spec.width)×\(spec.height)")
            }
            out.append("Steps \(spec.steps) (" + src("steps") + ") · CFG \(GenerationController.format(spec.cfg)) (" + src("cfg") + ") · Sampler: \(spec.sampler) (" + src("sampler") + ") · Scheduler: \(spec.scheduler) (" + src("scheduler") + ") · CLIP skip \(spec.clipSkip) (" + src("clipSkip") + ")")
            out.append("Face reference (" + src("faceRef") + ") · VAE (" + src("vaeFix") + ")")
            out.append("Sent: \(spec.steps) steps · CFG \(GenerationController.format(spec.cfg)) · \(spec.sampler) · \(spec.scheduler) · CLIP skip \(spec.clipSkip)"
                       + (spec.loras.isEmpty ? "" : " · LoRAs: " + spec.loras.map { "\(PCLink.displayName($0.name)) \(GenerationController.format($0.weight))" }.joined(separator: ", ")))
            if !c.warnings.isEmpty { out.append("Note: " + c.warnings.joined(separator: " ")) }
        }
        out.append("Seed: \(spec.seed)")
        return out
    }
}

/// The downloaded picture was almost all black (runOnPC makes it again once).
struct BlackPictureError: Error {}

extension PCImages {
    /// Average brightness under 3 % (checked on a 32×32 copy).
    static func isBlack(_ data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: 32] as CFDictionary) else {
            return false
        }
        let w = 32, h = 32
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(thumb, in: CGRect(x: 0, y: 0, width: w, height: h))
        var total = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            total += Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])
        }
        let average = Double(total) / Double(w * h * 3) / 255.0
        return average < 0.03
    }
}

// MARK: Avatar hires (the chosen avatar option)

extension GenerationController {
    /// Hires fix for the chosen avatar on the server: the family's upscale model to ×1.5,
    /// then SDXL img2img (the family's denoise, 20 steps) with the character's model.
    func hiresAvatar(_ item: GalleryItem, character: ChatCharacter, tag: String, gallery: GalleryStore) {
        let pc = PCLink.shared
        guard !isGenerating, let client = pc.client, let ckpt = pc.characterModel(character),
              let png: Data = try? Data(contentsOf: item.imageURL) else { return }
        let family = PictureFamily.of(ckpt)
        guard let upscaler: String = family.upscaler(pc.lists).file ?? pc.effectiveUpscaler else { return }
        let m = item.metadata
        let mapped = ComfyWorkflow.sampler(m.sampler)
        var refine = UpscaleRefine(checkpoint: ckpt, positive: m.finalPrompt ?? m.prompt, negative: m.finalNegativePrompt ?? m.negativePrompt,
                                   steps: PictureFamily.hiresSteps, cfg: m.cfgScale, sampler: mapped.name, scheduler: mapped.scheduler,
                                   seed: m.seed &+ 1)
        refine.denoise = family.hiresDenoise
        if ServerImageSettings.current.vaeFix { refine.vae = ServerImageSettings.fixVAE(pc.lists) }
        isGenerating = true
        statusText = "Sharpening the avatar…"
        runTask = Task { [weak self] in
            guard let self = self else { return }
            let started = Date()
            do {
                let cloud: Bool = pc.isCloud
                if cloud { await ServerCleanup.shared.flush(client) }
                let name = try await client.uploadRetrying(png: png, name: "maceit-av-" + String(UUID().uuidString.prefix(8)).lowercased() + ".png",
                                                           temp: cloud)
                let builtAv: [String: Any] = ComfyWorkflow.serverUpscale(imageName: name, model: upscaler, factor: 1.5, refine: refine)
                let graph: [String: Any] = DevJobs.prepare(builtAv, kind: .upscale, values: ["image": name, "model": upscaler]).graph
                SentJobStore.shared.begin(.upscale, graph: cloud ? ComfyWorkflow.toTemp(graph) : graph)
                let ran = try await client.runCollecting(cloud ? ComfyWorkflow.toTemp(graph) : graph) { (_: ComfyEvent) in }
                var avJob: CleanupJob = ran.job
                avJob.addUpload(name)
                if let d = ran.datas.first, let big = UIImage(data: d)?.cgImage {
                    var meta = m
                    meta.upscaledFrom = "\(m.width)×\(m.height)"
                    meta.width = big.width
                    meta.height = big.height
                    meta.createdAt = Date()
                    meta.durationSeconds = Date().timeIntervalSince(started)
                    meta.upscaleNote = "Avatar hires fix: \(PCLink.displayName(upscaler)) ×1.5 · denoise \(GenerationController.format(family.hiresDenoise)) · \(family.title)"
                    let saved = try await gallery.add(image: big, metadata: meta, original: nil)
                    SentJobStore.shared.attachCurrent(to: saved.id)
                    self.taggedResults[tag] = saved
                    if cloud { await ServerCleanup.shared.finish(avJob, client: client, ids: [saved.id]) }
                }
            } catch {
                PCLink.shared.logPC("Avatar hires failed: " + error.localizedDescription)
            }
            self.isGenerating = false
            self.statusText = ""
            self.runTask = nil
            self.startNextIfIdle()
        }
    }
}

extension GenerationController {
    /// Info: every word the app added to your prompt, and why.
    func addedWordsLines(_ r: PCRequest, plan: PCPlan, spec: ComfyJobSpec) -> [String] {
        if plan.turbo != nil || plan.qwenGenerate || plan.qwenInstruction != nil {
            return ["Words added by the app: none (natural-language model)"]
        }
        let yours = Set(ScenePic.splitTags(r.text).map { ScenePic.plainTag($0) })
        let added: [String] = ScenePic.splitTags(spec.positive).filter { (t: String) -> Bool in
            let p = ScenePic.plainTag(t)
            return !yours.contains(p) && !r.text.lowercased().contains(p)
        }
        guard !added.isEmpty else { return ["Words added by the app: none"] }
        var why: [String] = []
        if !r.settings.positivePrompt.trimmingCharacters(in: .whitespaces).isEmpty { why.append("your Positive prompt (Settings)") }
        if r.chatExtra?.isChat == true { why.append("the character's look, outfit and scene") }
        if QualityTags.enabled { why.append("auto quality tags") }
        if !plan.familyNotes.isEmpty { why.append("the model family's words") }
        return ["Words added by the app: " + added.joined(separator: ", "),
                "Why: " + (why.isEmpty ? "prompt rules" : why.joined(separator: ", "))]
    }
}
