import SwiftUI
import UIKit

/// One block of a Markdown answer.
enum MDKind {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullets([String])
    case numbered([(number: String, text: String)])
    case code(language: String, text: String)
    case table([[String]])
    case quote(String)
    case rule
}

struct MDBlock: Identifiable {
    let id: Int
    let kind: MDKind
}

/// A small Markdown reader for Assistant answers: headings, paragraphs, bullet and numbered
/// lists, tables, code blocks, quotes and rules. Inline bold / italic / code / links are
/// rendered by AttributedString. Works while the text is still streaming.
enum MarkdownParser {
    static func parse(_ text: String) -> [MDBlock] {
        let lines: [String] = text.components(separatedBy: "\n")
        var blocks: [MDBlock] = []
        var i = 0
        func add(_ k: MDKind) { blocks.append(MDBlock(id: blocks.count, kind: k)) }
        while i < lines.count {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                let language = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i])
                    i += 1
                }
                i += 1
                add(.code(language: language, text: code.joined(separator: "\n")))
                continue
            }
            if t.isEmpty { i += 1; continue }
            if t.hasPrefix("#") {
                let level = t.prefix(while: { $0 == "#" }).count
                let body = String(t.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                if level <= 6 && !body.isEmpty { add(.heading(level: level, text: body)); i += 1; continue }
            }
            if t == "---" || t == "***" || t == "___" { add(.rule); i += 1; continue }
            if t.hasPrefix("|") {
                var rows: [[String]] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    let row = MarkdownParser.cells(lines[i])
                    if !MarkdownParser.isSeparator(row) { rows.append(row) }
                    i += 1
                }
                if !rows.isEmpty { add(.table(rows)) }
                continue
            }
            if t.hasPrefix(">") {
                var parts: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    parts.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                add(.quote(parts.joined(separator: "\n")))
                continue
            }
            if MarkdownParser.bullet(t) != nil {
                var items: [String] = []
                while i < lines.count, let item = MarkdownParser.bullet(lines[i].trimmingCharacters(in: .whitespaces)) {
                    items.append(item)
                    i += 1
                }
                add(.bullets(items))
                continue
            }
            if MarkdownParser.numbered(t) != nil {
                var items: [(number: String, text: String)] = []
                while i < lines.count, let item = MarkdownParser.numbered(lines[i].trimmingCharacters(in: .whitespaces)) {
                    items.append(item)
                    i += 1
                }
                add(.numbered(items))
                continue
            }
            var para: [String] = [t]
            i += 1
            while i < lines.count {
                let n = lines[i].trimmingCharacters(in: .whitespaces)
                if n.isEmpty || n.hasPrefix("```") || n.hasPrefix("#") || n.hasPrefix("|") || n.hasPrefix(">")
                    || MarkdownParser.bullet(n) != nil || MarkdownParser.numbered(n) != nil { break }
                para.append(n)
                i += 1
            }
            add(.paragraph(para.joined(separator: "\n")))
        }
        return blocks
    }

    static func bullet(_ t: String) -> String? {
        for marker in ["- ", "* ", "• ", "+ "] where t.hasPrefix(marker) {
            return String(t.dropFirst(marker.count))
        }
        return nil
    }

    static func numbered(_ t: String) -> (number: String, text: String)? {
        let digits = t.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = t.dropFirst(digits.count)
        guard let mark = rest.first, mark == "." || mark == ")" else { return nil }
        let body = rest.dropFirst()
        guard body.first == " " else { return nil }
        return (String(digits) + ".", String(body).trimmingCharacters(in: .whitespaces))
    }

    static func cells(_ line: String) -> [String] {
        var parts: [String] = line.trimmingCharacters(in: .whitespaces).components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.first?.isEmpty == true { parts.removeFirst() }
        if parts.last?.isEmpty == true { parts.removeLast() }
        return parts
    }

    static func isSeparator(_ row: [String]) -> Bool {
        !row.isEmpty && row.allSatisfy { (c: String) -> Bool in
            !c.isEmpty && c.allSatisfy { $0 == "-" || $0 == ":" || $0 == " " }
        }
    }

    /// Right-to-left when the first letter is Arabic / Hebrew / Persian.
    static func isRTL(_ text: String) -> Bool {
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            let v = scalar.value
            return (0x0590...0x08FF).contains(v) || (0xFB1D...0xFEFF).contains(v)
        }
        return false
    }

    /// Bold, italic, inline code and links.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// A whole Assistant answer.
