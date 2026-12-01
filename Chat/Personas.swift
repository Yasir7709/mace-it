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
    /// "female" (default) or "male".
    var gender: String? = nil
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
        // A man's name (e.g. "Faisal") makes a male character when no gender was chosen.
        let n = c.name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let maleLook: MaleLook? = maleLooks.first { (l: MaleLook) -> Bool in l.names.contains { $0.lowercased() == n } }
        if c.gender == nil && maleLook != nil { c.gender = "male" }
        let bg: PersonaBackground? = maleLook.flatMap { (l: MaleLook) -> PersonaBackground? in
            backgrounds.first { $0.label == l.label }
        } ?? NameCulture.background(for: c.name)
        let persona: ChatPersona = c.isMale
            ? randomMan(background: bg, name: c.name.isEmpty ? nil : c.name)
            : random(background: bg, name: c.name.isEmpty ? nil : c.name)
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

// MARK: - Random men (same rules as Mia: always an adult, 20–30, very good-looking)

/// Male names and looks per background (the label matches PersonaBackground).
struct MaleLook {
    let label: String
    let names: [String]
    let hair: [String]
    let beard: [String]
}

extension PersonaGenerator {
    static let maleLooks: [MaleLook] = [
        MaleLook(label: "Saudi", names: ["Faisal", "Abdulaziz", "Turki", "Saud", "Nawaf", "Fahad", "Khalid"],
                 hair: ["short neat black hair", "short wavy black hair", "black hair in a modern fade"],
                 beard: ["a well-groomed full black beard", "a sharp short beard", "light stubble"]),
        MaleLook(label: "Gulf Arab", names: ["Hamad", "Rashid", "Saif", "Mansour", "Zayed"],
                 hair: ["short black hair", "short dark hair swept back"], beard: ["a neat trimmed beard", "a sharp goatee"]),
        MaleLook(label: "Levantine", names: ["Karim", "Omar", "Rami", "Tarek", "Ziad"],
                 hair: ["short dark brown hair", "thick wavy brown hair"], beard: ["light stubble", "a short trimmed beard"]),
        MaleLook(label: "Egyptian", names: ["Youssef", "Ahmed", "Mostafa", "Karim"],
                 hair: ["short curly black hair", "short dark hair"], beard: ["a neat short beard", "light stubble"]),
        MaleLook(label: "Moroccan", names: ["Amine", "Yassine", "Mehdi", "Hamza"],
                 hair: ["short curly dark hair", "wavy dark hair"], beard: ["light stubble", "a trimmed beard"]),
        MaleLook(label: "Persian", names: ["Arash", "Dariush", "Kian", "Reza"],
                 hair: ["thick dark brown hair", "short black hair"], beard: ["a well-groomed beard", "light stubble"]),
        MaleLook(label: "Turkish", names: ["Emre", "Burak", "Kerem", "Can"],
                 hair: ["short dark brown hair", "thick wavy hair"], beard: ["a trimmed beard", "light stubble"]),
        MaleLook(label: "European", names: ["Lucas", "Matteo", "Julien", "Alexander", "Leon"],
                 hair: ["short tousled brown hair", "short blond hair", "dark hair swept back"],
                 beard: ["clean-shaven", "light stubble", "a short beard"]),
        MaleLook(label: "Russian", names: ["Dmitri", "Alexei", "Ivan", "Nikolai", "Maxim"],
                 hair: ["short light brown hair", "short dark blond hair"], beard: ["clean-shaven", "light stubble"]),
        MaleLook(label: "Ukrainian", names: ["Andriy", "Taras", "Bohdan", "Oleh"],
                 hair: ["short blond hair", "short chestnut hair"], beard: ["light stubble", "clean-shaven"]),
        MaleLook(label: "Scandinavian", names: ["Erik", "Lars", "Magnus", "Oskar"],
                 hair: ["short platinum blond hair", "longer swept-back blond hair"], beard: ["a short blond beard", "clean-shaven"]),
        MaleLook(label: "Latina", names: ["Mateo", "Diego", "Santiago", "Alejandro"],
                 hair: ["thick dark wavy hair", "short black hair"], beard: ["light stubble", "a trimmed beard"]),
        MaleLook(label: "American", names: ["Jake", "Ryan", "Tyler", "Mason", "Ethan"],
                 hair: ["short brown hair", "short sandy blond hair", "dark hair in a modern cut"],
                 beard: ["clean-shaven", "light stubble"]),
        MaleLook(label: "Brazilian", names: ["Rafael", "Thiago", "Gustavo", "Bruno"],
                 hair: ["short curly brown hair", "dark wavy hair"], beard: ["light stubble", "a trimmed beard"]),
        MaleLook(label: "Japanese", names: ["Haruto", "Ren", "Sota", "Kaito"],
                 hair: ["short black hair with textured bangs", "medium-length black hair"], beard: ["clean-shaven"]),
        MaleLook(label: "Korean", names: ["Min-jun", "Ji-hoon", "Seo-jun", "Hyun-woo"],
                 hair: ["soft black hair with a middle part", "short dark brown hair"], beard: ["clean-shaven"]),
        MaleLook(label: "Chinese", names: ["Wei", "Hao", "Jun", "Liang"],
                 hair: ["short black hair", "neat black hair swept to the side"], beard: ["clean-shaven"]),
        MaleLook(label: "Indian", names: ["Arjun", "Rohan", "Vikram", "Aditya"],
                 hair: ["thick black hair", "short wavy black hair"], beard: ["a well-groomed beard", "light stubble"]),
        MaleLook(label: "African", names: ["Kofi", "Jabari", "Chidi", "Malik"],
                 hair: ["a short fade", "short twists", "a clean buzz cut"], beard: ["a sharp trimmed beard", "clean-shaven"]),
        MaleLook(label: "mixed", names: ["Adam", "Zane", "Elias", "Noah"],
                 hair: ["curly dark hair", "short wavy brown hair"], beard: ["light stubble", "a short beard"])
    ]

