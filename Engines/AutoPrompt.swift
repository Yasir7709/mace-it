import Foundation
import UIKit
import Vision

/// Builds a prompt for Edit Picture / Extend when the prompt box is empty.
/// Order: the image's own saved prompt (see ImageProvenance), then an on-device
/// description: subject + setting + lighting, e.g. "photo of a person, indoors, soft warm light".
enum AutoPrompt {
    /// Hidden wording added to automatic prompts (never shown in the prompt box).
    static let continuation = "seamless natural continuation of the same photo, same lighting, same style"

    /// Visible part: the image's own prompt, or the on-device description.
    static func visible(sourcePrompt: String?, description: String?) -> String {
        if let p = sourcePrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty { return p }
        if let d = description, !d.isEmpty { return d }
        return "a photo"
    }

    /// Labels that say nothing useful about what to paint.
    static let generic: Set<String> = [
        "art", "decoration", "frame", "structure", "material", "textile", "pattern", "wood_processed",
        "people", "adult", "person", "portrait", "photograph", "photo", "selfie", "illustrations",
        "drawing", "painting", "consumer_electronics", "liquid", "container", "conveyance",
        "machine", "tool", "games", "document", "screenshot", "text", "light", "lamp", "shadow",
        "wall", "floor", "ceiling", "window", "door", "furniture", "clothing", "apparel", "jacket",
        "shirt", "hair", "face", "head", "hand", "arm", "leg", "skin", "smile", "eye"
    ]

    /// Label → setting phrase.
    static let settings: [String: String] = [
        "indoor": "indoors", "interior_room": "indoors", "room": "indoors", "living_room": "in a living room",
        "bedroom": "in a bedroom", "kitchen": "in a kitchen", "office": "in an office", "restaurant": "in a restaurant",
        "studio": "in a studio", "outdoor": "outdoors", "sky": "outdoors", "beach": "on a beach",
        "mountain": "in the mountains", "forest": "in a forest", "street": "on a street", "city": "in a city",
        "cityscape": "in a city", "park": "in a park", "garden": "in a garden", "snow": "in the snow",
        "desert": "in a desert", "lake": "by a lake", "ocean": "by the ocean", "sea": "by the sea",
        "water": "by the water", "field": "in a field", "night_sky": "at night", "sunset_sunrise": "at sunset"
    ]

    /// "photo of a person, indoors, soft warm light" (on-device, a fraction of a second).
    static func describe(_ image: UIImage) async -> String? {
        guard let cg = image.cgImage else { return nil }
        return await Task.detached(priority: .utility) { () -> String? in
            let classify = VNClassifyImageRequest()
            let humans = VNDetectHumanRectanglesRequest()
            humans.upperBodyOnly = false
            let faces = VNDetectFaceRectanglesRequest()
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try? handler.perform([classify, humans, faces])

            let labels = (classify.results ?? [])
                .filter { $0.confidence > 0.25 }
                .sorted { $0.confidence > $1.confidence }
                .map { $0.identifier }
            let peopleCount = max(humans.results?.count ?? 0, faces.results?.count ?? 0)

            var subject: String?
            if peopleCount > 0 {
                if labels.contains("baby") { subject = "a baby" }
                else if labels.contains("child") { subject = peopleCount > 1 ? "children" : "a child" }
                else { subject = peopleCount == 1 ? "a person" : (peopleCount == 2 ? "two people" : "a group of people") }
            } else {
                subject = labels.first { !generic.contains($0) && settings[$0] == nil }
                    .map { $0.replacingOccurrences(of: "_", with: " ") }
                    .map { "a " + $0 }
            }
            let setting = labels.compactMap { settings[$0] }.first
            let lighting = lightingPhrase(cg)
            var parts: [String] = []
            parts.append("photo of " + (subject ?? "a scene"))
            if let s = setting { parts.append(s) }
            if let l = lighting { parts.append(l) }
            return parts.joined(separator: ", ")
        }.value
    }

    /// From average brightness and colour: "bright light", "soft warm light", "low light"…
    static func lightingPhrase(_ image: CGImage) -> String? {
        let side = 24
        var px = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = px.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var r = 0.0, g = 0.0, b = 0.0
        for i in 0..<(side * side) {
            r += Double(px[i * 4]); g += Double(px[i * 4 + 1]); b += Double(px[i * 4 + 2])
        }
        let n = Double(side * side) * 255
        r /= n; g /= n; b /= n
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        let tone = r - b > 0.06 ? "warm " : (b - r > 0.06 ? "cool " : "")
        if lum > 0.62 { return "bright \(tone)light" }
        if lum < 0.28 { return "low \(tone)light" }
        return "soft \(tone)light"
    }
}