struct MarkdownView: View {
    let text: String

    var body: some View {
        let blocks: [MDBlock] = MarkdownParser.parse(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { (b: MDBlock) in
                MDBlockView(block: b)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(Theme.accent)
    }
}

struct MDBlockView: View {
    let block: MDBlock

    var body: some View {
        switch block.kind {
        case .heading(let level, let text):
            MDText(text: text, font: .system(size: level <= 1 ? 20 : (level == 2 ? 18 : 16), weight: .bold))
        case .paragraph(let text):
            MDText(text: text, font: .system(size: 15))
        case .bullets(let items):
            MDList(items: items.map { (text: String) -> (marker: String, text: String) in (marker: "•", text: text) })
        case .numbered(let items):
            MDList(items: items.map { (item: (number: String, text: String)) -> (marker: String, text: String) in
                (marker: item.number, text: item.text)
            })
        case .code(let language, let text):
            MDCodeBlock(language: language, code: text)
        case .table(let rows):
            MDTable(rows: rows)
        case .quote(let text):
            MDQuote(text: text)
        case .rule:
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }
}

/// Inline Markdown text, right-to-left for Arabic.
struct MDText: View {
    let text: String
    let font: Font
    var color: Color = Theme.textPrimary

    var body: some View {
        let rtl: Bool = MarkdownParser.isRTL(text)
        Text(MarkdownParser.inline(text))
            .font(font)
            .foregroundStyle(color)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
    }
}

struct MDList: View {
    let items: [(marker: String, text: String)]

    var body: some View {
        let rtl: Bool = MarkdownParser.isRTL(items.first?.text ?? "")
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { (pair: (offset: Int, element: (marker: String, text: String))) in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(pair.element.marker)
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                    Text(MarkdownParser.inline(pair.element.text))
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
    }
}

/// Code block: language label + Copy, scrolls sideways.
struct MDCodeBlock: View {
    let language: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                CopyIconButton(text: code, label: "Copy code")
                    .scaleEffect(0.85)
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 2)
            Rectangle().fill(Theme.border).frame(height: 0.5)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(12)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.45)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
        .environment(\.layoutDirection, .leftToRight)
    }
}

/// Table (first row = header), scrolls sideways.
struct MDTable: View {
    let rows: [[String]]

    var body: some View {
        let rtl: Bool = MarkdownParser.isRTL(rows.first?.joined(separator: " ") ?? "")
        let columns: Int = rows.map { $0.count }.max() ?? 0
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { (pair: (offset: Int, element: [String])) in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { (c: Int) in
                            MDTableCell(text: c < pair.element.count ? pair.element[c] : "", header: pair.offset == 0)
                        }
                    }
                    .background(pair.offset == 0 ? Color.white.opacity(0.08) : Color.clear)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
    }
}

struct MDTableCell: View {
    let text: String
    let header: Bool

    var body: some View {
        Text(MarkdownParser.inline(text))
            .font(.system(size: 13, weight: header ? .semibold : .regular))
            .foregroundStyle(Theme.textPrimary)
            .frame(minWidth: 60, maxWidth: 220, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 0.5) }
    }
}

struct MDQuote: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Capsule().fill(Theme.accentGradient).frame(width: 3)
            MDText(text: text, font: .system(size: 15), color: Theme.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// "Thought for 12s" (collapsed; tap to read the thinking in small grey text).
struct ThoughtRow: View {
    let thinking: String
    let seconds: Double?
    let live: Bool
    @State private var open = false

    private var title: String {
        if live { return "Thinking…" }
        guard let s = seconds else { return "Thought" }
        return "Thought for \(max(1, Int(s.rounded())))s"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(appSpring) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                        .font(.system(size: 12, weight: .semibold))
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Capsule().fill(Color.white.opacity(0.07)))
                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            if open {
                Text(thinking)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 4)
                    .transition(.opacity)
            }
        }
    }
}

/// Two follow-up questions under the last Assistant answer; tapping one sends it.
struct SuggestionChips: View {
    let suggestions: [String]
    let onTap: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(suggestions, id: \.self) { (s: String) in
                Button { onTap(s) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                        Text(s)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Capsule().fill(Color.white.opacity(0.07)))
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(PressableStyle())
                .environment(\.layoutDirection, MarkdownParser.isRTL(s) ? .rightToLeft : .leftToRight)
            }
        }
    }
}
