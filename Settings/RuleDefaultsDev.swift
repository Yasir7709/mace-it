import Foundation

/// The developer items of "app fix": prompt templates per family, the chat model's request
/// settings, every word list, numbers, model files and the ComfyUI workflow templates.
/// Every default reproduces exactly what the app sent before (an untouched item changes nothing).
enum RuleDefaultsDev {
    static var all: [RuleItem] { templates + chatModel + lists + numbers + consts + workflows }

    private static func item(_ id: String, _ section: RuleItem.Section, _ title: String, _ why: String, _ text: String,
                             _ kind: RuleItem.Kind = .text) -> RuleItem {
        RuleItem(id: id, section: section, title: title, explanation: why, defaultText: text, kind: kind)
    }

    // MARK: Prompt templates

    /// Family keys (template.positive.<key> / template.negative.<key>) and their sections.
    static let families: [(key: String, title: String, section: RuleItem.Section)] = [
        ("illustriousAnime", "Illustrious anime", .imagine),
        ("illustriousRealism", "Illustrious realism", .imagine),
        ("illustrious", "Illustrious", .imagine),
        ("pony", "Pony", .imagine),
        ("sdxlPhoto", "SDXL photo", .imagine),
        ("zImage", "Z-Image Turbo", .imagine),
        ("krea", "Krea 2 Turbo", .imagine),
        ("qwen", "Qwen Image", .imagine),
        ("qwenEdit", "Qwen edit", .edit),
        ("avatar", "Avatar options", .avatar),
        ("wan", "Wan video", .video),
        ("ltx", "LTX video", .video)
    ]

    static let partsLine: String = "{prompt} = everything the app built · parts: {quality} {character_count} {look} {outfit} {pose} {view} {expression} {location} {lighting} {style} {user_prompt} · write them in the order you want, e.g. {quality}, {character_count}, {look}, {outfit}, {pose}, {view}, {user_prompt}, {expression}, {location}, {lighting}"

    static var templates: [RuleItem] {
        var out: [RuleItem] = []
        for f in families {
            out.append(item("template.positive." + f.key, f.section, "Final positive template: " + f.title,
                            partsLine + ". Original {prompt} = exactly what the app sent before.", "{prompt}"))
            out.append(item("template.negative." + f.key, f.section, "Final negative template: " + f.title,
                            "{negative} = the app's negative · {removed_clothes_negative} = the removed-clothes words when she's nude · {quality_negative} = the family's negative words.",
                            "{negative}"))
        }
        return out
    }

    // MARK: Chat model

    static let chatModel: [RuleItem] = [
        item("chat.model.name", .chat, "Chat model name", "The model name sent with every chat request. Empty = the model picked in Settings.", ""),
        item("chat.temperature", .chat, "Temperature", "Empty = the app's value for this chat.", "", .number),
        item("chat.topP", .chat, "top_p", "Empty = the app's value for this chat.", "", .number),
        item("chat.contextSize", .chat, "Context size (num_ctx)", "Ollama context length in tokens. Empty = the server's own.", "", .number),
        item("chat.maxReply", .chat, "Max reply length (tokens)", "num_predict / max_tokens. Empty = the app's value.", "", .number),
        item("chat.keepAlive", .chat, "Keep-alive", "How long the chat model stays loaded, e.g. 30m, 2h or -1 (forever). Empty = the server's own.", "")
    ]

    // MARK: Word lists

    private static func list(_ id: String, _ section: RuleItem.Section, _ title: String, _ words: [String]) -> RuleItem {
        item(id, section, title, "Comma-separated.", words.joined(separator: ", "), .list)
    }

