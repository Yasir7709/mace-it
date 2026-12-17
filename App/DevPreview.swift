import Foundation

/// What app fix › Preview shows: exactly what would be sent (nothing is sent).
struct DevPreviewResult {
    var positive: String
    var negative: String
    var settings: String
    var workflow: String
    var notes: [String]
}

/// Builds a job the same way a real Imagine send or chat picture does (same builders, the
/// same server planner, templates and workflow overrides), without sending it.
@MainActor
enum DevPreviewBuilder {
    static func build(text raw: String, model: String, character: ChatCharacter?) -> DevPreviewResult? {
        let text: String = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let gen = ChatController.shared.previewGenerator,
              let base = ChatController.shared.previewSettings, let gallery = ChatController.shared.previewGallery else { return nil }
        let pc = PCLink.shared
        var settings: GenerationSettings = base
        var positive: String
        var negative: String
        var extra: ChatPictureExtra? = nil
        if let c = character {
            // A chat picture: the scene line is the sample message (no chat model needed).
            let model0: ImportedModel? = ChatController.shared.pictureModel(for: c)
            let built: BuiltPrompt = PromptBuilder.chatPicture(character: c, scene: text, outfit: OutfitState(), pose: PoseState(),
                                                               style: ChatPromptStyle.forModel(model0), settings: base)
            settings = ChatController.pictureSettings(base: base, character: c, model: model0)
            settings.negativePrompt = built.negative
            var x = ChatPictureExtra()
            x.isChat = true
            let resolved: ResolvedPictureConfig = ChatPictureSettings.shared.resolved(nil, character: c)
            x.config = resolved.config
            x.size = (resolved.config.sdxl.width, resolved.config.sdxl.height)
            x.serverModel = model
            var facts = ChatPromptFacts()
            facts.look = CharacterLook.withHairstyle(CharacterLook.tags(c.lookText), nil)
            let worn: OutfitState = built.outfit ?? OutfitState()
            facts.outfit = worn.pieces
            facts.nude = worn.nude
            facts.male = c.isMale
            facts.requested = ChatPromptFinal.requestedTags(text)
            x.facts = facts
            extra = x
            let engine: BuiltPrompt = PromptBuilder.engine(prompt: ScenePic.dedupeTags(built.positive), hiddenSuffix: nil,
                                                           settings: settings, addGlobalPositive: false)
            let tagged = QualityTags.apply(positive: engine.positive, negative: engine.negative, name: model, atEnd: true)
            positive = ScenePic.dedupeTags(tagged.positive)
            negative = tagged.negative
        } else {
            let engine: BuiltPrompt = PromptBuilder.engine(prompt: text, hiddenSuffix: nil, settings: settings, addGlobalPositive: true)
            let tagged = QualityTags.apply(positive: engine.positive, negative: engine.negative, name: model, atEnd: false)
            positive = ScenePic.dedupeTags(tagged.positive)
            negative = tagged.negative
        }
        let r = PCRequest(prompt: text, text: text, positive: positive, negative: negative, mode: .generate, input: nil, mask: nil,
                          settings: settings, model: nil, loras: [], gallery: gallery, hiddenSuffix: nil, isExtend: false,
                          tag: nil, characterName: character?.name, promptNotes: nil, stageNotes: nil, originalPrompt: nil,
                          chatExtra: extra)
        let plan: PCPlan = gen.planForPC(r, model: model, pc: pc)
        var notes: [String] = plan.familyNotes
        let built: [String: Any]
        do {
            built = try plan.graph(plan.spec)
        } catch {
            notes.append("The graph couldn't be built: " + error.localizedDescription)
            built = [:]
        }
        let kind: DevJobKind = GenerationController.devKind(plan: plan, r: r)
        var values: [String: Any] = DevJobs.values(plan.spec)
        if let q = plan.qwenInstruction { values["instruction"] = q }
        let prepared: (graph: [String: Any], note: String?) = DevJobs.prepare(built, kind: kind, values: values)
        if let n = prepared.note { notes.append(n) }
        notes.insert("Workflow: " + kind.title, at: 0)
        return DevPreviewResult(positive: plan.qwenInstruction ?? plan.spec.positive, negative: plan.spec.negative,
                                settings: settingsLine(plan), workflow: DevJobs.pretty(prepared.graph), notes: notes)
    }

    static func settingsLine(_ plan: PCPlan) -> String {
        let s: ComfyJobSpec = plan.spec
        var parts: [String] = ["\(s.width)×\(s.height)", "\(s.steps) steps", "CFG " + GenerationController.format(s.cfg),
                               s.sampler + " / " + s.scheduler, "seed \(s.seed)", "CLIP skip \(s.clipSkip)",
                               "denoise " + GenerationController.format(s.denoise), "batch \(max(1, s.batch))"]
        if s.hires {
            parts.append("hires ×" + GenerationController.format(s.hiresScale) + " · \(s.hiresSteps ?? max(10, s.steps / 2)) steps · denoise "
                         + GenerationController.format(s.hiresDenoise) + (s.hiresUpscaler.map { " · " + $0 } ?? " · latent"))
        }
        if let v = s.vaeName { parts.append("VAE " + v) }
        for l in s.loras { parts.append("LoRA " + PCLink.displayName(l.name) + " " + GenerationController.format(l.weight)) }
        if let n = plan.speedNote { parts.append(n) }
        return "Model " + PCLink.displayName(s.model) + " · " + parts.joined(separator: " · ")
    }
}
