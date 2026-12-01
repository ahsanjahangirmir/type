import AppKit

extension EditorController {
    /// `/board`: a marker and three columns (To do, Doing, Done) on lines of their own, with the
    /// first card ready to type into.
    func insertBoard(_ range: NSRange) {
        guard let tv = textView else { return }
        let ns = tv.string as NSString
        let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
        let before = range.location > line.location
        let afterEnd = NSMaxRange(range)
        // A blank line under it (keeping any that's there): what's written below is then a
        // paragraph of its own, not more cards for the board (or, elsewhere, part of its last card).
        var breaks = 0
        while breaks < 2, afterEnd + breaks < ns.length, ns.character(at: afterEnd + breaks) == 10 { breaks += 1 }
        let text = (before ? "\n" : "") + Board.template + String(repeating: "\n", count: 2 - breaks)
        let start = range.location + (before ? 1 : 0)
        let end = start + (Board.template as NSString).length
        // The caret waits past the blank line, where writing goes on when the board is left.
        tv.replace(range, with: text, caret: min(end + 2, (tv.string as NSString).length + (text as NSString).length - range.length))
        tv.undoManager?.setActionName("Insert Board")
        DispatchQueue.main.async { [weak tv] in
            tv?.focusBoard(at: start, line: Board.templateFirstCard)
        }
    }
}
