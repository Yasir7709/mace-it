import Foundation

/// The CLIP byte-pair-encoding tokenizer (same algorithm as OpenAI's / Hugging Face's
/// CLIPTokenizer). Needs vocab.json + merges.txt of CLIP ViT-L/14.
final class CLIPTokenizer {
    struct Output {
        /// Always exactly 77 ids: <start>, tokens…, <end>, padding.
        var ids: [Int32]
        /// True when the prompt was longer than 75 tokens and was cut.
        var truncated: Bool
    }

    private let vocab: [String: Int]
    private let ranks: [String: Int]
    private var cache: [String: [String]] = [:]
    private let byteEncoder: [UInt8: Character]
    private let regex: NSRegularExpression

    init(vocabURL: URL, mergesURL: URL) throws {
        let vocabData = try Data(contentsOf: vocabURL)
        guard let raw = try JSONSerialization.jsonObject(with: vocabData) as? [String: Any] else {
            throw TokenizerError.unreadable("vocab.json")
        }
        var v: [String: Int] = [:]
        v.reserveCapacity(raw.count)
        for (k, value) in raw {
            if let n = (value as? NSNumber)?.intValue { v[k] = n }
        }
        guard v.count > 40_000 else { throw TokenizerError.unreadable("vocab.json") }
        vocab = v

        let mergesText = try String(contentsOf: mergesURL, encoding: .utf8)
        var r: [String: Int] = [:]
        var rank = 0
        // CLIP uses the first 49152 - 256 - 2 merges (after the "#version" line).
        let maxMerges = 49152 - 256 - 2
        for line in mergesText.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#version") { continue }
            if rank >= maxMerges { break }
            let parts = line.split(separator: " ")
            guard parts.count == 2 else { continue }
            r["\(parts[0]) \(parts[1])"] = rank
            rank += 1
        }
        guard rank > 1000 else { throw TokenizerError.unreadable("merges.txt") }
        ranks = r

        byteEncoder = CLIPTokenizer.bytesToUnicode()
        let pattern = "<\\|startoftext\\|>|<\\|endoftext\\|>|'s|'t|'re|'ve|'m|'ll|'d|[\\p{L}]+|[\\p{N}]|[^\\s\\p{L}\\p{N}]+"
        regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// Token ids of the text (no start/end tokens, no length limit).
    func tokens(_ text: String) -> [Int] {
        let cleaned = text.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        var tokens: [Int] = []
        let ns = cleaned as NSString
        let matches = regex.matches(in: cleaned, options: [], range: NSRange(location: 0, length: ns.length))
        for match in matches {
            let word = ns.substring(with: match.range)
            var mapped = ""
            for byte in Array(word.utf8) {
                if let ch = byteEncoder[byte] { mapped.append(ch) }
            }
            for piece in bpe(mapped) {
                if let id = vocab[piece] { tokens.append(id) }
            }
        }
        return tokens
    }

    func encode(_ text: String) -> Output {
        var tokens = self.tokens(text)
        let room = SD15.maxTokens - 2
        let truncated = tokens.count > room
        if truncated { tokens = Array(tokens.prefix(room)) }
        var ids: [Int32] = [Int32(SD15.bosToken)]
        ids.append(contentsOf: tokens.map { Int32($0) })
        ids.append(Int32(SD15.eosToken))
        while ids.count < SD15.maxTokens { ids.append(Int32(SD15.eosToken)) }
        return Output(ids: ids, truncated: truncated)
    }

    /// Byte-pair merges for one word; the last symbol gets the "</w>" end marker.
    private func bpe(_ token: String) -> [String] {
        if token.isEmpty { return [] }
        if let hit = cache[token] { return hit }
        var word: [String] = token.map { String($0) }
        word[word.count - 1] += "</w>"
        if word.count == 1 {
            cache[token] = word
            return word
        }
        while true {
            var bestRank = Int.max
            var bestIndex = -1
            for i in 0..<(word.count - 1) {
                if let r = ranks["\(word[i]) \(word[i + 1])"], r < bestRank {
                    bestRank = r
                    bestIndex = i
                }
            }
            if bestIndex < 0 { break }
            let first = word[bestIndex], second = word[bestIndex + 1]
            var merged: [String] = []
            var i = 0
            while i < word.count {
                if i < word.count - 1 && word[i] == first && word[i + 1] == second {
                    merged.append(first + second)
                    i += 2
                } else {
                    merged.append(word[i])
                    i += 1
                }
            }
            word = merged
            if word.count == 1 { break }
        }
        cache[token] = word
        return word
    }

