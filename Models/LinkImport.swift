import Foundation

/// Where an "Add from link" paste points.
enum LinkSource: Equatable {
    /// "owner/repo" or huggingface.co/owner/repo (optionally /tree/main/<folder>).
    case hfRepo(repo: String, folder: String?)
    /// huggingface.co/owner/repo/blob|resolve/<rev>/<path>.
    case hfFile(repo: String, path: String)
    /// civitai.com/models/<id>[?modelVersionId=<v>] or civitai.com/api/download/models/<v>.
    case civitai(model: Int?, version: Int?)

    var display: String {
        switch self {
        case .hfRepo(let repo, let folder): return "huggingface.co/" + repo + (folder.map { "/" + $0 } ?? "")
        case .hfFile(let repo, let path): return "huggingface.co/" + repo + "/" + path
        case .civitai(let model, let version):
            if let m = model { return "civitai.com/models/\(m)" + (version.map { "?modelVersionId=\($0)" } ?? "") }
            return "civitai.com · version \(version ?? 0)"
        }
    }
}

enum LinkParser {
    static func parse(_ raw: String) -> LinkSource? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        let lower = text.lowercased()
        if lower.contains("civitai.com") || lower.contains("civitai.green") {
            return parseCivitai(text)
        }
        // A bare "owner/repo".
        if !lower.contains("://") && !lower.hasPrefix("huggingface.co") && !lower.hasPrefix("hf.co") && !lower.hasPrefix("www.") {
            text = text.hasSuffix("/") ? String(text.dropLast()) : text
            return isRepoName(text) ? .hfRepo(repo: text, folder: nil) : nil
        }
        if !lower.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host?.lowercased(),
              host == "huggingface.co" || host == "www.huggingface.co" || host == "hf.co" else { return nil }
        let parts: [String] = url.path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        guard parts.count >= 2 else { return nil }
        if ["datasets", "spaces", "collections", "docs", "papers"].contains(parts[0]) { return nil }
        let repo = parts[0] + "/" + parts[1]
        guard isRepoName(repo) else { return nil }
        if parts.count >= 5, parts[2] == "blob" || parts[2] == "resolve" {
            return .hfFile(repo: repo, path: parts[4...].joined(separator: "/"))
        }
        if parts.count >= 5, parts[2] == "tree" {
            return .hfRepo(repo: repo, folder: parts[4...].joined(separator: "/"))
        }
        return .hfRepo(repo: repo, folder: nil)
    }

    static func isRepoName(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return text.unicodeScalars.allSatisfy { $0 == "/" || allowed.contains($0) }
    }

    private static func parseCivitai(_ raw: String) -> LinkSource? {
        let text = raw.lowercased().contains("://") ? raw : "https://" + raw
        guard let parts = URLComponents(string: text) else { return nil }
        let path: [String] = parts.path.split(separator: "/").map(String.init)
        let versionParam: Int? = parts.queryItems?.first(where: { $0.name == "modelVersionId" })?.value.flatMap { Int($0) }
        if let i = path.firstIndex(of: "models"), i + 1 < path.count, let id = Int(path[i + 1]) {
            // /api/download/models/<version> is a version id; /models/<id> is a model id.
            if path.contains("download") { return .civitai(model: nil, version: id) }
            return .civitai(model: id, version: versionParam)
        }
        if let v = versionParam { return .civitai(model: nil, version: v) }
        return nil
    }
}

/// What a link turned out to be.
enum LinkKind: Hashable {
    case sdxl
    case sd15
    case coreML
    case lora(ModelFamily)
    case upscaler
    case chat(vision: Bool)
    case inpaintPro
    case unsupported(String)

    var title: String {
        switch self {
        case .sdxl: return "SDXL checkpoint"
        case .sd15: return "SD 1.5 checkpoint"
        case .coreML: return "Core ML model"
        case .lora(let f): return f == .sdxl ? "SDXL LoRA" : (f == .sd15 ? "SD 1.5 LoRA" : "LoRA")
        case .upscaler: return "Upscaler"
        case .chat(let vision): return vision ? "Chat model (vision)" : "Chat model"
        case .inpaintPro: return "Editing add-on (Inpaint Pro)"
        case .unsupported: return "Not supported"
        }
    }

    var isUsable: Bool {
        if case .unsupported = self { return false }
        return true
    }

    /// Where it ends up.
    var section: String {
        switch self {
        case .sdxl, .sd15, .coreML: return "Image models"
        case .lora: return "LoRAs"
        case .upscaler: return "Upscalers"
        case .chat: return "Chat models"
        case .inpaintPro: return "Editing"
        case .unsupported: return ""
        }
    }

    /// Order for choosing the main thing in a repo with several kinds of files.
    var rank: Int {
        switch self {
        case .sdxl, .sd15: return 0
        case .lora: return 1
        case .upscaler: return 2
        case .coreML: return 3
        case .chat, .inpaintPro: return 4
        case .unsupported: return 9
        }
    }
}

