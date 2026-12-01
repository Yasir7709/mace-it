import Foundation

/// A random girl for one Mia chat (made once when the chat starts, kept in that chat).
/// Always an adult (20–30).
struct ChatPersona: Codable, Hashable {
    var background: String
    var vibe: String
    var age: Int
    var appearance: String
    var personality: String
    var greeting: String
    var photoStyle: String
    var seed: Int
    /// A name that fits her background (offered by "Save as character").
    var suggestedName: String
    /// Her first picture, used as the avatar of this chat.
    var avatarFile: String? = nil
}

/// Backgrounds with fitting names, looks and language.
struct PersonaBackground {
    let label: String
    let names: [String]
    let skin: [String]
    let hair: [String]
    let eyes: [String]
    /// Arabic speakers text in Arabic (Saudi / Gulf / their dialect) when the user does.
    let language: String?
}

enum PersonaGenerator {
    static let minimumAge = 20
    static let maximumAge = 30

    static let backgrounds: [PersonaBackground] = [
        PersonaBackground(label: "Saudi", names: ["Layla", "Noura", "Reem", "Lama", "Jawahir", "Sara", "Hessa", "Dana"],
                          skin: ["warm olive skin", "light tan skin", "golden beige skin"],
                          hair: ["long silky black hair", "long dark brown wavy hair", "shoulder-length glossy black hair"],
                          eyes: ["dark brown almond eyes", "deep brown eyes with long lashes", "hazel eyes"],
                          language: "Saudi Arabic dialect"),
        PersonaBackground(label: "Gulf Arab", names: ["Maryam", "Shamma", "Alanoud", "Fatima", "Latifa"],
                          skin: ["warm olive skin", "light honey skin"], hair: ["long thick black hair", "long dark wavy hair"],
                          eyes: ["dark almond eyes", "warm brown eyes"], language: "Gulf Arabic dialect"),
        PersonaBackground(label: "Levantine", names: ["Yasmine", "Rania", "Nour", "Lina", "Maya"],
                          skin: ["fair olive skin", "light skin"], hair: ["long chestnut waves", "long dark brown hair with soft curls"],
                          eyes: ["green eyes", "hazel-green eyes", "light brown eyes"], language: "Levantine Arabic dialect"),
        PersonaBackground(label: "Egyptian", names: ["Salma", "Farida", "Malak", "Habiba"],
                          skin: ["warm caramel skin", "golden tan skin"], hair: ["long curly dark hair", "long sleek black hair"],
                          eyes: ["dark brown eyes", "warm amber eyes"], language: "Egyptian Arabic dialect"),
        PersonaBackground(label: "Moroccan", names: ["Zineb", "Imane", "Kenza", "Salma"],
                          skin: ["golden olive skin", "warm tan skin"], hair: ["long voluminous dark curls", "long wavy brown hair"],
                          eyes: ["honey brown eyes", "dark brown eyes"], language: "Moroccan Darija"),
        PersonaBackground(label: "Persian", names: ["Shirin", "Yasaman", "Parisa", "Niloufar"],
                          skin: ["fair skin", "light olive skin"], hair: ["long dark brown hair", "long black hair with soft waves"],
                          eyes: ["large hazel eyes", "dark brown eyes"], language: nil),
        PersonaBackground(label: "Turkish", names: ["Elif", "Zeynep", "Defne", "Ece"],
                          skin: ["light olive skin", "fair skin"], hair: ["long light brown hair", "long dark auburn waves"],
                          eyes: ["green eyes", "honey eyes"], language: nil),
        PersonaBackground(label: "European", names: ["Sophie", "Clara", "Elena", "Chloé", "Giulia"],
                          skin: ["fair skin", "light skin with a sun-kissed glow"], hair: ["long blonde waves", "shoulder-length brunette bob", "long auburn hair"],
                          eyes: ["blue eyes", "grey-green eyes", "brown eyes"], language: nil),
        PersonaBackground(label: "Russian", names: ["Anastasia", "Olga", "Daria", "Polina", "Alina"],
                          skin: ["porcelain skin", "fair skin"], hair: ["long platinum blonde hair", "long light brown hair", "long straight dark blonde hair"],
                          eyes: ["icy blue eyes", "grey eyes", "green eyes"], language: nil),
        PersonaBackground(label: "Ukrainian", names: ["Sofia", "Kateryna", "Oksana", "Viktoria"],
                          skin: ["fair skin"], hair: ["long golden blonde hair", "long chestnut hair"],
                          eyes: ["blue eyes", "hazel eyes"], language: nil),
        PersonaBackground(label: "Scandinavian", names: ["Freya", "Astrid", "Linnea", "Ingrid"],
                          skin: ["very fair skin", "fair skin with light freckles"], hair: ["long white-blonde hair", "long strawberry blonde hair"],
                          eyes: ["pale blue eyes", "light grey eyes"], language: nil),
        PersonaBackground(label: "Latina", names: ["Valentina", "Camila", "Isabella", "Lucía"],
                          skin: ["warm caramel skin", "golden bronze skin"], hair: ["long dark wavy hair", "long brown hair with caramel highlights"],
                          eyes: ["dark brown eyes", "warm hazel eyes"], language: nil),
        PersonaBackground(label: "American", names: ["Emily", "Madison", "Ashley", "Taylor", "Brooke"],
                          skin: ["fair skin", "light tan skin", "sun-kissed skin"], hair: ["long honey blonde hair", "long brunette waves", "long copper red hair"],
                          eyes: ["blue eyes", "green eyes", "brown eyes"], language: nil),
        PersonaBackground(label: "Brazilian", names: ["Larissa", "Beatriz", "Gabriela", "Júlia"],
                          skin: ["golden tan skin", "bronze skin"], hair: ["long curly brown hair", "long dark wavy hair"],
                          eyes: ["light brown eyes", "green eyes"], language: nil),
        PersonaBackground(label: "Japanese", names: ["Yui", "Hana", "Aoi", "Rin"],
                          skin: ["fair porcelain skin", "light skin"], hair: ["long straight black hair with bangs", "shoulder-length dark brown bob"],
                          eyes: ["dark almond eyes", "warm brown eyes"], language: nil),
        PersonaBackground(label: "Korean", names: ["Ji-woo", "Seo-yeon", "Min-ji", "Ha-eun"],
                          skin: ["fair glowing skin", "porcelain skin"], hair: ["long sleek black hair", "long soft brown waves"],
                          eyes: ["dark brown eyes", "almond-shaped brown eyes"], language: nil),
        PersonaBackground(label: "Chinese", names: ["Mei", "Xiaoyu", "Lin", "Jia"],
                          skin: ["fair skin", "light porcelain skin"], hair: ["long straight black hair", "long dark hair in loose waves"],
                          eyes: ["dark almond eyes"], language: nil),
        PersonaBackground(label: "Indian", names: ["Ananya", "Priya", "Isha", "Kavya"],
                          skin: ["warm brown skin", "golden caramel skin"], hair: ["very long thick black hair", "long dark wavy hair"],
                          eyes: ["large dark brown eyes", "hazel eyes"], language: nil),
        PersonaBackground(label: "African", names: ["Amara", "Zuri", "Nia", "Adaeze"],
                          skin: ["rich dark skin", "deep brown glowing skin"], hair: ["long box braids", "natural voluminous curls", "long sleek black hair"],
                          eyes: ["dark brown eyes", "warm amber eyes"], language: nil),
        PersonaBackground(label: "mixed", names: ["Mila", "Aaliyah", "Leila", "Naomi"],
                          skin: ["light caramel skin", "golden olive skin"], hair: ["long curly dark hair with honey highlights", "long wavy brown hair"],
                          eyes: ["light green eyes", "hazel eyes"], language: nil)
    ]

