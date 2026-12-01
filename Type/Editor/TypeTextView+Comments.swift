import AppKit

/// Comments (`<!-- … -->`, Format ▸ Insert Comment) are notes on one line: Return leaves one for a
/// new line below it, and Backspace at its start (or in an empty one) takes the comment off rather
/// than breaking its marks one character at a time.
extension TypeTextView {
    private static let oneLineComment = try! NSRegularExpression(pattern: #"(?<!\\)<!--.*?-->"#)

    /// The comment on one line whose text (between `<!--` and `-->`) holds `location`.
    func comment(holding location: Int) -> NSRange? {
        let ns = string as NSString
        guard location <= ns.length, !isInsideCode(at: location) else { return nil }
        let line = contentLineRange(at: min(location, ns.length))
        for m in Self.oneLineComment.matches(in: string, range: line)
        where m.range.location + 4 <= location && location <= NSMaxRange(m.range) - 3 {
            return m.range
        }
        return nil
    }

    /// The comment's text without its marks or the space just inside them.
    func commentText(_ comment: NSRange) -> NSRange {
        let ns = string as NSString
        var inner = NSRange(location: comment.location + 4, length: comment.length - 7)
        if inner.length > 0, ns.character(at: inner.location) == 32 { inner.location += 1; inner.length -= 1 }
        if inner.length > 0, ns.character(at: NSMaxRange(inner) - 1) == 32 { inner.length -= 1 }
        return inner
    }

    /// Return in a comment starts a line below it; in an empty comment it takes the comment away.
    func newlineInComment() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0, let c = comment(holding: sel.location) else { return false }
        if commentText(c).length == 0 {
            replace(c, with: "", caret: c.location)
        } else {
            replace(NSRange(location: NSMaxRange(c), length: 0), with: "\n", caret: NSMaxRange(c) + 1)
        }
        return true
    }

    /// Backspace at the start of a comment's text takes the comment off (keeping the text);
    /// in an empty comment it takes the comment away.
    func backspaceInComment(at location: Int) -> Bool {
        guard let c = comment(holding: location) else { return false }
        let text = commentText(c)
        if text.length == 0 {
            replace(c, with: "", caret: c.location)
            return true
        }
        guard location <= text.location else { return false }
        uncomment(c, selection: NSRange(location: location, length: 0))
        return true
    }

    /// Takes the marks off `comment`, keeping its text and `selection` (moved with the text).
    func uncomment(_ comment: NSRange, selection: NSRange) {
        let ns = string as NSString
        let text = commentText(comment)
        func moved(_ i: Int) -> Int { comment.location + min(max(0, i - text.location), text.length) }
        let start = moved(selection.location), end = moved(NSMaxRange(selection))
        replace(comment, with: ns.substring(with: text), caret: selection.length == 0 ? start : nil,
                select: selection.length == 0 ? nil : NSRange(location: start, length: end - start))
    }
}
