import Foundation

/// The built-in defaults of every editable rule (Settings › Advanced › app fix).
enum RuleDefaults {
    static var all: [RuleItem] { cached }
    private static let cached: [RuleItem] = chat + imagine + RuleDefaultsDev.all

    private static func c(_ id: String, _ title: String, _ why: String, _ text: String) -> RuleItem {
        RuleItem(id: id, section: chatSection(id), title: title, explanation: why, defaultText: text,
                 kind: listIDs.contains(id) || id.hasPrefix("family.") ? .list : .text)
    }

    private static func i(_ id: String, _ title: String, _ why: String, _ text: String) -> RuleItem {
        RuleItem(id: id, section: id.hasPrefix("bestsettings") ? .models : .imagine, title: title, explanation: why,
                 defaultText: text)
    }

    // MARK: Chat & chat pictures

    static let chat: [RuleItem] = [
        c("chat.systemPrompt", "Chat system prompt",
          "The whole character system prompt. {personality} {look} {name} {mode_rule} {photos} {memory} are filled in per chat.",
          PromptTemplates.systemPrompt),
        c("chat.picPrompt", "Picture tag (<pic>) prompt",
          "The whole instruction that makes the chat model write <pic> lines. {last_view} {when} {edit_lines} are filled in per message. If no <pic> comes back, the original is used for that message.",
          PromptTemplates.picPrompt),
        c("chat.randomizerPrompt", "Character randomizer prompt",
          "The whole prompt for Randomize / Write with AI. {who} {male_note} {style} are filled in. It must still ask for the same JSON keys.",
          PromptTemplates.randomizerPrompt),
        c("chat.roleplayRules", "Roleplay instructions",
          "Extra rules added to every character chat's system prompt (empty = none).", ""),
        c("chat.picInstructionExtra", "Picture tag instructions",
          "Extra rules added to the instruction that makes the chat model write <pic> tags (empty = none).", ""),
        c("look.outfitWords", "Outfit words",
          "Words that make a tag part of the OUTFIT (moved out of the Look, replaced by the outfit state).",
          "athleisure, outfit, attire, clothes, clothing, sneakers, shoes, boots, heels, high heels, sandals, loafers, slippers, uniform, hoodie, leggings, jeans, dress, skirt, shirt, top, jacket, coat, sweater, socks, stockings, thighhighs, pantyhose, lingerie, bikini, swimsuit, wearing, apron, overalls"),
        c("look.accessoryWords", "Always-worn accessories",
          "Accessories that stay in the Look (also when nude).",
          "choker, earrings, earring, jewelry, jewellery, necklace, pendant, bracelet, bracelets, ring, rings, piercing, piercings, nose ring, navel piercing, glasses, hair clip, hairclip, hair ribbon, hair ornament, anklet, watch, tattoo, tattoos"),
        c("look.hairstyles", "Hairstyles",
          "Hairstyle tags: the Look keeps only one; a hairstyle asked for in chat replaces it.",
          "high ponytail, side ponytail, low ponytail, ponytail, twintails, twin tails, pigtails, messy bun, double bun, hair bun, space buns, bun, single braid, twin braids, french braid, braided bun, braids, braid, half updo, updo, hair down, loose hair, loose strands, bob cut, pixie cut, hime cut, wolf cut, drill hair, side braid"),
        c("outfit.rules", "Outfit rules",
          "nude_clears_shoes = nude removes shoes and legwear too (1 = yes, 0 = no).", "1"),
        c("pose.weight", "Pose weight",
          "The weight put on the pose / view the person asked for.", "1.3"),
        c("pose.poseWords", "Pose words",
          "Pose tags: a new requested pose removes any other one.",
          "on all fours, all fours, bent over, kneeling, squatting, lying on back, lying on stomach, lying on side, lying down, lying, sitting, seated, standing, crossed legs, spread legs, legs spread, arms up, arched back, leaning forward, stretching, reclining, posing"),
        c("pose.viewWords", "View words",
          "Camera view tags.",
          "from behind, from side, from above, from below, pov, front view, from front, facing viewer, back view, selfie, mirror selfie, looking back"),
        c("pose.contradictions", "Contradiction rules",
          "One rule per line: requested tag => tags removed when it is asked for.",
          "from behind => front view, from front, facing viewer, facing camera\nfrom side => front view, from front\nlooking back => looking at viewer\nfront view => from behind, back view\nlying on back => lying on stomach, on all fours, standing, sitting\nspread legs => crossed legs, legs together"),
        c("chat.autoSwitch", "Auto-switch rules",
          "Words that make a NEW picture (pose or view change); small changes stay an edit.",
          "turn around, turns around, turning around, turn, turns, show your back, your back, her back, from behind, back view, looking back, sit, sits, sitting, sit down, lie, lies, lying, lie down, lying down, kneel, kneeling, stand up, standing, bend over, bending, squat, squatting, different pose, another pose, new pose, change pose, pose, walk, walking, lean, leaning, on the bed, on her back, on her stomach, from side, side view, from above, from below, full body, close up, close-up"),
        c("chat.autoSwitchNude", "Auto-switch: fully nude",
          "Words that make a NEW picture because everything (or the lower clothing) comes off.",
          "fully nude, completely nude, totally nude, naked, nude, remove everything, take everything off, takes everything off, strip completely, all clothes off, no clothes, bottomless, take off her pants, takes off her pants, pants off, jeans off, skirt off, panties off, take off your pants, take off your jeans, take off your skirt, take off your panties, removes her jeans, removes her pants, removes her skirt, removes her panties, pull down, pulls down"),
        c("chat.tagOrder", "Tag order (Illustrious)",
          "The order of tag groups for Illustrious / WAI models.",
          "quality, count, look, outfit, request, expression, location, lighting"),
        c("chat.expressionWords", "Expression words",
          "Tags sorted into the expression group.",
          "smile, smiling, grin, blush, blushing, open mouth, closed eyes, looking at viewer, seductive smile, embarrassed, shy, moaning, tongue out, parted lips, half-closed eyes, ahegao, crying, angry, surprised, expressionless, happy, wink"),
        c("chat.lightingWords", "Lighting words",
          "Tags sorted into the lighting group.",
          "lighting, light, sunlight, moonlight, golden hour, sunset, night, dim, neon, backlighting, rim light, soft light, candlelight, shadow, shadows, dark"),
        c("chat.locationWords", "Location words",
          "Tags sorted into the location group (a location never adds a pose).",
          "bedroom, bed, room, kitchen, bathroom, shower, beach, pool, office, gym, car, street, park, forest, indoors, outdoors, living room, couch, sofa, hotel, balcony, window, garden, city, background"),
        c("chat.photoWords", "Photo words (never for anime)",
          "Realism words removed from Illustrious / anime prompts.",
          "iphone photo, realistic iphone photo, film grain, slight film grain, natural skin texture, raw photo, dslr, photorealistic, realistic, photo"),
        c("chat.removedClothesNegative", "Negative for removed clothes",
          "Added to the negative when she is completely nude.",
          "clothes, shirt, top, bra, jeans, pants, leggings, shorts, skirt, dress, panties, underwear, hoodie, jacket, shoes, sneakers, socks"),
        c("chat.nudeTags", "Nude tags",
          "Positive tags for completely nude (women).", "nude, completely naked, bare breasts, nipples"),
        c("chat.randomizerRules", "Character randomizer",
          "Extra rules for the character writer (Randomize / Write with AI). Empty = none.", ""),
        c("chat.qwenEditTemplate", "Qwen edit instruction",
          "Template for Qwen edit instructions; {change} is the requested change.",
          "{change}"),
        c("family.quality.illustriousAnime", "Quality words: Illustrious anime", "Put first in the positive.", "masterpiece, best quality, amazing quality"),
        c("family.quality.illustriousRealism", "Quality words: Illustrious realism", "Put first in the positive.", "masterpiece, best quality, amazing quality, photorealistic, realistic"),
        c("family.quality.illustrious", "Quality words: Illustrious", "Put first in the positive.", "masterpiece, best quality, amazing quality"),
        c("family.quality.pony", "Quality words: Pony", "Put first in the positive.", "score_9, score_8_up, score_7_up"),
        c("family.quality.sdxlPhoto", "Quality words: SDXL photo", "Put first in the positive (empty = none).", ""),
        c("family.negative.illustrious", "Base negative: Illustrious", "Put first in the negative.", "bad quality, worst quality, worst detail, sketch, censor"),
        c("family.negative.realismAdd", "Extra negative: Illustrious realism", "Added at the end of the negative.", "anime, cartoon, illustration, painting")
    ]

