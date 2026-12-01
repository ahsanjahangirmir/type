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

    /// Return in a comment starts a line below it (the caret goes to the end of the line and Return
    /// carries on as there, so a list or quote continues); in an empty comment it takes the comment away.
    func newlineInComment() -> Bool {
        let sel = selectedRange()
        guard sel.length == 0, let c = comment(holding: sel.location) else { return false }
        if commentText(c).length == 0 {
            replace(c, with: "", caret: c.location)
            return true
        }
        setSelectedRange(NSRange(location: NSMaxRange(contentLineRange(at: c.location)), length: 0))
        return false
    }

    /// The one-line comments `range` touches, for Insert Comment to take off rather than nest.
    func comments(touching range: NSRange) -> [NSRange] {
        let ns = string as NSString
        guard NSMaxRange(range) <= ns.length else { return [] }
        let lines = ns.lineRange(for: range)
        return Self.oneLineComment.matches(in: string, range: lines).map(\.range).filter { c in
            // A caret only counts inside the marks: just before or after them, a new comment goes in.
            !isInsideCode(at: c.location) && (range.length == 0
                ? range.location > c.location && range.location < NSMaxRange(c)
                : NSIntersectionRange(range, c).length > 0)
        }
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
    func uncomment(_ comment: NSRange, selection: NSRange) { uncomment([comment], selection: selection) }

    /// Takes the marks off each of `comments` in one edit, keeping their text and `selection`
    /// (moved with the text; an end in a comment's marks lands at the edge of its text).
    func uncomment(_ comments: [NSRange], selection: NSRange) {
        let sorted = comments.sorted { $0.location < $1.location }
        guard let first = sorted.first, let last = sorted.last else { return }
        let ns = string as NSString
        func moved(_ p: Int) -> Int {
            var removed = 0
            for c in sorted {
                let text = commentText(c)
                if p >= NSMaxRange(c) { removed += c.length - text.length; continue }
                if p > c.location { return c.location - removed + min(max(0, p - text.location), text.length) }
                break
            }
            return p - removed
        }
        let span = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        var out = "", cursor = span.location
        for c in sorted {
            out += ns.substring(with: NSRange(location: cursor, length: c.location - cursor))
            out += ns.substring(with: commentText(c))
            cursor = NSMaxRange(c)
        }
        let start = moved(selection.location), end = moved(NSMaxRange(selection))
        replace(span, with: out, caret: selection.length == 0 ? start : nil,
                select: selection.length == 0 ? nil : NSRange(location: start, length: end - start))
    }
}