/// One file the link offers.
struct LinkFile: Identifiable, Hashable {
    var path: String
    var url: URL
    var size: Int64
    /// From the file's header / the site's metadata (nil = not checked).
    var kind: LinkKind?
    /// "fp16 · pruned"…
    var note: String = ""
    var vPred: Bool = false
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

/// Everything shown on the confirm card before anything is downloaded.
struct LinkPlan: Identifiable {
    let id = UUID()
    var title: String
    var source: LinkSource
    var kind: LinkKind
    /// "Illustrious", "SDXL 1.0", "SD 1.5"…
    var baseModel: String = ""
    /// Choices (single-file kinds) or every file (chat model, Inpaint Pro).
    var files: [LinkFile]
    var multiFile: Bool = false
    var selected: String?
    var triggerWords: [String] = []
    var vPred: Bool = false
    var auth: String? = nil
    var repo: String? = nil
    var notes: [String] = []

    var selectedFile: LinkFile? {
        if let s = selected, let f = files.first(where: { $0.path == s }) { return f }
        return files.first
    }

    /// The kind of what will really be downloaded (the chosen file's, when known).
    var effectiveKind: LinkKind {
        if !multiFile, let k = selectedFile?.kind { return k }
        return kind
    }

    var downloadBytes: Int64 {
        multiFile ? files.reduce(0) { $0 + $1.size } : (selectedFile?.size ?? 0)
    }

    var isVPred: Bool { vPred || (selectedFile?.vPred ?? false) }
}

/// What the finisher needs after an app restart (saved next to the download list).
struct LinkJobInfo: Codable {
    var jobID: String
    var title: String
    var kindTitle: String
    var triggerWords: [String]
    var baseModel: String
    var fileName: String
}

/// Sizes and warnings for the confirm card.
enum LinkEstimate {
    static func finalBytes(_ kind: LinkKind, download: Int64, bits: Int) -> Int64 {
        switch kind {
        case .sdxl: return SDXLConverter.estimatedBytes(bits: bits)
        case .sd15: return 2_100_000_000
        case .coreML: return Int64(Double(download) * 1.05)
        default: return download
        }
    }

    /// "SDXL checkpoint · Illustrious · 6.9 GB download → ~4.4 GB after 8-bit conversion"
    static func summary(_ plan: LinkPlan, bits: Int) -> String {
        let kind = plan.effectiveKind
        var parts: [String] = [kind.title]
        if !plan.baseModel.isEmpty { parts.append(plan.baseModel) }
        let down = plan.downloadBytes
        var size = down > 0 ? "\(gb(down)) download" : "size unknown"
        switch kind {
        case .sdxl: size += " → ~\(gb(finalBytes(kind, download: down, bits: bits))) after \(bits)-bit conversion"
        case .sd15: size += " → ~\(gb(finalBytes(kind, download: down, bits: bits))) after conversion"
        default: break
        }
        parts.append(size)
        return parts.joined(separator: " · ")
    }

    static func gb(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.1f GB", Double(bytes) / 1e9) : String(format: "%.0f MB", Double(bytes) / 1e6)
    }

    static func freeStorage() -> Int64 {
        let v = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        return Int64(v)
    }

    /// Storage and memory warnings for this iPhone.
    static func warnings(_ plan: LinkPlan, bits: Int) -> [String] {
        var out: [String] = []
        let kind = plan.effectiveKind
        let down = plan.downloadBytes
        let final = finalBytes(kind, download: down, bits: bits)
        // The download stays until the conversion is done, so both are needed for a while.
        let converts: Bool = kind == .sdxl || kind == .sd15
        let need: Int64 = (converts ? down + final : max(down, final)) + 300_000_000
        let free = freeStorage()
        if free > 0 && free < need {
            out.append("Not enough free storage: this needs about \(gb(need)) while it's added, and only \(gb(free)) is free.")
        }
        let ram = Int64(ProcessInfo.processInfo.physicalMemory)
        switch kind {
        case .sdxl, .coreML:
            if kind == .sdxl && ram > 0 && ram < 6_000_000_000 {
                out.append("This iPhone has \(gb(ram)) of memory: SDXL models may be closed by iOS. Choose 4-bit, or use an SD 1.5 model.")
            }
        case .chat:
            if down > chatModelWarningBytes {
                out.append("This chat model is \(gb(down)). Models over 5 GB will not run on this iPhone.")
            } else if ram > 0 && Double(down) > Double(ram) * 0.45 {
                out.append("This chat model is large for this iPhone's \(gb(ram)) of memory and may be closed by iOS.")
            }
        default:
            break
        }
        if plan.isVPred {
            out.insert("This is a v-prediction model and may give grey or burnt pictures in this app.", at: 0)
        }
        return out + plan.notes
    }
}
