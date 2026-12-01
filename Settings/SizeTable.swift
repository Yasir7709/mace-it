import Foundation

/// One size of THE shared size table (Imagine's size menu, the character sheet, random Mia
/// and chat pictures all use it).
struct SizeChoice: Identifiable, Hashable {
    let ratio: AspectRatio
    let fast: Bool
    let width: Int
    let height: Int

    /// "2:3" or "2:3 Fast" (also what a character saves).
    var id: String { fast ? ratio.rawValue + " Fast" : ratio.rawValue }
    var label: String { id }
    /// "2:3 Fast · 640×960"
    var detail: String { "\(label) · \(width)×\(height)" }
}

/// THE size table. Full sizes come from AspectRatio (SD 1.5 or SDXL); SDXL also has Fast
/// sizes (all multiples of 64). Fast sizes only exist for SDXL.
enum SizeTable {
    /// New characters and random Mia girls.
    static let defaultID: String = "2:3 Fast"

    /// SDXL Fast: 1:1 768×768, 2:3 640×960, 3:2 960×640, 9:16 576×1024, 16:9 1024×576.
    static func fastSize(_ r: AspectRatio) -> (width: Int, height: Int) {
        switch r {
        case .square: return (768, 768)
        case .portrait2x3: return (640, 960)
        case .landscape3x2: return (960, 640)
        case .tall9x16: return (576, 1024)
        case .wide16x9: return (1024, 576)
        }
    }

    static func full(sdxl: Bool) -> [SizeChoice] {
        AspectRatio.allCases.map { (r: AspectRatio) -> SizeChoice in
            let s = r.size(sdxl: sdxl)
            return SizeChoice(ratio: r, fast: false, width: s.width, height: s.height)
        }
    }

    static var fast: [SizeChoice] {
        AspectRatio.allCases.map { (r: AspectRatio) -> SizeChoice in
            let s = fastSize(r)
            return SizeChoice(ratio: r, fast: true, width: s.width, height: s.height)
        }
    }

    /// Every size offered for this model type.
    static func choices(sdxl: Bool) -> [SizeChoice] {
        sdxl ? full(sdxl: true) + fast : full(sdxl: false)
    }

    /// A saved id ("2:3", "2:3 Fast", old "9:16") for this model type. Fast falls back to
    /// the full size for SD 1.5.
    static func choice(id: String?, sdxl: Bool) -> SizeChoice {
        let text: String = (id ?? defaultID).trimmingCharacters(in: .whitespaces)
        let isFast: Bool = text.hasSuffix("Fast")
        let ratioText: String = isFast ? String(text.dropLast(4)).trimmingCharacters(in: .whitespaces) : text
        let ratio: AspectRatio = AspectRatio(rawValue: ratioText) ?? .portrait2x3
        if isFast && sdxl {
            let s = fastSize(ratio)
            return SizeChoice(ratio: ratio, fast: true, width: s.width, height: s.height)
        }
        let s = ratio.size(sdxl: sdxl)
        return SizeChoice(ratio: ratio, fast: false, width: s.width, height: s.height)
    }

    /// The table entry with exactly this size (nil for custom sizes).
    static func matching(width: Int, height: Int) -> SizeChoice? {
        (full(sdxl: true) + fast + full(sdxl: false)).first { $0.width == width && $0.height == height }
    }
}
