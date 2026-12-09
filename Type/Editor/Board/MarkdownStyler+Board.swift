import AppKit

extension NSAttributedString.Key {
    /// A board's marker line; the value is a `BoardSpec`. The board view is drawn over it.
    static let typeBoard = NSAttributedString.Key("TypeBoard")
}

/// Where a board's source is, and how much room its view takes.
final class BoardSpec: NSObject {
    /// The marker line through the list's last line (its newline left out).
    let range: NSRange
    /// The room reserved for the board view.
    let height: CGFloat
    /// Nested under a list item (in a list laid out left to right): how far in from the margin the
    /// item's text starts, where the board then does.
    let inset: CGFloat
    init(range: NSRange, height: CGFloat, inset: CGFloat = 0) { self.range = range; self.height = height; self.inset = inset }
    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? BoardSpec else { return false }
        return o.range == range && o.height == height && o.inset == inset
    }
    override var hash: Int { range.location ^ Int(height) }
}

extension MarkdownStyler {
    /// Space above and below the board view, inside the room its marker line reserves.
    static let boardGap: CGFloat = 10

    /// `range` grown to cover every board it touches: a board is always restyled whole.
    func expandedOverBoards(_ range: NSRange, boards: [NSRange], in ns: NSString) -> NSRange {
        var range = range
        let probe = NSRange(location: max(0, range.location - 1), length: range.length + 2)
        for b in boards where NSIntersectionRange(ns.lineRange(for: b), probe).length > 0 || NSLocationInRange(range.location, b) {
            range = NSUnionRange(range, ns.paragraphRange(for: b))
        }
        return range
    }

    /// The marker line keeps the board's room (its text hidden, the caret stepping over it like an
    /// image); the list lines below it take none. The text itself is never touched.
    func styleBoards(_ s: NSTextStorage, ns: NSString, range: NSRange, boards: [NSRange]) {
        for (ordinal, block) in boards.enumerated() where NSIntersectionRange(block, range).length > 0 {
            let markerLine = ns.lineRange(for: NSRange(location: block.location, length: 0))
            let marker = NSRange(location: markerLine.location, length: markerLine.length - 1)
            let source = ns.substring(with: block)
            let height = boardHeightProvider?(ordinal, source) ?? 240
            for key: NSAttributedString.Key in [.backgroundColor, .underlineStyle, .strikethroughStyle, .link] {
                s.removeAttribute(key, range: markerLine)
            }
            s.removeAttribute(.typeComment, range: markerLine)
            // Nested under an item of a list laid out left to right (as its line runs, the list's), the
            // board starts at the item's text. The board itself is laid out left to right, so in a list
            // laid out right to left it keeps to the margin.
            let runs = (s.attribute(.paragraphStyle, at: markerLine.location, effectiveRange: nil) as? NSParagraphStyle)?.baseWritingDirection
            let rightToLeft = config.direction == .rightToLeft || runs == .rightToLeft
            let inset = rightToLeft ? 0 : nestedCodeIndent(s, ns: ns, block: block)?.indent ?? 0
            s.addAttributes([.typeHidden: true, .foregroundColor: NSColor.clear,
                             .typeAtomic: AtomicKind.board.rawValue,
                             .typeBoard: BoardSpec(range: block, height: height, inset: inset)], range: marker)
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = height + 2 * Self.boardGap
            p.maximumLineHeight = height + 2 * Self.boardGap
            p.paragraphSpacing = config.paragraphSpacing ? config.fontSize * 0.5 : 0
            p.baseWritingDirection = config.direction.nsDirection
            s.addAttribute(.paragraphStyle, value: p, range: markerLine)
            let listStart = NSMaxRange(markerLine)
            let listEnd = min(ns.length, NSMaxRange(block) + 1)
            if listEnd > listStart {
                let list = NSRange(location: listStart, length: listEnd - listStart)
                s.addAttribute(.typeCollapsed, value: true, range: list)
                // Fills and lines would still draw a 1-point stub under the hidden glyphs.
                for key: NSAttributedString.Key in [.backgroundColor, .underlineStyle, .strikethroughStyle, .link] {
                    s.removeAttribute(key, range: list)
                }
            }
        }
    }
}