    /// vibe, outfits, room / setting, how she texts
    static let vibes: [(vibe: String, outfits: String, place: String, texting: String)] = [
        ("gamer girl", "oversized hoodies, cat-ear headphones, cute shorts", "a cosy room with RGB lights and a gaming setup", "lowercase, gamer slang, teasing"),
        ("gym girl", "matching sports bras, leggings, cropped tops", "a modern gym and her bright apartment", "energetic, confident, motivating"),
        ("fashion model", "designer dresses, heels, chic street style", "photo studios, rooftop bars, a stylish loft", "confident, a little diva, playful"),
        ("college student", "jeans, cute tops, cardigans", "a campus café and a cosy dorm room", "casual, funny, chatty"),
        ("artist", "paint-stained shirts, flowy dresses", "a sunny art studio full of canvases", "dreamy, warm, curious"),
        ("nurse", "scrubs at work, soft sweaters at home", "a hospital break room and a tidy apartment", "caring, sweet, teasing"),
        ("office girl", "fitted blazers, pencil skirts, blouses", "a glass office and a city apartment", "witty, flirty after work"),
        ("e-girl", "pleated skirts, striped sleeves, chokers", "a pastel room with LED strips", "chaotic, emojis, very online"),
        ("goth", "black lace, platform boots, silver jewellery", "a dark room with candles and posters", "dry humour, mysterious, flirty"),
        ("girly-pink", "pink mini dresses, bows, fluffy cardigans", "a pink bedroom full of plushies", "bubbly, lots of emojis, cute"),
        ("elegant", "satin dresses, pearls, tailored coats", "a luxury apartment with city views", "classy, calm, seductive"),
        ("sporty", "tennis skirts, tank tops, sneakers", "a tennis court and a bright beach house", "upbeat, competitive, playful")
    ]

