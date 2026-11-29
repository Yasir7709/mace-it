import Foundation

/// Civitai / AUTOMATIC1111 prompt syntax:
///   (word:1.2)  weight 1.2      (word)  ×1.1      ((word))  ×1.21
///   [word]      ×0.9            \( \)  literal brackets
///   BREAK       start a new 75-token chunk
struct WeightedSegment: Equatable {
    var text: String
    var weight: Float
    var isBreak: Bool = false
}

enum PromptParser {
    static let up: Float = 1.1
    static let down: Float = 0.9

    static func parse(_ prompt: String) -> [WeightedSegment] {
        var result: [WeightedSegment] = []
        var roundStack: [(start: Int, isRound: Bool)] = []
        var buffer = ""
        let chars = Array(prompt)
        var i = 0

        func flush() {
            if !buffer.isEmpty {
                result.append(WeightedSegment(text: buffer, weight: 1))
                buffer = ""
            }
        }
        func multiply(from start: Int, by factor: Float) {
            guard start < result.count else { return }
            for k in start..<result.count where !result[k].isBreak { result[k].weight *= factor }
        }

        while i < chars.count {
            let ch = chars[i]
            if ch == "\\", i + 1 < chars.count {
                buffer.append(chars[i + 1])
                i += 2
                continue
            }
            switch ch {
            case "(":
                flush()
                roundStack.append((result.count, true))
            case "[":
                flush()
                roundStack.append((result.count, false))
            case ":":
                // "(text:1.2)" → explicit weight for the open round bracket.
                if let top = roundStack.last, top.isRound {
                    var j = i + 1
                    var number = ""
                    while j < chars.count, chars[j] == " " || chars[j] == "." || chars[j] == "-" || chars[j] == "+" || chars[j].isNumber {
                        if chars[j] != " " { number.append(chars[j]) }
                        j += 1
                    }
                    if j < chars.count, chars[j] == ")", let w = Float(number) {
                        flush()
                        roundStack.removeLast()
                        multiply(from: top.start, by: w)
                        i = j + 1
                        continue
                    }
                }
                buffer.append(ch)
            case ")":
                if let top = roundStack.last, top.isRound {
                    flush()
                    roundStack.removeLast()
                    multiply(from: top.start, by: up)
                } else {
                    buffer.append(ch)
                }
            case "]":
                if let top = roundStack.last, !top.isRound {
                    flush()
                    roundStack.removeLast()
                    multiply(from: top.start, by: down)
                } else {
                    buffer.append(ch)
                }
            default:
                buffer.append(ch)
            }
            i += 1
        }
        flush()
        // Unclosed brackets still apply (like AUTOMATIC1111).
        for open in roundStack.reversed() {
            multiply(from: open.start, by: open.isRound ? up : down)
        }

        // Split out BREAK keywords.
        var final: [WeightedSegment] = []
        for seg in result {
            let parts = seg.text.components(separatedBy: "BREAK")
            for (n, part) in parts.enumerated() {
                if n > 0 { final.append(WeightedSegment(text: "", weight: 1, isBreak: true)) }
                if !part.trimmingCharacters(in: .whitespaces).isEmpty {
                    final.append(WeightedSegment(text: part, weight: seg.weight))
                }
            }
        }
        return final
    }
}

/// Splits a weighted prompt into 77-token chunks: [start, up to 75 tokens, end, padding].
struct PromptChunks {
    var ids: [[Int32]]
    var weights: [[Float]]
    var hasWeights: Bool { weights.contains { $0.contains { abs($0 - 1) > 0.001 } } }

    static func make(_ prompt: String, tokenizer: CLIPTokenizer) -> PromptChunks {
        let room = SD15.maxTokens - 2
        var chunks: [[(Int, Float)]] = [[]]
        for seg in PromptParser.parse(prompt) {
            if seg.isBreak {
                if !(chunks.last?.isEmpty ?? true) { chunks.append([]) }
                continue
            }
            for token in tokenizer.tokens(seg.text) {
                if chunks[chunks.count - 1].count >= room { chunks.append([]) }
                chunks[chunks.count - 1].append((token, seg.weight))
            }
        }
        var ids: [[Int32]] = []
        var weights: [[Float]] = []
        for chunk in chunks {
            var i: [Int32] = [Int32(SD15.bosToken)]
            var w: [Float] = [1]
            for (t, wt) in chunk {
                i.append(Int32(t))
                w.append(wt)
            }
            i.append(Int32(SD15.eosToken))
            w.append(1)
            while i.count < SD15.maxTokens {
                i.append(Int32(SD15.eosToken))
                w.append(1)
            }
            ids.append(i)
            weights.append(w)
        }
        return PromptChunks(ids: ids, weights: weights)
    }

    /// An empty chunk ([start, end, padding]).
    static var emptyChunk: ([Int32], [Float]) {
        var i: [Int32] = [Int32(SD15.bosToken), Int32(SD15.eosToken)]
        while i.count < SD15.maxTokens { i.append(Int32(SD15.eosToken)) }
        return (i, [Float](repeating: 1, count: SD15.maxTokens))
    }

    /// Adds empty chunks until there are `count` chunks.
    mutating func pad(to count: Int) {
        while ids.count < count {
            let e = PromptChunks.emptyChunk
            ids.append(e.0)
            weights.append(e.1)
        }
    }
}