    /// GPT-2/CLIP mapping of bytes to printable unicode characters.
    private static func bytesToUnicode() -> [UInt8: Character] {
        var bs: [Int] = Array(33...126) + Array(161...172) + Array(174...255)
        var cs = bs
        var n = 0
        for b in 0..<256 where !bs.contains(b) {
            bs.append(b)
            cs.append(256 + n)
            n += 1
        }
        var result: [UInt8: Character] = [:]
        for (b, c) in zip(bs, cs) {
            if let scalar = Unicode.Scalar(c) {
                result[UInt8(b)] = Character(scalar)
            }
        }
        return result
    }
}

enum TokenizerError: LocalizedError {
    case unreadable(String)
    case missing

    var errorDescription: String? {
        switch self {
        case .unreadable(let file):
            return "The tokenizer file \(file) couldn't be read."
        case .missing:
            return "The text tokenizer (vocab.json + merges.txt) is missing. Rebuild the app with the GitHub workflow, import a Core ML model (it contains them), or import vocab.json and merges.txt from openai/clip-vit-large-patch14 with Import File."
        }
    }
}

/// Finds the CLIP tokenizer files: built into the app, imported by the person,
/// or borrowed from an imported Core ML model (those include the same files).
enum TokenizerLocator {
    static var importedFolder: URL {
        let url = AppPaths.applicationSupport.appendingPathComponent("Tokenizer", isDirectory: true)
        AppPaths.ensureDirectory(url)
        return url
    }

    static func find() -> (vocab: URL, merges: URL)? {
        if let v = Bundle.main.url(forResource: "vocab", withExtension: "json"),
           let m = Bundle.main.url(forResource: "merges", withExtension: "txt") {
            return (v, m)
        }
        if let v = Bundle.main.url(forResource: "vocab", withExtension: "json", subdirectory: "Tokenizer"),
           let m = Bundle.main.url(forResource: "merges", withExtension: "txt", subdirectory: "Tokenizer") {
            return (v, m)
        }
        let fm = FileManager.default
        let iv = importedFolder.appendingPathComponent("vocab.json")
        let im = importedFolder.appendingPathComponent("merges.txt")
        if fm.fileExists(atPath: iv.path) && fm.fileExists(atPath: im.path) {
            return (iv, im)
        }
        // Any imported Core ML model folder.
        let models = (try? fm.contentsOfDirectory(at: AppPaths.modelsFolder, includingPropertiesForKeys: nil)) ?? []
        for folder in models {
            let base = ModelImporter.findCoreMLFolder(in: folder) ?? folder
            let v = base.appendingPathComponent("vocab.json")
            let m = base.appendingPathComponent("merges.txt")
            if fm.fileExists(atPath: v.path) && fm.fileExists(atPath: m.path) {
                return (v, m)
            }
        }
        return nil
    }
}

/// Counts prompt tokens for the composer (Core ML models are limited to 77).
@MainActor
final class TokenCounter {
    static let shared = TokenCounter()
    private var tokenizer: CLIPTokenizer?
    private var triedLoading = false
    private var cache: (String, Int)?

    /// Tokens including the start and end token, or nil if the tokenizer isn't available.
    func count(_ text: String) -> Int? {
        if let c = cache, c.0 == text { return c.1 }
        if tokenizer == nil && !triedLoading {
            triedLoading = true
            if let files = TokenizerLocator.find() {
                tokenizer = try? CLIPTokenizer(vocabURL: files.vocab, mergesURL: files.merges)
            }
        }
        guard let t = tokenizer else { return nil }
        let n = t.tokens(text).count + 2
        cache = (text, n)
        return n
    }
}
