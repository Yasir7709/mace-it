import SwiftUI
import UIKit

/// Text you can select like in Notes or Safari: long-press or double-tap a word, drag the
/// handles, then the standard iOS menu (Copy, Look Up, Translate, Share). A non-editable
/// UITextView that is exactly as tall as its text (no inner scrolling) and as wide as it
/// needs (up to the space offered).
struct SelectableText: UIViewRepresentable {
    let attributed: NSAttributedString

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.dataDetectorTypes = [.link]
        tv.adjustsFontForContentSizeCategory = false
        tv.tintColor = UIColor(Theme.accent)
        tv.linkTextAttributes = [.foregroundColor: UIColor(Theme.accent), .underlineStyle: NSUnderlineStyle.single.rawValue]
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultHigh, for: .vertical)
        tv.attributedText = attributed
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        if !(tv.attributedText?.isEqual(to: attributed) ?? false) {
            tv.attributedText = attributed
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let maxWidth: CGFloat = proposal.width.map { (w: CGFloat) -> CGFloat in w.isFinite && w > 0 ? w : 320 } ?? 320
        let rect = attributed.boundingRect(with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                                           options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return CGSize(width: min(maxWidth, ceil(rect.width) + 1), height: ceil(rect.height) + 1)
    }
}

/// Builds the attributed strings shown by SelectableText (inline Markdown: bold, italic,
/// code, links; right-to-left for Arabic).
enum RichText {
    static func paragraphStyle(rtl: Bool, indent: CGFloat = 0) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
        p.alignment = rtl ? .right : .left
        p.lineSpacing = 2
        if indent > 0 {
            p.headIndent = indent
            p.firstLineHeadIndent = 0
            p.tabStops = [NSTextTab(textAlignment: rtl ? .right : .left, location: indent)]
        }
        return p
    }

    /// Inline Markdown → attributed text in the given size and colour.
    static func inline(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular, color: Color,
                       rtl: Bool? = nil, indent: CGFloat = 0) -> NSAttributedString {
        let isRTL: Bool = rtl ?? MarkdownParser.isRTL(text)
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        let out = NSMutableAttributedString()
        let parsed: AttributedString = MarkdownParser.inline(text)
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var font = base
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    font = UIFont.monospacedSystemFont(ofSize: size - 1, weight: .regular)
                } else {
                    var traits: UIFontDescriptor.SymbolicTraits = []
                    if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                    if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                    if !traits.isEmpty, let d = base.fontDescriptor.withSymbolicTraits(traits) {
                        font = UIFont(descriptor: d, size: size)
                    }
                }
            }
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor(color),
                .paragraphStyle: paragraphStyle(rtl: isRTL, indent: indent)
            ]
            if let url = run.link { attrs[.link] = url }
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }

    /// "•  item" lines (or "1.  item"), with a hanging indent.
    static func list(_ items: [(marker: String, text: String)], size: CGFloat, color: Color) -> NSAttributedString {
        let rtl: Bool = MarkdownParser.isRTL(items.first?.text ?? "")
        let out = NSMutableAttributedString()
        for (i, item) in items.enumerated() {
            let marker = NSAttributedString(string: item.marker + "\t", attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
                .foregroundColor: UIColor(Theme.textSecondary),
                .paragraphStyle: paragraphStyle(rtl: rtl, indent: 22)
            ])
            out.append(marker)
            out.append(inline(item.text, size: size, color: color, rtl: rtl, indent: 22))
            if i < items.count - 1 {
                out.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraphStyle(rtl: rtl, indent: 22)]))
            }
        }
        return out
    }

    /// Plain chat text (bubbles): no Markdown, right-to-left for Arabic.
    static func plain(_ text: String, size: CGFloat, color: Color) -> NSAttributedString {
        let rtl: Bool = MarkdownParser.isRTL(text)
        return NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: size),
            .foregroundColor: UIColor(color),
            .paragraphStyle: paragraphStyle(rtl: rtl)
        ])
    }
}
