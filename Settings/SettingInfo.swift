import Foundation

/// Plain-language explanations shown by the ⓘ buttons in Settings.
enum SettingTopic: String, Identifiable, CaseIterable {
    case quality, recommended, safeMode, presets
    case steps, cfg, sampler, seed, size, imageCount, strength, inpaintStrength
    case negativePrompt, clipSkip, tiledVAE, hiresFix, hiresSteps, hiresStrength
    case livePreview, parallel, keepInMemory, computeUnits, preferCoreML, loraWeight
    case positivePrompt, chatTemperature, chatTopP, chatRepetition, chatMaxTokens, chatLoopStop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quality: return "Quality"
        case .recommended: return "Recommended settings"
        case .safeMode: return "Safe mode"
        case .presets: return "Presets"
        case .steps: return "Steps"
        case .cfg: return "CFG scale"
        case .sampler: return "Sampler"
        case .seed: return "Seed"
        case .size: return "Image size"
        case .imageCount: return "Images"
        case .strength: return "Strength"
        case .inpaintStrength: return "Painted-area strength"
        case .negativePrompt: return "Negative prompt"
        case .clipSkip: return "CLIP skip"
        case .tiledVAE: return "Tiled VAE decoding"
        case .hiresFix: return "Hi-res fix"
        case .hiresSteps: return "Hi-res steps"
        case .hiresStrength: return "Hi-res strength"
        case .livePreview: return "Live preview"
        case .parallel: return "Generate at the same time"
        case .keepInMemory: return "Keep model in memory"
        case .computeUnits: return "Core ML runs on"
        case .preferCoreML: return "Prefer Core ML"
        case .loraWeight: return "LoRA weight"
        case .positivePrompt: return "Positive prompt"
        case .chatTemperature: return "Temperature"
        case .chatTopP: return "Top-p"
        case .chatRepetition: return "Repetition penalty"
        case .chatMaxTokens: return "Reply length"
        case .chatLoopStop: return "Loop stop"
        }
    }

    var text: String {
        switch self {
        case .quality:
            return "One simple choice that sets steps, sampler, CFG and (for MLX models) hi-res fix for you. Higher = more detail but slower. The time shown is measured on this phone with the selected model; it says “~?” until you've made an image."
        case .recommended:
            return "Many models on Civitai list the settings they work best with (CFG, sampler, CLIP skip, steps). Save them here and the quality levels start from those values for this model."
        case .presets:
            return "Save your favourite settings (steps, CFG, sampler, size, CLIP skip, hi-res, negative prompt, LoRAs, Safe mode) under a name. Link a preset to models and it is applied automatically when you switch to them."
        case .safeMode:
            return "Tries to prevent nude or explicit images. It quietly adds words like “nude, explicit” to what the AI should avoid, uses a model's own safety checker when it has one, and blurs any image the phone's on-device check flags. Off by default; when off, nothing is filtered."
        case .steps:
            return "How many times the AI refines the picture. More steps = more detail but slower. 20–30 is usually enough; above 40 rarely helps. Too few (under 10) looks blurry or unfinished."
        case .cfg:
            return "How strictly the AI follows your words. Low (3–5) = more creative and loose. High (10+) = more literal but can look harsh or over-saturated. 6–8 is a good start."
        case .sampler:
            return "The method used to remove noise step by step. They look slightly different. DPM++ 2M Karras is sharp with few steps; Euler A is soft and varied (changes a lot with more steps); DDIM and Euler are steady. Core ML models offer DPM++ 2M and PNDM."
        case .seed:
            return "The starting noise. Same seed + same prompt + same settings = the same image, so you can repeat or fine-tune a result. -1 picks a new random seed every time."
        case .size:
            return "Width × height of the image. Bigger = more detail but slower and needs more memory. SD 1.5 models are trained at 512, so 512–768 works best; SDXL models (Pony, Illustrious, NoobAI…) at about 1024×1024. Core ML models only make the one size they were built for."
        case .imageCount:
            return "How many images one tap of Send makes (1–4). Normally they are made one by one and each appears when it's done."
        case .strength:
            return "Edit Picture only: how much the photo may change. 100% ignores the photo; lower keeps more of it (30–50% = small changes, 60–80% = big changes). It also sets how many steps run: Steps × Strength."
        case .inpaintStrength:
            return "When you paint an area, strength applies only to that area. 75% is a good start. Lower keeps more of what was there; higher replaces it more completely."
        case .negativePrompt:
            return "Things you DON'T want, like “blurry, low quality, extra fingers”. Keep it short. Too much can make images dull."
        case .clipSkip:
            return "Uses the second-to-last layer of the text encoder. 1 = normal. 2 = recommended by many anime and stylised models. If a model page says “Clip skip 2”, use 2. MLX models only."
        case .tiledVAE:
            return "Turns the final result into pixels in pieces instead of all at once. Saves memory for big images (fewer crashes), is a little slower, and edges are blended so you shouldn't see seams."
        case .hiresFix:
            return "Makes the image at your size, enlarges it 1.5×, then redraws details in a second pass. Sharper, bigger pictures, but takes about twice as long and uses more memory. MLX models only."
        case .hiresSteps:
            return "Steps for the hi-res second pass. 10–20 is plenty. More = slightly more detail but slower."
        case .hiresStrength:
            return "How much the hi-res pass may change the enlarged image. Low (30–40%) keeps the picture, just sharper. High (60%+) adds detail but may change things or add duplicates."
        case .livePreview:
            return "Shows a rough preview while the image is being made. It costs almost nothing. Set Off if you prefer a calmer screen."
        case .parallel:
            return "Makes several images in one batch instead of one by one. Usually not faster on iPhone and uses much more memory. Options are only unlocked when there's enough free memory right now. If a batch fails, the app makes them one by one instead."
        case .keepInMemory:
            return "Keeps the model loaded between images, so the next one starts right away. Off frees about 1.5–3 GB after each image but every image then waits for the model to load again."
        case .computeUnits:
            return "Which chips run Core ML models. CPU + Neural Engine is fastest for “split_einsum” models (the iPhone ones). Try CPU + GPU for “original” models or to compare speed."
        case .preferCoreML:
            return "If a model is available both as Core ML and MLX, use the Core ML one. Core ML is usually faster and uses less memory; MLX supports LoRAs, any size and hi-res fix."
        case .loraWeight:
            return "How strongly a LoRA changes the image. 0 = off, 0.6–1.0 = normal, above 1.2 can look overcooked. Negative values push the image away from the LoRA's style."
        case .positivePrompt:
            return "Words added to the end of every image prompt, in Imagine and in Chat pictures (e.g. \"realistic photo, natural light\"). A character's own Photo style is used instead in that character's chat."
        case .chatTemperature:
            return "How adventurous the chat replies are. 0.6–0.9 is natural; higher can ramble or mix languages, lower is more repetitive."
        case .chatTopP:
            return "Only the most likely words are considered (0.9 = the top 90 %). Lower is safer and more focused."
        case .chatRepetition:
            return "Discourages repeating the same words. 1.1 over the last 64 tokens is a good default; too high can make replies strange."
        case .chatMaxTokens:
            return "The longest reply in tokens (about ¾ of a word each) for Fast (at most 80) and Detailed (at most 160), so replies read like texting. A photo's caption is shorter."
        case .chatLoopStop:
            return "If the same character or piece repeats more than this many times in a row (e.g. \"||||||||\"), the reply stops and the loop is removed."
        }
    }
}
