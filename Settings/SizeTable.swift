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

// MARK: Server sizes (the selected server model's own sizes)

/// One size of a server model. `hires` = made at the base size, then hires fix ×1.5.
struct ServerSizeChoice: Identifiable, Hashable {
    let label: String
    let width: Int
    let height: Int
    var hires: Bool = false

    var id: String { "\(label)|\(width)x\(height)|\(hires)" }
    var finalWidth: Int { hires ? Int(Double(width) * 1.5) / 8 * 8 : width }
    var finalHeight: Int { hires ? Int(Double(height) * 1.5) / 8 * 8 : height }
    /// "832×1216 → 1248×1824" or "1328×1328"
    var detail: String { hires ? "\(width)×\(height) → \(finalWidth)×\(finalHeight)" : "\(width)×\(height)" }
}

enum ServerSizes {
    /// SDXL "Full quality": base size + hires fix ×1.5 (SDXL never directly above its base size).
    static let sdxlFull: [ServerSizeChoice] = [
        ServerSizeChoice(label: "1:1", width: 1024, height: 1024, hires: true),
        ServerSizeChoice(label: "2:3", width: 832, height: 1216, hires: true),
        ServerSizeChoice(label: "3:2", width: 1216, height: 832, hires: true),
        ServerSizeChoice(label: "9:16", width: 768, height: 1344, hires: true),
        ServerSizeChoice(label: "16:9", width: 1344, height: 768, hires: true)]
    static var sdxlFast: [ServerSizeChoice] {
        SizeTable.fast.map { (c: SizeChoice) -> ServerSizeChoice in ServerSizeChoice(label: c.label, width: c.width, height: c.height) }
    }
    static let qwen: [ServerSizeChoice] = [
        ServerSizeChoice(label: "1:1", width: 1328, height: 1328), ServerSizeChoice(label: "2:3", width: 1056, height: 1584),
        ServerSizeChoice(label: "3:2", width: 1584, height: 1056), ServerSizeChoice(label: "9:16", width: 928, height: 1664),
        ServerSizeChoice(label: "16:9", width: 1664, height: 928)]
    static let zImage: [ServerSizeChoice] = [
        ServerSizeChoice(label: "1:1", width: 1280, height: 1280), ServerSizeChoice(label: "2:3", width: 1088, height: 1632),
        ServerSizeChoice(label: "3:2", width: 1632, height: 1088)]
    static let krea: [ServerSizeChoice] = [
        ServerSizeChoice(label: "1:1", width: 1280, height: 1280), ServerSizeChoice(label: "2:3", width: 960, height: 1440),
        ServerSizeChoice(label: "3:2", width: 1440, height: 960)]

    static func turbo(_ t: TurboModel) -> [ServerSizeChoice] { t == .zImage ? zImage : krea }
}