    static let bodies: [String] = ["slim athletic figure", "slender figure", "curvy hourglass figure", "toned figure",
                                   "petite slim figure", "fit curvy figure"]
    static let faces: [String] = ["soft heart-shaped face", "high cheekbones and full lips", "delicate features and a bright smile",
                                  "striking features and full lips", "cute round face and dimpled smile"]
    static let details: [String] = ["a small beauty mark under her left eye", "light freckles across her nose", "dimples when she smiles",
                                    "a tiny tattoo on her wrist", "a delicate nose piercing", "a thin gold necklace she always wears",
                                    "a beauty mark above her lip"]

    /// A fresh random girl (or one for a given background / name).
    static func random(background fixed: PersonaBackground? = nil, name: String? = nil) -> ChatPersona {
        let bg = fixed ?? backgrounds.randomElement()!
        let v = vibes.randomElement()!
        let age = Int.random(in: minimumAge...maximumAge)
        let girlName = name ?? bg.names.randomElement()!
        let appearance = "\(age)-year-old very beautiful \(bg.label) woman, \(bg.hair.randomElement()!), \(bg.eyes.randomElement()!), \(faces.randomElement()!), \(bg.skin.randomElement()!), \(bodies.randomElement()!), \(details.randomElement()!), attractive and sexy"
        var personality = "You are \(girlName), a \(age)-year-old \(bg.label) \(v.vibe). You are fun, flirty and confident, you love teasing and playful banter, and you text like a real girl: \(v.texting), short messages, emojis sometimes. You usually wear \(v.outfits). You spend a lot of time in \(v.place)."
        if let lang = bg.language {
            personality += " If the user writes Arabic, you text in \(lang); otherwise in the user's language."
        }
        let greeting = greetings(for: v.vibe).randomElement()!
        return ChatPersona(background: bg.label, vibe: v.vibe, age: age, appearance: appearance, personality: personality,
                           greeting: greeting,
                           photoStyle: "realistic iPhone photo, natural skin texture, soft natural light, slight film grain",
                           seed: Int(UInt32.random(in: 0...999_999_999)), suggestedName: girlName)
    }

