import Foundation
import UIKit
import Vision

/// Builds a prompt for Edit Picture / Extend when the prompt box is empty.
enum AutoPrompt {
    /// Hidden wording added to automatic prompts (never shown in the prompt box).
    static let continuation = "seamless natural continuation of the same photo, same lighting, same style"

    /// Visible part: the gallery image's own prompt, or labels Apple Vision sees.
    static func visible(sourcePrompt: String?, labels: [String]) -> String {
        if let p = sourcePrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty { return p }
        if labels.isEmpty { return "a photo" }
        return "a photo of " + labels.joined(separator: ", ")
    }

    /// On-device image labels (e.g. "people", "beach", "sky"), best first.
    static func labels(for image: UIImage, limit: Int = 5) async -> [String] {
        guard let cg = image.cgImage else { return [] }
        return await Task.detached(priority: .utility) { () -> [String] in
            let request = VNClassifyImageRequest()
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return []
            }
            let observations = request.results ?? []
            return observations
                .filter { $0.confidence > 0.3 }
                .sorted { $0.confidence > $1.confidence }
                .prefix(limit)
                .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
        }.value
    }
}