    static var lists: [RuleItem] {
        [
            list("list.PromptBuilder.nudePhrases", .chatPictures, "Undress words: fully nude", PromptBuilder.nudePhrasesBuiltIn),
            list("list.PromptBuilder.toplessPhrases", .chatPictures, "Undress words: topless", PromptBuilder.toplessPhrasesBuiltIn),
            list("list.PromptBuilder.bottomlessPhrases", .chatPictures, "Undress words: bottomless", PromptBuilder.bottomlessPhrasesBuiltIn),
            list("list.PromptBuilder.arabicRemove", .chatPictures, "Undress words (Arabic)", PromptBuilder.arabicRemoveBuiltIn),
            list("list.PromptBuilder.arabicWear", .chatPictures, "Dress-again words (Arabic)", PromptBuilder.arabicWearBuiltIn),
            list("list.PromptBuilder.coverWords", .chatPictures, "Dress-again words", PromptBuilder.coverWordsBuiltIn),
            list("list.ScenePic.nudityWords", .chatPictures, "Nude words (scene)", ScenePic.nudityWordsBuiltIn),
            list("list.ScenePic.outfitWords", .chatPictures, "Outfit words (scene)", ScenePic.outfitWordsBuiltIn),
            list("list.ScenePic.locationWords", .chatPictures, "Location words (scene)", ScenePic.locationWordsBuiltIn),
            list("list.ScenePic.viewWords", .chatPictures, "View words (scene)", ScenePic.viewWordsBuiltIn),
            list("list.ScenePic.qualityWords", .chatPictures, "Quality words removed from scenes", ScenePic.qualityWordsBuiltIn),
            list("list.ScenePic.conflictingFraming", .chatPictures, "POV: contradicting framing words", ScenePic.conflictingFramingBuiltIn),
            list("list.PosePrompt.scenePoseWords", .chatPictures, "Pose words (scene)", PosePrompt.scenePoseWordsBuiltIn),
            list("list.PosePrompt.behindNegative", .chatPictures, "Negative when seen from behind", PosePrompt.behindNegativeBuiltIn),
            list("list.QualityTags.ponyPositive", .imagine, "Quality words: Pony (positive)", QualityTags.ponyPositiveBuiltIn),
            list("list.QualityTags.ponyNegative", .imagine, "Quality words: Pony (negative)", QualityTags.ponyNegativeBuiltIn),
            list("list.QualityTags.animePositive", .imagine, "Quality words: anime (positive)", QualityTags.animePositiveBuiltIn),
            list("list.QualityTags.animeNegative", .imagine, "Negative words: anime", QualityTags.animeNegativeBuiltIn),
            list("list.PromptHelper.realisticQuality", .imagine, "Style words: realistic", PromptHelper.realisticQualityBuiltIn),
            list("list.PromptHelper.animeQuality", .imagine, "Style words: anime", PromptHelper.animeQualityBuiltIn)
        ]
    }

    // MARK: Numbers with no constant of their own

    static let numbers: [RuleItem] = [
        item("num.hires.denoise.sdxlPhoto", .numbers, "Hires denoise: SDXL photo", "Family default.", "0.35", .number),
        item("num.hires.denoise.other", .numbers, "Hires denoise: Illustrious / Pony", "Family default.", "0.4", .number),
        item("num.face.weight.illustrious", .avatar, "Face reference weight: Illustrious", "IP-Adapter weight.", "0.35", .number),
        item("num.face.weight.other", .avatar, "Face reference weight: SDXL photo / Pony", "IP-Adapter weight.", "0.45", .number),
        item("num.job.timeLimit", .numbers, "Job time limit (s)", "A job with no message from the server for this long is stopped.", "900", .number),
        item("video.ltx.mp.fast", .video, "LTX Fast (megapixels)", "LTX quality preset.", "0.5", .number),
        item("video.ltx.mp.default", .video, "LTX Default (megapixels)", "LTX quality preset.", "0.9", .number),
        item("video.ltx.mp.high", .video, "LTX High (megapixels)", "LTX quality preset.", "1.2", .number),
        item("model.zImage.unet", .models, "Z-Image diffusion model file", "Looked up by file name on the server.", "z_image_turbo_bf16.safetensors"),
        item("model.zImage.clip", .models, "Z-Image text encoder file", "", "qwen_3_4b_fp8_mixed.safetensors"),
        item("model.zImage.vae", .models, "Z-Image VAE file", "", "ae.safetensors"),
        item("model.zImage.steps", .imagine, "Z-Image steps", "", "9", .number),
        item("model.zImage.sampler", .imagine, "Z-Image sampler", "", "res_multistep"),
        item("model.krea.unet", .models, "Krea diffusion model file", "", "krea2_turbo_fp8_scaled.safetensors"),
        item("model.krea.clip", .models, "Krea text encoder file", "", "qwen3vl_4b_fp8_scaled.safetensors"),
        item("model.krea.vae", .models, "Krea VAE file", "", "qwen_image_vae.safetensors"),
        item("model.krea.steps", .imagine, "Krea steps", "", "8", .number),
        item("model.krea.sampler", .imagine, "Krea sampler", "", "euler"),
        item("model.turbo.scheduler", .imagine, "Z-Image / Krea scheduler", "", "simple")
    ]