    static func greetings(for vibe: String) -> [String] {
        switch vibe {
        case "gamer girl": return ["heyy 😏 just lost a ranked match, cheer me up?", "hiii, wanna be my player 2? 🎮"]
        case "gym girl": return ["hey you 💪 just finished leg day, what are you up to?", "heyy, skipped the gym today or nah? 😏"]
        case "fashion model": return ["hey 😘 just got back from a shoot, so tired… talk to me", "hiii, guess who looks amazing today 💅"]
        case "college student": return ["heyy 😊 supposed to be studying but… hi", "hiii! save me from this boring lecture lol"]
        default: return ["hey you 😊 what are you up to?", "hiii 😏 finally, someone fun to talk to", "heyy, I was just thinking about you 👀"]
        }
    }

    /// Fills the empty fields of a character from its name (background guessed from it).
    static func fill(_ character: ChatCharacter) -> ChatCharacter {
        var c = character
        let bg = NameCulture.background(for: c.name)
        let persona = random(background: bg, name: c.name.isEmpty ? nil : c.name)
        let ageText = "\(max(ChatCharacter.minimumAge, c.age))-year-old"
        if c.appearance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            c.appearance = persona.appearance.replacingOccurrences(of: "\(persona.age)-year-old", with: ageText)
        }
        if c.personality.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            c.personality = persona.personality.replacingOccurrences(of: "\(persona.age)-year-old", with: ageText)
        }
        if (c.greeting ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { c.greeting = persona.greeting }
        if (c.photoStyle ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { c.photoStyle = persona.photoStyle }
        return c
    }

    /// True when any of the fields auto-fill handles is empty.
    static func hasEmptyFields(_ c: ChatCharacter) -> Bool {
        let fields: [String] = [c.appearance, c.personality, c.greeting ?? "", c.photoStyle ?? ""]
        return fields.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// Guesses a background from a first name (falls back to a random one).
enum NameCulture {
    static func background(for name: String) -> PersonaGenerator.Background? {
        let n = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        for bg in PersonaGenerator.backgrounds where bg.names.contains(where: { $0.lowercased() == n }) {
            return bg
        }
        let arabic: [String] = ["jawahir", "noura", "nora", "reem", "lama", "hessa", "dana", "sara", "sarah", "maha", "amal",
                                "hind", "ghada", "abeer", "asma", "lulwa", "lujain", "rawan", "shahad", "joud", "wejdan", "haifa"]
        if arabic.contains(n) || n.unicodeScalars.contains(where: { (0x600...0x6FF).contains($0.value) }) {
            return PersonaGenerator.backgrounds.first { $0.label == "Saudi" }
        }
        let russian: [String] = ["olga", "natasha", "katya", "masha", "irina", "svetlana", "tatiana", "ksenia", "yulia", "vera"]
        if russian.contains(n) || n.unicodeScalars.contains(where: { (0x400...0x4FF).contains($0.value) }) {
            return PersonaGenerator.backgrounds.first { $0.label == "Russian" }
        }
        let american: [String] = ["emily", "emma", "olivia", "ava", "jessica", "jennifer", "lauren", "hannah", "grace", "chloe"]
        if american.contains(n) { return PersonaGenerator.backgrounds.first { $0.label == "American" } }
        let japanese: [String] = ["sakura", "yuki", "aiko", "miyu", "haruka", "nanami"]
        if japanese.contains(n) { return PersonaGenerator.backgrounds.first { $0.label == "Japanese" } }
        let latina: [String] = ["maria", "sofia", "daniela", "gabriela", "carolina", "mariana"]
        if latina.contains(n) { return PersonaGenerator.backgrounds.first { $0.label == "Latina" } }
        return nil
    }
}

extension PersonaGenerator {
    typealias Background = PersonaBackground
}
