import Foundation
import CryptoKit

/// Optional online lookup of a model's recommended settings on Civitai.
/// Generation itself always stays offline; this only runs when the person taps
/// "Find recommended settings".
enum Civitai {

    struct Found {
        var modelName: String
        var baseModel: String
        var trainedWords: [String]
        var exampleCount: Int
        var steps: Int?
        var cfg: Double?
        var sampler: Sampler?
        var samplerNote: String?
        var clipSkip: Int?
        var width: Int?
        var height: Int?
        var negativePrompt: String?
        var matchedBy: String       // "file fingerprint" or "name search"

        var isSD15: Bool { baseModel.lowercased().contains("1.5") || baseModel.lowercased().contains("sd 1") }
        /// Pony / Illustrious / NoobAI / plain SDXL are all SDXL underneath.
        var isSDXL: Bool {
            let b = baseModel.lowercased()
            return b.contains("sdxl") || b.contains("pony") || b.contains("illustrious") || b.contains("noob")
        }
        var style: SDXLStyle { SDXLStyle.guess(baseModel) }
        func matches(_ family: ModelFamily) -> Bool { family == .sdxl ? isSDXL : isSD15 }
    }

    enum LookupError: LocalizedError {
        case offline
        case notFound
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .offline: return "You're offline. Connect to the internet to look this model up, or enter the values by hand."
            case .notFound: return "This model wasn't found on Civitai. You can still enter its settings by hand."
            case .failed(let why): return "Couldn't reach Civitai (\(why)). You can still enter the settings by hand."
            }
        }
    }

    // MARK: Lookup

    /// Tries the file fingerprint first (exact match), then a name search.
    static func find(sha256: String?, name: String, engine: EngineKind) async throws -> Found {
        if let hash = sha256, !hash.isEmpty {
            if let json = try await get("https://civitai.com/api/v1/model-versions/by-hash/\(hash)") as? [String: Any] {
                return summarize(version: json, modelName: (json["model"] as? [String: Any])?["name"] as? String,
                                 engine: engine, matchedBy: "file fingerprint")
            }
        }
        let query = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-mlx", with: "")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        guard let json = try await get("https://civitai.com/api/v1/models?limit=3&types=Checkpoint&query=\(encoded)") as? [String: Any],
              let items = json["items"] as? [[String: Any]], let first = items.first,
              let versions = first["modelVersions"] as? [[String: Any]], let version = versions.first else {
            throw LookupError.notFound
        }
        return summarize(version: version, modelName: first["name"] as? String, engine: engine, matchedBy: "name search")
    }

    /// GET returning parsed JSON, nil for 404.
    private static func get(_ urlString: String) async throws -> Any? {
        guard let url = URL(string: urlString) else { throw LookupError.notFound }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { return nil }
            guard (200..<300).contains(status) else { throw LookupError.failed("status \(status)") }
            return try JSONSerialization.jsonObject(with: data)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotFindHost, .timedOut:
                throw LookupError.offline
            default:
                throw LookupError.failed(error.localizedDescription)
            }
        }
    }

    // MARK: Summary of the example images

    static func summarize(version: [String: Any], modelName: String?, engine: EngineKind, matchedBy: String) -> Found {
        let images = (version["images"] as? [[String: Any]]) ?? []
        let metas = images.compactMap { $0["meta"] as? [String: Any] }

        func mostCommon<T: Hashable>(_ values: [T]) -> T? {
            var counts: [T: Int] = [:]
            for v in values { counts[v, default: 0] += 1 }
            return counts.max { $0.value < $1.value }?.key
        }
        func number(_ any: Any?) -> Double? {
            if let n = any as? NSNumber { return n.doubleValue }
            if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
            return nil
        }

        let steps = mostCommon(metas.compactMap { number($0["steps"]) }.map { Int($0) })
        let cfg = mostCommon(metas.compactMap { number($0["cfgScale"]) }.map { ($0 * 2).rounded() / 2 })
        let clip = mostCommon(metas.compactMap { number($0["Clip skip"] ?? $0["clipSkip"]) }.map { Int($0) })
        let samplerName = mostCommon(metas.compactMap { $0["sampler"] as? String })
        let size = mostCommon(metas.compactMap { $0["Size"] as? String })
        let negative = mostCommon(metas.compactMap { ($0["negativePrompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })

        var width: Int?, height: Int?
        if let size = size {
            let parts = size.lowercased().split(separator: "x").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2 { width = parts[0]; height = parts[1] }
        }
        var mapped: (Sampler, String?)? = nil
        if let name = samplerName { mapped = mapSampler(name, engine: engine) }

        return Found(
            modelName: modelName ?? (version["name"] as? String) ?? "Unknown model",
            baseModel: version["baseModel"] as? String ?? "?",
            trainedWords: (version["trainedWords"] as? [String] ?? []).filter { !$0.isEmpty },
            exampleCount: metas.count,
            steps: steps.map { min(50, max(1, $0)) },
            cfg: cfg.map { min(20, max(1, $0)) },
            sampler: mapped?.0,
            samplerNote: mapped?.1,
            clipSkip: clip.map { min(2, max(1, $0)) },
            width: width,
            height: height,
            negativePrompt: negative.map { String($0.prefix(500)) },
            matchedBy: matchedBy
        )
    }

    /// Civitai / AUTOMATIC1111 sampler names → ours (closest when unsupported).
    static func mapSampler(_ name: String, engine: EngineKind) -> (Sampler, String?) {
        let n = name.lowercased()
        var result: Sampler
        var exact = true
        if n == "lcm" || n.hasPrefix("lcm") { result = .lcm }
        else if n.contains("sgm") || n.contains("trailing") { result = n.contains(" a") || n.contains("_a") ? .eulerATrailing : .eulerTrailing; exact = false }
        else if n == "euler a" || n == "euler_a" || n.hasPrefix("euler a") { result = .eulerA }
        else if n == "euler" { result = .euler }
        else if n == "ddim" { result = .ddim }
        else if n == "dpm++ 2m karras" { result = .dpmpp2mKarras }
        else if n == "dpm++ 2m" { result = .dpmpp2m }
        else if n.contains("pndm") || n.contains("plms") { result = .pndm }
        else if n.contains("karras") { result = .dpmpp2mKarras; exact = false }
        else if n.contains(" a") || n.hasSuffix("a") { result = .eulerA; exact = false }
        else { result = .dpmpp2m; exact = false }

        let supported = engine.supportedSamplers
        if !supported.contains(result) {
            result = supported.contains(.dpmpp2m) ? .dpmpp2m : (supported.first ?? .dpmpp2m)
            exact = false
        }
        return (result, exact ? nil : "“\(name)” isn't available here, so the closest one (\(result.displayName)) is used.")
    }

    // MARK: File fingerprint

    /// SHA-256 of a file, read in 8 MB pieces (a 2–4 GB model takes a few seconds).
    static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data? = autoreleasepool { try? handle.read(upToCount: 8 * 1024 * 1024) }
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02X", $0) }.joined()
    }
}
