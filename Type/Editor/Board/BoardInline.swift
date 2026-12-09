import AppKit
import SwiftUI

/// Card text drawn with its inline Markdown: bold, italic, `code`, links, ==highlight== and
/// ~~strikethrough~~. The syntax itself is never shown.
enum BoardInline {
    private static let highlight = try! NSRegularExpression(pattern: #"==(?=\S)(.+?)(?<=\S)=="#)

    static func attributed(_ source: String, font: NSFont, style: BoardStyle, muted: Bool = false) -> AttributedString {
        let ink = muted ? style.palette.muted : style.palette.ink
        let ns = source as NSString
        var out = AttributedString()
        var cursor = 0
        for m in highlight.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            out += segment(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), font: font, ink: ink, style: style)
            var marked = segment(ns.substring(with: m.range(at: 1)), font: font, ink: ink, style: style)
            marked.backgroundColor = Color(nsColor: style.palette.highlight)
            out += marked
            cursor = NSMaxRange(m.range)
        }
        out += segment(ns.substring(from: cursor), font: font, ink: ink, style: style)
        if muted { out.strikethroughStyle = .single }
        return out
    }

    /// The first link in a card's text, if it has one.
    static func firstLink(in source: String) -> URL? {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard let s = try? AttributedString(markdown: source, options: options) else { return nil }
        return s.runs.lazy.compactMap(\.link).first
    }

    /// One run of text without highlights, through Foundation's inline Markdown.
    private static func segment(_ text: String, font: NSFont, ink: NSColor, style: BoardStyle) -> AttributedString {
        guard !text.isEmpty else { return AttributedString() }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        var s = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in s.runs {
            let intent = run.inlinePresentationIntent ?? []
            var f = FontResolver.convert(font, bold: intent.contains(.stronglyEmphasized), italic: intent.contains(.emphasized))
            if intent.contains(.code) {
                f = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.9, weight: .regular)
                s[run.range].backgroundColor = Color(nsColor: style.palette.code)
            }
            s[run.range].font = Font(f)
            s[run.range].foregroundColor = Color(nsColor: run.link != nil ? style.palette.accent : ink)
            if intent.contains(.strikethrough) { s[run.range].strikethroughStyle = .single }
        }
        return s
    }
}