    // MARK: Imagine

    static let imagine: [RuleItem] = [
        i("imagine.enhancerRules", "Prompt enhancer instructions",
          "Extra rules for Improve my prompt (empty = none).", ""),
        i("imagine.styleChoices", "Positive prompt styles",
          "One per line: name = words.",
          "Realistic photo = realistic photo, natural skin texture, soft natural light, sharp focus, high detail\nAnime = anime style, masterpiece, best quality, clean lineart, vibrant colors"),
        i("recommended.sdxlPhoto", "Recommended: SDXL photo",
          "steps, cfg, sampler, scheduler, clip skip, hires (0/1), hires scale, hires steps, hires denoise",
          "steps=30, cfg=4, sampler=dpmpp_2m_sde, scheduler=karras, clipskip=1, hires=1, scale=1.5, hiresSteps=20, denoise=0.35"),
        i("recommended.illustriousAnime", "Recommended: Illustrious anime",
          "Same keys as above.",
          "steps=28, cfg=6, sampler=euler_ancestral, scheduler=normal, clipskip=2, hires=1, scale=1.5, hiresSteps=20, denoise=0.4"),
        i("recommended.illustriousRealism", "Recommended: Illustrious realism",
          "Same keys as above.",
          "steps=28, cfg=6, sampler=euler_ancestral, scheduler=normal, clipskip=2, hires=1, scale=1.5, hiresSteps=20, denoise=0.4"),
        i("recommended.illustrious", "Recommended: Illustrious",
          "Same keys as above.",
          "steps=28, cfg=6, sampler=euler_ancestral, scheduler=normal, clipskip=2, hires=1, scale=1.5, hiresSteps=20, denoise=0.4"),
        i("recommended.pony", "Recommended: Pony",
          "Same keys as above.",
          "steps=25, cfg=7, sampler=euler_ancestral, scheduler=normal, clipskip=2, hires=1, scale=1.5, hiresSteps=20, denoise=0.4"),
        i("presets.fast", "Fast preset",
          "Changes from the recommended values: steps multiplier, hires (0/1), hires scale.",
          "steps=0.6, hires=0, scale=1.25"),
        i("presets.high", "High preset",
          "Changes from the recommended values: steps multiplier, hires (0/1), hires scale, hires steps.",
          "steps=1.35, hires=1, scale=1.5, hiresSteps=25"),
        i("bestsettings.rules", "Find best settings rules",
          "verifiedOnly = auto-apply only a hash-verified match (1/0); sameFamilyOnly = hide other model types (1/0).",
          "verifiedOnly=1, sameFamilyOnly=1")
    ]
}

extension RuleDefaults {
    /// Chat (the chat model's own prompts) or Chat pictures (everything else from the chat list).
    fileprivate static func chatSection(_ id: String) -> RuleItem.Section {
        let chatOnly: Set<String> = ["chat.systemPrompt", "chat.roleplayRules", "chat.randomizerPrompt", "chat.randomizerRules"]
        if chatOnly.contains(id) { return .chat }
        if id == "chat.qwenEditTemplate" { return .edit }
        if id == "pose.weight" || id == "outfit.rules" { return .numbers }
        return .chatPictures
    }

    fileprivate static let listIDs: Set<String> = [
        "look.outfitWords", "look.accessoryWords", "look.hairstyles", "pose.poseWords", "pose.viewWords",
        "chat.autoSwitch", "chat.autoSwitchNude", "chat.tagOrder", "chat.expressionWords", "chat.lightingWords",
        "chat.locationWords", "chat.photoWords", "chat.removedClothesNegative", "chat.nudeTags"
    ]
}