    // MARK: Constants (generated from the app's built-in values)

    static let consts: [RuleItem] = [
        RuleItem(id: "model.ltx.unet", section: .models, title: "LTX diffusion model file", explanation: "Built-in: " + "ltx25_uncensored_v1.1-fp8.safetensors" + ". Empty or Reset = built-in.", defaultText: "ltx25_uncensored_v1.1-fp8.safetensors", kind: .text),
        RuleItem(id: "model.ltx.textEncoder", section: .models, title: "LTX text encoder file", explanation: "Built-in: " + "gemma4_12b_ltx25_uncensored-int8.safetensors" + ". Empty or Reset = built-in.", defaultText: "gemma4_12b_ltx25_uncensored-int8.safetensors", kind: .text),
        RuleItem(id: "model.ltx.enhancerEncoder", section: .models, title: "LTX prompt-enhancer encoder file", explanation: "Built-in: " + "gemma4_e2b_it_int8_convrot.safetensors" + ". Empty or Reset = built-in.", defaultText: "gemma4_e2b_it_int8_convrot.safetensors", kind: .text),
        RuleItem(id: "model.ltx.videoVAE", section: .models, title: "LTX video VAE file", explanation: "Built-in: " + "ltx-2.5-video-vae-bf16.safetensors" + ". Empty or Reset = built-in.", defaultText: "ltx-2.5-video-vae-bf16.safetensors", kind: .text),
        RuleItem(id: "model.ltx.audioVAE", section: .models, title: "LTX audio VAE file", explanation: "Built-in: " + "ltx-2.5-audio-vae-bf16.safetensors" + ". Empty or Reset = built-in.", defaultText: "ltx-2.5-audio-vae-bf16.safetensors", kind: .text),
        RuleItem(id: "model.ltx.upscaler", section: .models, title: "LTX latent upscaler file", explanation: "Built-in: " + "ltx-2.5-latent-spatial-upscaler-x2-bf16-1.0.safetensors" + ". Empty or Reset = built-in.", defaultText: "ltx-2.5-latent-spatial-upscaler-x2-bf16-1.0.safetensors", kind: .text),
        RuleItem(id: "video.ltx.negative", section: .video, title: "LTX default negative", explanation: "Built-in: " + "pc game, console game, video game, cartoon, childish, ugly" + ". Empty or Reset = built-in.", defaultText: "pc game, console game, video game, cartoon, childish, ugly", kind: .text),
        RuleItem(id: "video.wan.negative", section: .video, title: "Wan default negative", explanation: "Built-in: " + "blurry, low quality, static, still image, distorted, deformed, bad anatomy, extra limbs, watermark, text" + ". Empty or Reset = built-in.", defaultText: "blurry, low quality, static, still image, distorted, deformed, bad anatomy, extra limbs, watermark, text", kind: .text),
        RuleItem(id: "model.wan.highUnet", section: .models, title: "Wan high-noise model file", explanation: "Built-in: " + "wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors" + ". Empty or Reset = built-in.", defaultText: "wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors", kind: .text),
        RuleItem(id: "model.wan.lowUnet", section: .models, title: "Wan low-noise model file", explanation: "Built-in: " + "wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors" + ". Empty or Reset = built-in.", defaultText: "wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors", kind: .text),
        RuleItem(id: "model.wan.highLightning", section: .models, title: "Wan Lightning LoRA (high)", explanation: "Built-in: " + "wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors" + ". Empty or Reset = built-in.", defaultText: "wan2.2_i2v_lightx2v_4steps_lora_v1_high_noise.safetensors", kind: .text),
        RuleItem(id: "model.wan.lowLightning", section: .models, title: "Wan Lightning LoRA (low)", explanation: "Built-in: " + "wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors" + ". Empty or Reset = built-in.", defaultText: "wan2.2_i2v_lightx2v_4steps_lora_v1_low_noise.safetensors", kind: .text),
        RuleItem(id: "model.wan.textEncoder", section: .models, title: "Wan text encoder file", explanation: "Built-in: " + "umt5_xxl_fp8_e4m3fn_scaled.safetensors" + ". Empty or Reset = built-in.", defaultText: "umt5_xxl_fp8_e4m3fn_scaled.safetensors", kind: .text),
        RuleItem(id: "model.wan.vae", section: .models, title: "Wan VAE file", explanation: "Built-in: " + "wan_2.1_vae.safetensors" + ". Empty or Reset = built-in.", defaultText: "wan_2.1_vae.safetensors", kind: .text),
        RuleItem(id: "video.wan.fps", section: .video, title: "Wan frames per second", explanation: "Built-in: " + "16" + ". Empty or Reset = built-in.", defaultText: "16", kind: .number),
        RuleItem(id: "video.wan.frames", section: .video, title: "Wan frames per part (81 = 5 s)", explanation: "Built-in: " + "81" + ". Empty or Reset = built-in.", defaultText: "81", kind: .number),
        RuleItem(id: "num.extend.strength", section: .edit, title: "Extend strength (new area)", explanation: "Built-in: " + "0.93" + ". Empty or Reset = built-in.", defaultText: "0.93", kind: .number),
        RuleItem(id: "num.extend.minimumSteps", section: .edit, title: "Extend minimum steps", explanation: "Built-in: " + "20" + ". Empty or Reset = built-in.", defaultText: "20", kind: .number),
        RuleItem(id: "num.extend.bandPx", section: .edit, title: "Extend context band (px)", explanation: "Built-in: " + "40" + ". Empty or Reset = built-in.", defaultText: "40", kind: .number),
        RuleItem(id: "num.extend.bandStrength", section: .edit, title: "Extend band strength", explanation: "Built-in: " + "0.4" + ". Empty or Reset = built-in.", defaultText: "0.4", kind: .number),
        RuleItem(id: "num.extend.overlapPx", section: .edit, title: "Extend overlap into the original (px)", explanation: "Built-in: " + "48" + ". Empty or Reset = built-in.", defaultText: "48", kind: .number),
        RuleItem(id: "num.extend.featherPx", section: .edit, title: "Extend feather (px)", explanation: "Built-in: " + "48" + ". Empty or Reset = built-in.", defaultText: "48", kind: .number),
        RuleItem(id: "num.edit.strengthDefault", section: .edit, title: "Edit Picture default strength", explanation: "Built-in: " + "0.65" + ". Empty or Reset = built-in.", defaultText: "0.65", kind: .number),
        RuleItem(id: "num.edit.maskStrengthDefault", section: .edit, title: "Painted area default strength", explanation: "Built-in: " + "0.75" + ". Empty or Reset = built-in.", defaultText: "0.75", kind: .number),
        RuleItem(id: "num.hires.steps", section: .numbers, title: "Hires fix steps (family default)", explanation: "Built-in: " + "20" + ". Empty or Reset = built-in.", defaultText: "20", kind: .number),
        RuleItem(id: "num.queue.max", section: .numbers, title: "Picture queue limit", explanation: "Built-in: " + "10" + ". Empty or Reset = built-in.", defaultText: "10", kind: .number),
        RuleItem(id: "num.pose.expiresAfter", section: .chatPictures, title: "Pose remembered for (messages)", explanation: "Built-in: " + "6" + ". Empty or Reset = built-in.", defaultText: "6", kind: .number),
        RuleItem(id: "num.bigGPU.thresholdGiB", section: .numbers, title: "Big GPU mode from (GiB VRAM)", explanation: "Built-in: " + "74.5" + ". Empty or Reset = built-in.", defaultText: "74.5", kind: .number),
        RuleItem(id: "num.chat.visionContext", section: .chat, title: "Vision chat context (characters)", explanation: "Built-in: " + "6000" + ". Empty or Reset = built-in.", defaultText: "6000", kind: .number),
        RuleItem(id: "num.chat.thinkingCap", section: .chat, title: "Thinking cap (tokens)", explanation: "Built-in: " + "1500" + ". Empty or Reset = built-in.", defaultText: "1500", kind: .number),
    ]

    // MARK: Workflows

    static var workflows: [RuleItem] {
        DevJobKind.allCases.map { (k: DevJobKind) -> RuleItem in
            item(k.ruleID, .workflows, "Workflow: " + k.title,
                 "Raw ComfyUI API JSON used instead of the app's graph for this job. {{prompt}} {{negative}} {{seed}} {{width}} {{height}} {{steps}} {{cfg}} {{denoise}} {{sampler}} {{scheduler}} {{model}} {{image}} {{mask}} and {{node.input}} are filled in. Empty = the app's own graph.",
                 "", .json)
        }
    }
}