    static let maleVibes: [(vibe: String, outfits: String, place: String, texting: String)] = [
        ("gym guy", "fitted t-shirts, tank tops, joggers", "a modern gym and his bright apartment", "confident, motivating, a bit cocky"),
        ("businessman", "tailored suits, crisp shirts, a luxury watch", "a glass office and a penthouse with city views", "smooth, calm, charming"),
        ("gamer", "hoodies, joggers, headphones", "a room with RGB lights and a gaming setup", "lowercase, funny, teasing"),
        ("musician", "leather jackets, band tees, rings", "a small studio full of guitars", "laid-back, romantic, playful"),
        ("doctor", "scrubs at work, smart casual at home", "a hospital and a tidy modern apartment", "caring, witty, a little flirty"),
        ("traveller", "linen shirts, shorts, sunglasses", "beaches, cafés and hotel rooms around the world", "adventurous, warm, curious"),
        ("college student", "jeans, sneakers, varsity jackets", "a campus café and a messy dorm room", "casual, funny, chatty"),
        ("model", "designer streetwear, open shirts", "photo studios and rooftop bars", "confident, flirty, a little arrogant")
    ]

    static let maleBodies: [String] = ["tall athletic build", "lean muscular build", "broad-shouldered fit build",
                                       "toned swimmer's build", "strong muscular build"]
    static let maleFaces: [String] = ["a sharp jawline and high cheekbones", "a strong jaw and a warm smile",
                                      "chiselled features and a confident smile", "handsome symmetrical features"]
    static let maleDetails: [String] = ["a small scar on his eyebrow", "a silver chain he always wears", "a tattoo on his forearm",
                                        "a dimple when he smiles", "a classic watch on his wrist"]

    static func maleGreetings(for vibe: String) -> [String] {
        switch vibe {
        case "gym guy": return ["hey 💪 just finished training, what are you up to?", "yo, skipped the gym today or nah? 😏"]
        case "businessman": return ["hey you. finally done with meetings… talk to me", "good evening 😊 how was your day?"]
        case "gamer": return ["heyy, wanna be my player 2? 🎮", "just won a ranked match, celebrate with me 😏"]
        default: return ["hey you 😊 what are you up to?", "hey, I was just thinking about you 👀", "finally, someone fun to talk to 😏"]
        }
    }

    /// A fresh random man (or one for a given background / name). Always 20–30.
    static func randomMan(background fixed: PersonaBackground? = nil, name: String? = nil) -> ChatPersona {
        let bg = fixed ?? backgrounds.randomElement()!
        let look: MaleLook = maleLooks.first { $0.label == bg.label } ?? maleLooks.randomElement()!
        let v = maleVibes.randomElement()!
        let age = Int.random(in: minimumAge...maximumAge)
        let manName = name ?? look.names.randomElement()!
        let label: String = bg.label == "Latina" ? "Latino" : bg.label
        let appearance = "\(age)-year-old very handsome \(label) man, \(look.hair.randomElement()!), \(look.beard.randomElement()!), \(bg.eyes.randomElement()!), \(maleFaces.randomElement()!), \(bg.skin.randomElement()!), \(maleBodies.randomElement()!), \(maleDetails.randomElement()!), attractive and masculine"
        var personality = "You are \(manName), a \(age)-year-old \(label) \(v.vibe). You are fun, flirty and confident, you love teasing and playful banter, and you text like a real guy: \(v.texting), short messages, emojis sometimes. You usually wear \(v.outfits). You spend a lot of time in \(v.place)."
        if let lang = bg.language {
            personality += " If the user writes Arabic, you text in \(lang); otherwise in the user's language."
        }
        return ChatPersona(background: label, vibe: v.vibe, age: age, appearance: appearance, personality: personality,
                           greeting: maleGreetings(for: v.vibe).randomElement()!,
                           photoStyle: "realistic iPhone photo, natural skin texture, soft natural light, slight film grain",
                           seed: Int(UInt32.random(in: 0...999_999_999)), suggestedName: manName, gender: "male")
    }

    /// "Generate random character": every field of a new character (girl or man), 2:3 Fast.
    static func randomCharacter(male: Bool, keeping base: ChatCharacter) -> ChatCharacter {
        let p: ChatPersona = male ? randomMan() : random()
        var c = base
        c.name = p.suggestedName
        c.age = max(ChatCharacter.minimumAge, p.age)
        c.appearance = p.appearance
        c.personality = p.personality
        c.greeting = p.greeting
        c.photoStyle = p.photoStyle
        c.aspectRatio = SizeTable.defaultID
        c.useFixedSeed = true
        c.fixedSeed = p.seed
        c.gender = male ? "male" : "female"
        return c
    }
}
