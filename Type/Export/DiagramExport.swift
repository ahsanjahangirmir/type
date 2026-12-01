import AppKit

/// Mermaid diagrams in exports. The page's ```mermaid code blocks become pictures:
///
/// - Web pages: inline SVG, in Light and Dark (the reader's appearance picks one).
/// - PDF and print: inline SVG for white paper (vector, selectable text).
/// - Word and RTF: a sharp PNG.
/// - Markdown and plain text keep the code as it is (they never come here).
///
/// Diagrams are drawn before the HTML is built; one that can't be drawn stays as its code.
@MainActor
enum DiagramExport {
    /// What turns a document's HTML into one with diagrams (identity when the page has none).
    static func drawing(_ markdown: String, target: Exporter.HTMLTarget, theme: PaperTheme = AppSettings.shared.theme,
                        fontChoice: FontChoice, customFamily: String) async -> (String) -> String {
        let codes = mermaidCodes(in: markdown)
        guard !codes.isEmpty else { return { $0 } }
        let light = DiagramStyle.print(theme: theme, fontChoice: fontChoice, customFamily: customFamily)
        let dark = DiagramStyle.print(theme: theme, fontChoice: fontChoice, customFamily: customFamily, dark: true)
        var lights: [String: RenderedDiagram] = [:], darks: [String: RenderedDiagram] = [:]
        for code in codes {
            let key = DiagramRenderer.normalized(code)
            lights[key] = await DiagramRenderer.shared.render(code, style: light).diagram
            if target == .screen { darks[key] = await DiagramRenderer.shared.render(code, style: dark).diagram }
        }
        return { html in
            let replaced = replaceMermaidBlocks(in: html) { code in
                let key = DiagramRenderer.normalized(code)
                guard let d = lights[key] else { return nil }
                switch target {
                case .screen:
                    let dark = darks[key].map { "<div class=\"dark\">\($0.svg)</div>" } ?? ""
                    return "<figure class=\"diagram\(dark.isEmpty ? "" : " themed")\"><div class=\"light\">\(d.svg)</div>\(dark)</figure>"
                case .paged:
                    return "<figure class=\"diagram\">\(d.svg)</figure>"
                case .richText:
                    guard let png = d.png(scale: 3, background: .white) else { return nil }
                    // Word pages are about 6.5 in wide; keep the diagram inside them.
                    let s = DiagramStyle.fitted(d.size, width: 460)
                    return "<p class=\"diagram\"><img src=\"data:image/png;base64,\(png.base64EncodedString())\" width=\"\(Int(s.width))\" height=\"\(Int(s.height))\" alt=\"Diagram\"></p>"
                }
            }
            return replaced.replacingOccurrences(of: "</style>", with: css(target) + "</style>", options: [], range: replaced.range(of: "</style>"))
        }
    }

    /// The code of every closed ```mermaid block, in order.
    static func mermaidCodes(in markdown: String) -> [String] {
        guard markdown.range(of: "mermaid", options: .caseInsensitive) != nil else { return [] }
        let ns = markdown as NSString
        return MarkdownStyler.scanBlocks(ns).code.compactMap { MarkdownStyler.mermaidCode(in: $0, of: ns) }
    }

    private static let block = try! NSRegularExpression(pattern: #"<pre><code class="language-mermaid">([\s\S]*?)</code></pre>"#, options: [.caseInsensitive])

    /// Replaces each rendered mermaid code block with `make(code)`, keeping the ones it returns nil for.
    static func replaceMermaidBlocks(in html: String, _ make: (String) -> String?) -> String {
        let ns = html as NSString
        var out = "", last = 0
        for m in block.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let code = unescape(ns.substring(with: m.range(at: 1)))
            out += make(code) ?? ns.substring(with: m.range)
            last = NSMaxRange(m.range)
        }
        return out + ns.substring(from: last)
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func css(_ target: Exporter.HTMLTarget) -> String {
        switch target {
        case .screen:
            return """
            figure.diagram { margin: 1.6em 0; text-align: center; }
            figure.diagram svg { max-width: 100%; height: auto; }
            figure.diagram.themed .dark { display: none; }
            @media (prefers-color-scheme: dark) { figure.diagram.themed .light { display: none; } figure.diagram.themed .dark { display: block; } }

            """
        case .paged:
            return """
            figure.diagram { margin: 1.2em 0; text-align: center; break-inside: avoid; page-break-inside: avoid; }
            figure.diagram svg { max-width: 100%; max-height: 90vh; height: auto; }

            """
        case .richText:
            return "p.diagram { text-align: center; }\n"
        }
    }
}

extension DiagramStyle {
    /// `size` scaled down to fit `width` (never up).
    static func fitted(_ size: CGSize, width: CGFloat) -> CGSize {
        let scale = min(1, width / max(size.width, 1))
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}
