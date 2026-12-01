import Foundation

/// Boards in HTML and PDF: the columns side by side, wrapping onto more rows when a printed page
/// is too narrow. Word and RTF keep them as the list they are (the marker, a comment, is dropped).
extension MarkdownHTML {
    /// Stands in for a board while the rest of the page is rendered.
    private static func placeholder(_ n: Int) -> String { "\u{1}board\(n)\u{1}" }

    /// `markdown` with each board swapped for a placeholder line, and the boards' HTML by placeholder.
    static func extractBoards(_ markdown: String) -> (String, [String: String]) {
        let ns = markdown as NSString
        let blocks = BoardScanner.blocks(in: markdown)
        guard !blocks.isEmpty else { return (markdown, [:]) }
        var out = ""
        var html: [String: String] = [:]
        var cursor = 0
        for (n, block) in blocks.enumerated() {
            guard let board = Board(source: ns.substring(with: block)) else { continue }
            out += ns.substring(with: NSRange(location: cursor, length: block.location - cursor))
            // Blank lines around it, so it never joins a paragraph or list next to it.
            out += "\n" + placeholder(n) + "\n"
            html[placeholder(n)] = boardHTML(board)
            cursor = NSMaxRange(block)
        }
        out += ns.substring(from: cursor)
        return (out, html)
    }

    /// Puts each board's HTML where its placeholder paragraph was rendered.
    static func insertBoards(_ html: String, _ boards: [String: String]) -> String {
        var html = html
        for (key, board) in boards { html = html.replacingOccurrences(of: "<p>\(key)</p>", with: board) }
        return html
    }

    static func boardHTML(_ board: Board) -> String {
        var html = "<div class=\"board\">\n"
        for column in board.columns {
            html += "<section class=\"board-column\"><h4>\(inline(column.title.text))"
            html += " <span class=\"board-count\">\(column.cards.count)</span></h4>\n"
            for card in column.cards {
                let done = card.item.checked == true
                html += "<div class=\"board-card\(done ? " done" : "")\">"
                if let checked = card.item.checked {
                    html += "<input type=\"checkbox\" disabled\(checked ? " checked" : "")> "
                }
                html += inline(card.item.text)
                if !card.details.isEmpty {
                    let lines = card.details.flatMap { d in (d.line..<d.textEnd).map { board.lines[$0] } }
                    html += "\n" + render(dedented(lines))
                }
                html += "</div>\n"
            }
            html += "</section>\n"
        }
        return html + "</div>\n"
    }

    /// The lines with the indentation they all share taken off.
    private static func dedented(_ lines: [String]) -> String {
        let shared = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.prefix { $0 == " " || $0 == "\t" } }
            .min { $0.count < $1.count } ?? ""
        return lines.map { $0.hasPrefix(shared) ? String($0.dropFirst(shared.count)) : $0 }.joined(separator: "\n")
    }

    /// Styles for boards, shared by the browser and paged renderings.
    static let boardCSS = """
    .board { display: flex; flex-wrap: wrap; align-items: flex-start; margin: 0.4em 0 1.2em; }
    .board-column { flex: 1 1 12rem; min-width: 11rem; max-width: 18rem; box-sizing: border-box; padding: 0 0.75em;
                    border-left: 1px solid rgba(128, 128, 128, 0.22); margin-bottom: 0.8em; }
    .board-column:first-child { border-left: none; padding-left: 0; }
    .board-column h4 { font-size: 1em; margin: 0.1em 0 0.6em; }
    .board-count { color: #8e8e93; font-weight: 500; font-size: 0.78em; margin-left: 0.3em; }
    .board-card { border: 1px solid rgba(128, 128, 128, 0.28); border-radius: 8px; padding: 0.5em 0.7em; margin: 0 0 0.5em;
                  font-size: 0.92em; line-height: 1.45; break-inside: avoid; page-break-inside: avoid; }
    .board-card.done { color: #8e8e93; text-decoration: line-through; }
    .board-card input, .board-card .box { margin: 0 0.4em 0 0; vertical-align: -0.1em; }
    .board-card ul, .board-card ol { margin: 0.35em 0 0; font-size: 0.9em; padding-left: 1.1em; }
    .board-card li.task { margin-left: -1.1em; }
    """
}
