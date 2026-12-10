import AppKit

extension EditorController {
    /// `/board`: a marker and three columns (To do, Doing, Done) on lines of their own, with the
    /// first card ready to type into. Where the line's indentation is hidden (in a zoomed item,
    /// under an item) the board is indented with it, whole.
    func insertBoard(_ range: NSRange) {
        guard let tv = textView else { return }
        // On a list item's line: under the item, nested, a blank line after it (else the lines below,
        // the list's next items, would be read as more of its cards).
        if let place = tv.blockPlaceUnderItem(for: range) {
            tv.insertBlockUnderItem(Board.template, caret: nil, replacing: range, trailingBlank: true)
            tv.undoManager?.setActionName("Insert Board")
            let start = NSMaxRange(tv.contentLineRange(at: place.line.location)) + 1
            DispatchQueue.main.async { [weak tv] in
                tv?.focusBoard(at: start, line: Board.templateFirstCard)
            }
            return
        }
        let ns = tv.string as NSString
        let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
        // Something drawn before it on the line: the board starts on the next one.
        let before = !tv.startsDrawnLine(range.location)
        let afterEnd = NSMaxRange(range)
        // In a zoomed item, its last line ends the page as far as the board can tell.
        var limit = ns.length
        if let z = tv.listZoomStyle(), NSLocationInRange(range.location, z.range), NSMaxRange(z.range) < ns.length,
           NSMaxRange(z.range) > 0, ns.character(at: NSMaxRange(z.range) - 1) == 10 {
            limit = NSMaxRange(z.range) - 1
        }
        // A blank line under it (keeping any that's there): what's written below is then a
        // paragraph of its own, not more cards for the board (or, elsewhere, part of its last card).
        var breaks = 0
        while breaks < 2, afterEnd + breaks < limit, ns.character(at: afterEnd + breaks) == 10 { breaks += 1 }
        let board = tv.indentedTemplate((before ? "\n" : "") + Board.template, at: range.location, caret: 0).text
        let text = board + String(repeating: "\n", count: 2 - breaks)
        let start = before ? range.location + 1 : line.location
        let end = range.location + (board as NSString).length
        // The caret waits past the blank line, where writing goes on when the board is left.
        tv.replace(range, with: text, caret: min(end + 2, ns.length + (text as NSString).length - range.length))
        tv.undoManager?.setActionName("Insert Board")
        DispatchQueue.main.async { [weak tv] in
            tv?.focusBoard(at: start, line: Board.templateFirstCard)
        }
    }
}
