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
        // A line break after it, unless one follows already: at the end of the page that leaves
        // an empty line under the board, where writing goes on.
        let after = afterEnd >= ns.length || ns.character(at: afterEnd) != 10
        let text = (before ? "\n" : "") + Board.template + (after ? "\n" : "")
        let start = range.location + (before ? 1 : 0)
        let end = start + (Board.template as NSString).length
        tv.replace(range, with: text, caret: min(end + 1, (tv.string as NSString).length + (text as NSString).length - range.length))
        tv.undoManager?.setActionName("Insert Board")
        DispatchQueue.main.async { [weak tv] in
            tv?.focusBoard(at: start, line: Board.templateFirstCard)
        }
    }
}
