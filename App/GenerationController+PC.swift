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

    func graph(_ spec: ComfyJobSpec) throws -> [String: Any] {
        if let text = workflowText, spec.imageName == nil { return try ComfyWorkflow.fill(text, j: spec) }
        return spec.imageName == nil ? ComfyWorkflow.txt2img(spec) : ComfyWorkflow.inpaint(spec)
    }
}

/// Pictures for the PC: scaled uploads, soft masks and pasting the original back.
enum PCImages {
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
                   originalPrompt: String?, route: EngineRoute?) -> Bool {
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
                    statusText = "Checking your PC…"
                    Task { [weak self] in
                        let ok: Bool = await pc.checkReachable()
                        guard let self = self else { return }
                        self.isGenerating = false
                        self.statusText = ""
                        self.start(prompt: prompt, mode: mode, inputImage: inputImage, mask: mask, settings: settings,
                                   model: model, loras: loras, gallery: gallery, hiddenSuffix: hiddenSuffix,
                                   isExtend: isExtend, tag: tag, characterName: characterName, promptNotes: promptNotes,
                                   stageNotes: stageNotes, originalPrompt: originalPrompt, route: ok ? .pc : .phone)
                    }
                    return true
                }
                usePC = fresh
            }
        }
        guard usePC else { return false }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let built: BuiltPrompt = PromptBuilder.engine(prompt: text, hiddenSuffix: hiddenSuffix, settings: settings,
                                                      addGlobalPositive: tag == nil)
        let request = PCRequest(prompt: prompt, text: text, positive: built.positive, negative: built.negative,
                                mode: mode, input: mode == .edit ? inputImage : nil, mask: mode == .edit ? mask : nil,
                                settings: settings, model: model, loras: loras, gallery: gallery,
                                hiddenSuffix: hiddenSuffix, isExtend: isExtend, tag: tag, characterName: characterName,
                                promptNotes: promptNotes, stageNotes: stageNotes, originalPrompt: originalPrompt)
        startOnPC(request)
        return true
    }

    /// Works out the PC job (model, LoRAs, speed-LoRA settings, size, uploads).
    func planForPC(_ r: PCRequest, model: String, pc: PCLink) -> PCPlan {
        var s = r.settings
        s.clamp()
        let xl = PCLink.isSDXLName(model)
        // The person's own steps / CFG / sampler, exactly (a speed LoRA's preset is only
        // the default set when it's turned on).
        let steps = s.steps
        let cfg = s.cfgScale
        let mapped = ComfyWorkflow.sampler(s.sampler)
        var speedNote: String? = nil
        if let speed = pc.speedLoRA {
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
        if let photo = r.input?.cgImage {
            canvas = photo
            let work = EditSizing.working(for: CGSize(width: photo.width, height: photo.height), sdxl: xl, lowMemory: false)
            (width, height) = PCImages.capped(width: work.0, height: work.1, sdxl: xl)
            imagePNG = EditPadding.resample(photo, width: width, height: height).flatMap { PCImages.png($0) }
            if let m = r.mask?.cgImage {
                canvasMask = m
                let sigma: Double = r.isExtend ? 0.02 * Double(min(width, height)) : 0
                maskPNG = PCImages.mask(m, width: width, height: height, sigma: sigma).flatMap { PCImages.png($0) }
            }
            denoise = r.isExtend ? ExtendTuning.strength : min(1, max(0.05, s.strength))
        } else {
            (width, height) = PCImages.capped(width: width, height: height, sdxl: xl)
        }
        let seed: UInt32 = s.seed < 0 ? UInt32.random(in: 0...UInt32.max) : UInt32(s.seed)
        let spec = ComfyJobSpec(model: model, loras: pc.enabledLoRAs, positive: r.positive, negative: r.negative,
                                width: width, height: height, steps: steps, cfg: cfg, sampler: mapped.name,
                                scheduler: mapped.scheduler, seed: seed, clipSkip: max(1, s.clipSkip), denoise: denoise)
        let workflow: CustomWorkflow? = r.input == nil ? pc.activeWorkflow : nil
        return PCPlan(spec: spec, count: max(1, min(4, s.batchSize)), baseSeed: seed,
                      workflowText: workflow.flatMap { pc.workflowText($0.id) }, workflowName: workflow?.name,
                      canvas: canvas, canvasMask: canvasMask, imagePNG: imagePNG, maskPNG: maskPNG,
                      gpu: pc.system?.gpu ?? "PC", speedNote: speedNote)
    }

    func startOnPC(_ r: PCRequest) {
        let pc = PCLink.shared
        guard let client = pc.client else {
            failOnPC("Add your PC's address in Settings › Engine (e.g. 100.101.102.103:8188).", tag: r.tag)
            return
        }
        guard let model = pc.effectiveModel else {
            failOnPC("No PC model yet. Open Settings › Engine and tap Test connection to read your PC's models.", tag: r.tag)
            return
        }
        let plan = planForPC(r, model: model, pc: pc)
        jobs = (0..<plan.count).map { (i: Int) -> GenerationJob in
            GenerationJob(index: i, seed: plan.baseSeed &+ UInt32(i), total: plan.spec.steps)
        }
        activePrompt = r.text
        activeWidth = plan.spec.width
        activeHeight = plan.spec.height
        activeInfo = "My PC · \(PCLink.displayName(model)) · \(plan.spec.steps) steps · CFG \(GenerationController.format(plan.spec.cfg))"
        if !plan.spec.loras.isEmpty { activeInfo += " · \(plan.spec.loras.count) LoRA" + (plan.spec.loras.count == 1 ? "" : "s") }
        statusText = "Sending to your PC…"
        errorMessage = nil
        isGenerating = true
        runTask = Task { [weak self] in
            await self?.runOnPC(r, client: client, plan: plan)
        }
    }

    private func failOnPC(_ message: String, tag: String?) {
        if let t = tag { taggedFailures[t] = message }
        activeTag = nil
        PopupCenter.shared.notice("Can't use your PC yet", message: message)
    }

    func runOnPC(_ r: PCRequest, client: ComfyClient, plan: PCPlan) async {
        var spec = plan.spec
        do {
            // 8 GB GPU: the PC chat model (LM Studio) goes out before the image model loads.
            if PCChat.shared.chatRanSinceImage {
                statusText = "Switching to image model…"
                await PCChat.shared.unloadForPicture()
            }
            if let image = plan.imagePNG {
                statusText = "Sending the picture to your PC…"
                let stem = "maceit-" + String(UUID().uuidString.prefix(8)).lowercased()
                spec.imageName = try await client.upload(png: image, name: stem + ".png")
                if let mask = plan.maskPNG {
                    spec.maskName = try await client.upload(png: mask, name: stem + "-mask.png")
                }
            }
            for i in jobs.indices {
                if Task.isCancelled { break }
                jobs[i].state = .running
                jobs[i].startedAt = Date()
                spec.seed = jobs[i].seed
                statusText = "PC is loading the model…"
                let graph: [String: Any] = try plan.graph(spec)
                let started = Date()
                let index: Int = i
                let datas: [Data] = try await client.run(graph) { [weak self] (event: ComfyEvent) in
                    Task { @MainActor in self?.pcEvent(event, index: index) }
                }
                let seconds = Date().timeIntervalSince(started)
                PCChat.shared.imageRanSinceChat = true
                guard let data = datas.first, let picture = UIImage(data: data), var cg = picture.cgImage else {
                    throw ComfyError(kind: .bad, message: "The picture from the PC couldn't be read.")
                }
                if let canvas = plan.canvas, let mask = plan.canvasMask {
                    cg = PCImages.pasteBack(cg, canvas: canvas, mask: mask) ?? cg
                } else if let canvas = plan.canvas {
                    cg = EditPadding.resample(cg, width: canvas.width, height: canvas.height) ?? cg
                }
                let metadata = pcMetadata(r, plan: plan, spec: spec, image: cg, seconds: seconds)
                let saved = try await r.gallery.add(image: cg, metadata: metadata, original: nil)
                if let t = activeTag, taggedResults[t] == nil { taggedResults[t] = saved }
                if i < jobs.count {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { jobs[i].state = .done }
                }
            }
        } catch let e as ComfyError {
            if Task.isCancelled {
                Task.detached { await client.interrupt() }
            } else {
                handlePCError(e, r)
            }
        } catch is CancellationError {
            Task.detached { await client.interrupt() }
        } catch {
            if Task.isCancelled {
                Task.detached { await client.interrupt() }
            } else {
                handlePCError(ComfyError(kind: .bad, message: error.localizedDescription), r)
            }
        }
        finish(unloadEngine: false)
    }

    /// Live progress from the PC: "PC is loading the model…" until the first step, then
    /// "Sampling 5/8" with the preview when ComfyUI sends one.
    func pcEvent(_ event: ComfyEvent, index: Int) {
        guard isGenerating, index < jobs.count else { return }
        switch event {
        case .queued, .started:
            if jobs[index].step == 0 { statusText = "PC is loading the model…" }
        case .progress(let step, let total):
            jobs[index].step = step
            jobs[index].total = total
            statusText = "Sampling \(step)/\(total)"
        case .preview(let data):
            if let image = UIImage(data: data) { jobs[index].preview = image }
        }
    }

    func handlePCError(_ e: ComfyError, _ r: PCRequest) {
        let full = e.details.isEmpty ? e.message : e.message + "\n\n" + e.details
        PCLink.shared.lastError = full
        if let t = activeTag { taggedFailures[t] = e.message }
        switch e.kind {
        case .unreachable, .timeout:
            PCLink.shared.markUnreachable(full)
            PopupCenter.shared.choice("PC disconnected", message: e.message, confirmTitle: "Retry on PC",
                                      cancelTitle: "Make on iPhone",
                                      onConfirm: { [weak self] in self?.retry(r, route: .pc) },
                                      onCancel: { [weak self] in self?.retry(r, route: .phone) })
        case .comfy, .bad:
            PopupCenter.shared.notice("Your PC couldn't make it",
                                      message: e.message + "\n\nThe full error is in Settings › Engine › Last PC error.")
        }
    }

    private func retry(_ r: PCRequest, route: EngineRoute) {
        guard !isGenerating else {
            notice = "Wait for the current picture, then send it again."
            return
        }
        start(prompt: r.prompt, mode: r.mode, inputImage: r.input, mask: r.mask, settings: r.settings,
              model: r.model, loras: r.loras, gallery: r.gallery, hiddenSuffix: r.hiddenSuffix, isExtend: r.isExtend,
              tag: r.tag, characterName: r.characterName, promptNotes: r.promptNotes, stageNotes: r.stageNotes,
              originalPrompt: r.originalPrompt, route: route)
    }

    /// Info for a PC picture: engine and GPU, PC model, LoRAs, steps, CFG, sampler /
    /// scheduler, seed, size, time on the PC, the full prompts.
    func pcMetadata(_ r: PCRequest, plan: PCPlan, spec: ComfyJobSpec, image: CGImage, seconds: Double) -> ImageMetadata {
        let edit = r.input != nil
        var m = ImageMetadata(prompt: r.text, negativePrompt: r.settings.negativePrompt, width: image.width, height: image.height,
                              steps: spec.steps, cfgScale: spec.cfg, sampler: r.settings.sampler, seed: spec.seed,
                              strength: edit ? spec.denoise : nil, mode: edit ? r.mode : .generate,
                              modelName: PCLink.displayName(spec.model), engine: .mlx, clipSkip: spec.clipSkip,
                              tiledVAE: false,
                              loras: spec.loras.map { (l: (name: String, weight: Double)) -> ImageMetadata.LoRAUse in
                                  ImageMetadata.LoRAUse(name: PCLink.displayName(l.name), weight: l.weight,
                                                        appliedLayers: nil, totalLayers: nil)
                              },
                              createdAt: Date(), durationSeconds: seconds,
                              appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
        m.remoteEngine = "My PC · \(plan.gpu)"
        m.remoteSampler = "\(spec.sampler) · \(spec.scheduler)"
        m.remoteSeconds = seconds
        m.finalPrompt = spec.positive
        m.finalNegativePrompt = spec.negative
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
        lines.append("PC model: \(spec.model)")
        if let w = plan.workflowName { lines.append("Custom workflow: \(w)") }
        if let note = plan.speedNote { lines.append(note) }
        m.stageTimes = lines.joined(separator: "\n")
        return m
    }

    // MARK: Upscale on the PC

    /// Upscale with the PC's upscale model (UpscaleModelLoader + ImageUpscaleWithModel).
    func upscaleOnPC(_ item: GalleryItem, factor: Int, gallery: GalleryStore) {
        let pc = PCLink.shared
        guard !isGenerating else {
            notice = "Wait for the current picture, then upscale on your PC."
            return
        }
        guard let client = pc.client, let model = pc.effectiveUpscaler else {
            notice = "Your PC has no upscale models (ComfyUI/models/upscale_models)."
            return
        }
        guard let source = UIImage(contentsOfFile: item.imageURL.path)?.cgImage, let png = PCImages.png(source) else {
            notice = "Couldn't open the image to upscale."
            return
        }
        isGenerating = true
        statusText = "Upscaling on your PC…"
        runTask = Task { [weak self] in
            guard let self = self else { return }
            let started = Date()
            do {
                let name = try await client.upload(png: png, name: "maceit-up-" + String(UUID().uuidString.prefix(8)).lowercased() + ".png")
                let datas = try await client.run(ComfyWorkflow.upscale(imageName: name, model: model)) { [weak self] (e: ComfyEvent) in
                    Task { @MainActor in
                        if case .progress(let s, let t) = e { self?.statusText = "Upscaling on your PC… \(s)/\(t)" }
                    }
                }
                guard let d = datas.first, let ui = UIImage(data: d), let big = ui.cgImage else {
                    throw ComfyError(kind: .bad, message: "The upscaled picture couldn't be read.")
                }
                let target = UpscaleRunner.targetSize(width: source.width, height: source.height, factor: factor)
                let final: CGImage = EditPadding.resample(big, width: target.width, height: target.height) ?? big
                var m = item.metadata
                m.upscaledFrom = "\(m.width)×\(m.height)"
                m.width = final.width
                m.height = final.height
                m.createdAt = Date()
                m.durationSeconds = Date().timeIntervalSince(started)
                m.upscaledWith = PCLink.displayName(model) + " (My PC)"
                m.upscaleFactor = factor
                m.upscaleNote = target.capped ? "Capped at \(UpscaleRunner.maxSide) px" : nil
                m.safeHidden = nil
                let saved = try await gallery.add(image: final, metadata: m, original: nil)
                Haptics.light()
                self.lastUpscaled = UpscaleDone(id: UUID(), item: saved, factor: factor, capped: target.capped)
            } catch is CancellationError {
                Task.detached { await client.interrupt() }
                self.notice = "Upscale stopped. The original is unchanged."
            } catch let e as ComfyError {
                PCLink.shared.lastError = e.details.isEmpty ? e.message : e.message + "\n\n" + e.details
                if Task.isCancelled {
                    Task.detached { await client.interrupt() }
                } else {
                    PopupCenter.shared.notice(e.kind == .unreachable ? "PC disconnected" : "Your PC couldn't upscale it", message: e.message)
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
}

extension PCLink {
    /// "SDXL/waiIllustrious_v140.safetensors" → "waiIllustrious_v140"
    static func displayName(_ file: String) -> String {
        ((file as NSString).lastPathComponent as NSString).deletingPathExtension
    }
}
