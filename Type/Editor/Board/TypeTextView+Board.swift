import AppKit

/// Boards in the text view: each is drawn by a `BoardBlockView` over its marker line, which keeps
/// the room the board needs while the list below it takes none. For the caret the board is one
/// object, like an image: it steps over it, Backspace after it selects it, and a second deletes it.
extension TypeTextView {
    // MARK: Layout

    /// Places a view over every board (called with the image layout, after the text is laid out).
    func layoutBoardViews() {
        guard let storage = textStorage, let lm = layoutManager else { return }
        if boardRunsStale {
            boardRunsStale = false
            var specs: [BoardSpec] = []
            let ns = storage.string as NSString
            storage.enumerateAttribute(.typeBoard, in: NSRange(location: 0, length: storage.length)) { value, run, _ in
                guard let spec = value as? BoardSpec else { return }
                // The spec holds where the board was when it was styled; an edit above it since (one
                // that didn't restyle it) moved it along with its marker line, which starts the run.
                let range = NSRange(location: run.location, length: spec.range.length)
                guard NSMaxRange(range) <= ns.length,
                      BoardScanner.isMarker(ns.substring(with: ns.lineRange(for: NSRange(location: range.location, length: 0))).trimmingCharacters(in: .newlines)) else { return }
                specs.append(range == spec.range ? spec : BoardSpec(range: range, height: spec.height, inset: spec.inset))
            }
            let old = boardSpecs.map(\.range)
            boardSpecs = specs
            // A board's hidden list keeps no spelling marks; a list that stopped being a board gets them back.
            for spec in specs { refreshSpellingMarks(in: spec.range, recheckShown: false) }
            if specs.count < old.count {
                for r in old where !specs.contains(where: { $0.range == r }) { refreshSpellingMarks(in: r, recheckShown: true) }
            }
        }
        let ns = string as NSString
        let specs = boardSpecs.filter { NSMaxRange($0.range) <= ns.length }
        while boardViews.count < specs.count {
            let v = BoardBlockView(textView: self)
            addSubview(v, positioned: .below, relativeTo: caretOverlay)
            boardViews.append(v)
        }
        while boardViews.count > specs.count { boardViews.removeLast().removeFromSuperview() }
        for (i, spec) in specs.enumerated() {
            let left = textContainerOrigin.x + spec.inset - BoardMetrics.columnInset
            let view = boardViews[i]
            view.update(source: ns.substring(with: spec.range), range: spec.range, ordinal: i, config: config)
            let g = lm.glyphIndexForCharacter(at: spec.range.location)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let frame = NSRect(x: left.rounded(), y: (textContainerOrigin.y + frag.minY + MarkdownStyler.boardGap).rounded(),
                               width: max(BoardMetrics.columnWidth, bounds.width - BoardMetrics.railClearance - left).rounded(),
                               height: reservedBoardHeight(at: spec.range.location) ?? spec.height)
            if view.frame != frame { view.frame = frame }
            let collapsed = isCollapsed(spec.range.location)
            if view.isHidden != collapsed { view.isHidden = collapsed }
        }
        updateBoardSelection()
    }

    /// Each board's collapsed columns and folded cards, in page order.
    var boardMemory: [BoardMemory] { boardViews.map(\.controller.memory) }

    /// Shows the page's boards with the columns and cards collapsed that were when it was last open.
    func restoreBoards(_ memory: [BoardMemory]) {
        guard memory.contains(where: { !$0.isEmpty }) else { return }
        layoutBoardViews()
        for (view, m) in zip(boardViews, memory) { view.controller.restore(m) }
    }

    /// Another page is coming: its boards start fresh, so nothing collapsed or measured on this
    /// page carries over to a board that happens to look alike.
    func resetBoards() {
        boardHeightAnimations.values.forEach { $0.invalidate() }
        boardHeightAnimations = [:]
        boardHeights = [:]
        boardViews.forEach { $0.removeFromSuperview() }
        boardViews = []
        boardSpecs = []
        boardRunsStale = true
    }

    /// The room the marker line at `location` keeps for its board right now.
    private func reservedBoardHeight(at location: Int) -> CGFloat? {
        guard let p = textStorage?.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle,
              p.minimumLineHeight > 0 else { return nil }
        return p.minimumLineHeight - 2 * MarkdownStyler.boardGap
    }

    /// What the styler reserves for a board: what it last asked for, or an estimate from its source.
    func boardReservedHeight(ordinal: Int, source: String) -> CGFloat {
        if let h = boardHeights[ordinal] { return h }
        let visible = enclosingScrollView?.contentView.bounds.height ?? 800
        guard let board = Board(source: source) else { return 200 }
        return BoardMetrics.estimatedHeight(of: board, config: config, visible: visible)
    }

    /// A board measured its content: it gets that room, the text below gliding to make way.
    func boardView(_ view: BoardBlockView, wantsHeight height: CGFloat) {
        guard let i = boardViews.firstIndex(of: view), i < boardSpecs.count else { return }
        let location = boardSpecs[i].range.location
        guard let storage = textStorage, location < storage.length else { return }
        boardHeights[i] = height
        // A glide still on its way to an older height stops first: asked again for the height the
        // board has now (a column measured short for a moment, then right), it stays at that height.
        boardHeightAnimations[i]?.invalidate()
        boardHeightAnimations[i] = nil
        let from = reservedBoardHeight(at: location) ?? height
        guard abs(from - height) >= 0.5 else { return }
        let animate = window != nil && !Motion.reduced && view.hasAppeared
        guard animate else {
            setReservedBoardHeight(height, at: location)
            return
        }
        let start = CACurrentMediaTime()
        let duration = 0.24
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                let t = min(1, (CACurrentMediaTime() - start) / duration)
                let eased = 1 - pow(1 - t, 3)
                // The board may have moved (text typed above it): find its marker line again.
                guard i < self.boardSpecs.count else { return timer.invalidate() }
                self.setReservedBoardHeight(from + (height - from) * eased, at: self.boardSpecs[i].range.location)
                if t >= 1 { timer.invalidate() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        boardHeightAnimations[i] = timer
    }

    /// Changes only the marker line's reserved height (an attribute, never the text).
    private func setReservedBoardHeight(_ height: CGFloat, at location: Int) {
        guard let storage = textStorage, location < storage.length,
              let old = storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle,
              let p = old.mutableCopy() as? NSMutableParagraphStyle else { return }
        let total = (height + 2 * MarkdownStyler.boardGap).rounded()
        guard p.minimumLineHeight != total else { return }
        p.minimumLineHeight = total
        p.maximumLineHeight = total
        let line = (string as NSString).lineRange(for: NSRange(location: location, length: 0))
        storage.beginEditing()
        storage.addAttribute(.paragraphStyle, value: p, range: line)
        storage.endEditing()
        layoutManager?.ensureLayout(forCharacterRange: line)
        layoutBoardViews()
        scheduleImageLayout(textChanged: false)
        scheduleCaretUpdate(animated: false)
    }

    /// Whether `point` (in this view) is over a board.
    func isOverBoard(_ point: NSPoint) -> Bool {
        boardViews.contains { !$0.isHidden && $0.frame.contains(point) }
    }

    // MARK: Board edits

    /// Replaces a board's source with `new`, as one undoable edit. False when the page no longer
    /// holds `old` there (the board is redrawn from the page instead).
    @discardableResult
    func commitBoard(_ view: BoardBlockView, old: String, new: String, actionName: String?) -> Bool {
        let ns = string as NSString
        let range = view.sourceRange
        guard NSMaxRange(range) <= ns.length, ns.substring(with: range) == old else { return false }
        guard old != new else { return true }
        breakUndoCoalescing()
        registerBoardEditMark(board: range.location)
        replace(range, with: new, caret: nil)
        if let actionName { undoManager?.setActionName(actionName) }
        breakUndoCoalescing()
        // Show the result now, in the same pass (the board animates from what it showed).
        boardRunsStale = true
        layoutBoardViews()
        return true
    }

    /// Marks the undo step being recorded as the edit of the board starting at `board`, for undo and
    /// for redo after it.
    private func registerBoardEditMark(board: Int) {
        undoManager?.registerUndo(withTarget: self) { tv in
            tv.boardEditUndone = board
            tv.registerBoardEditMark(board: board)
        }
    }

    /// After the page's undo or redo took back a board's edit. The text view selects what changed,
    /// inside the board's source, which selects the whole board (a Backspace then would delete it).
    /// The selection goes back where it was instead (the board itself, when it was selected).
    func settleSelectionAfterBoardUndo() {
        guard let start = boardEditUndone else { return }
        boardEditUndone = nil
        // The boards as the text now has them (their views catch up after this).
        guard window?.firstResponder === self, let before = selectionBeforeUndo,
              let block = BoardScanner.blocks(in: string).first(where: { $0.location == start }) else { return }
        let ns = string as NSString
        // Only the board's own lines changed: what lies after it moved by the change in length.
        let delta = ns.length - before.length
        let oldEnd = NSMaxRange(block) - delta
        if NSMaxRange(before.range) < block.location {
            return setSelectedRange(before.range)
        }
        if before.range.location > oldEnd, NSMaxRange(before.range) + delta <= ns.length {
            return setSelectedRange(NSRange(location: before.range.location + delta, length: before.range.length))
        }
        // It was on the board: the board selected stays selected; otherwise the line after it.
        if before.range.length > 0 { return setSelectedRange(block) }
        let end = NSMaxRange(block)
        if end < ns.length, ns.character(at: end) == 10 { setSelectedRange(NSRange(location: end + 1, length: 0)) }
        else if block.location > 0 { setSelectedRange(NSRange(location: block.location - 1, length: 0)) }
    }

    /// Turn into List: removes only the marker line; the list shows as written.
    func turnBoardIntoList(_ view: BoardBlockView) {
        let ns = string as NSString
        let range = view.sourceRange
        guard NSMaxRange(range) <= ns.length else { return }
        let marker = ns.lineRange(for: NSRange(location: range.location, length: 0))
        guard BoardScanner.isMarker(ns.substring(with: marker).trimmingCharacters(in: .newlines)) else { return }
        window?.makeFirstResponder(self)
        replace(marker, with: "", caret: nil)
        undoManager?.setActionName("Turn into List")
        let first = contentLineRange(at: marker.location)
        setSelectedRange(NSRange(location: NSMaxRange(first), length: 0))
    }

    /// Esc from a board: the caret goes into the page just after it (or before it at the very end).
    func returnFromBoard(_ view: BoardBlockView) {
        window?.makeFirstResponder(self)
        let ns = string as NSString
        let end = NSMaxRange(view.sourceRange)
        var caret = end < ns.length ? end + 1 : max(0, view.sourceRange.location - 1)
        // At the end of the page, past the blank line that keeps what's written below out of the
        // board, onto the last line (mid-page the blank line is where a new paragraph goes in).
        if end < ns.length, caret + 1 == ns.length, ns.character(at: caret) == 10 { caret += 1 }
        setSelectedRange(NSRange(location: min(caret, ns.length), length: 0))
        scrollRangeToVisible(selectedRange())
    }

    /// Return in a board's empty last card: the caret goes to the line after the board (as Return
    /// on an empty last list item ends the list). At the end of the page it opens that line, with
    /// the blank line a board keeps under it, so what's written there isn't part of the board.
    func continueAfterBoard(_ view: BoardBlockView) {
        let ns = string as NSString
        let end = NSMaxRange(view.sourceRange)
        let rest = end < ns.length ? ns.substring(from: end) : ""
        guard rest.isEmpty || rest == "\n" else { return returnFromBoard(view) }
        window?.makeFirstResponder(self)
        replace(NSRange(location: end + (rest as NSString).length, length: 0), with: rest.isEmpty ? "\n\n" : "\n", caret: end + 2)
        scrollRangeToVisible(selectedRange())
    }

    /// ↑ out of a board: the caret goes to the end of the line above it (before the board, when
    /// it starts the page).
    func leaveBoardUpward(_ view: BoardBlockView) {
        window?.makeFirstResponder(self)
        let start = view.sourceRange.location
        let caret = start > 0 ? start - 1 : 0
        setSelectedRange(NSRange(location: caret, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    // MARK: The board as one object for the caret

    /// The board whose block holds `location` (its marker line through its last list line).
    func boardBlock(containing location: Int) -> NSRange? {
        boardBlocks.first { location >= $0.location && location <= NSMaxRange($0) }
    }

    /// Every board's block: the ones drawn now, unless the text changed since they were found
    /// (then the page is scanned again). Selection changes ask often; scanning each time is slow.
    private var boardBlocks: [NSRange] {
        guard !boardSpecs.isEmpty else { return [] }
        let length = (string as NSString).length
        if !boardRunsStale, boardSpecs.allSatisfy({ NSMaxRange($0.range) <= length }) { return boardSpecs.map(\.range) }
        return BoardScanner.blocks(in: string)
    }

    /// Selects the whole board (after a first Backspace, or a Delete just before it).
    func selectBoard(at location: Int) {
        guard let block = boardBlock(containing: location) else { return }
        setSelectedRange(block)
    }

    /// `range` grown to cover every board it only partly covers.
    func expandedOverBoards(_ range: NSRange) -> NSRange {
        guard !boardSpecs.isEmpty else { return range }
        var start = range.location, end = NSMaxRange(range)
        for block in boardBlocks {
            if start > block.location, start < NSMaxRange(block) { start = block.location }
            if end > block.location, end < NSMaxRange(block) { end = NSMaxRange(block) }
        }
        return NSRange(location: start, length: end - start)
    }

    /// Backspace at the start of the line after a board selects it (an empty line there just goes).
    func backspaceAfterBoard(at loc: Int) -> Bool {
        guard !boardSpecs.isEmpty else { return false }
        let ns = string as NSString
        guard loc > 0, ns.character(at: loc - 1) == 10, let block = boardBlock(containing: loc - 1), NSMaxRange(block) == loc - 1 else { return false }
        let current = contentLineRange(at: loc)
        if current.length == 0, NSMaxRange(current) < ns.length {
            replace(NSRange(location: loc, length: 1), with: "", caret: loc)
            return true
        }
        setSelectedRange(block)
        return true
    }

    /// A selected board is deleted whole: marker line, list and the newline after it.
    func deleteSelectedBoard(_ sel: NSRange) -> Bool {
        guard !boardSpecs.isEmpty else { return false }
        guard sel.length > 0, let block = boardBlock(containing: sel.location), sel.location == block.location,
              NSMaxRange(sel) <= NSMaxRange(block) + 1, NSMaxRange(sel) >= NSMaxRange(block) else { return false }
        let length = (string as NSString).length
        deleteLine(containing: block)
        if (string as NSString).length != length { undoManager?.setActionName("Delete Board") }
        return true
    }

    /// Typing with the board selected puts the text on a new line after it.
    func typeBesideSelectedBoard(_ typed: String) -> Bool {
        guard !boardSpecs.isEmpty else { return false }
        let sel = selectedRange()
        guard sel.length > 0, let block = boardBlock(containing: sel.location), sel.location == block.location,
              NSMaxRange(sel) >= NSMaxRange(block) else { return false }
        let end = NSMaxRange(block)
        replace(NSRange(location: end, length: 0), with: "\n" + typed, caret: end + 1 + (typed as NSString).length)
        return true
    }

    /// Return with the board selected opens a line below it.
    func newlineAfterSelectedBoard() -> Bool {
        guard !boardSpecs.isEmpty else { return false }
        let sel = selectedRange()
        guard sel.length > 0, let block = boardBlock(containing: sel.location), sel.location == block.location,
              NSMaxRange(sel) >= NSMaxRange(block) else { return false }
        let end = NSMaxRange(block)
        replace(NSRange(location: end, length: 0), with: "\n", caret: end + 1)
        return true
    }

    /// Rings a board while the whole of it is selected.
    func updateBoardSelection() {
        let sel = selectedRange()
        for v in boardViews {
            let selected = sel.length > 0 && sel.location <= v.sourceRange.location && NSMaxRange(sel) >= NSMaxRange(v.sourceRange)
            if selected != v.controller.isSelected { v.controller.isSelected = selected }
        }
    }

    /// Starts editing a board's first card (just after `/board` inserts one).
    func focusBoard(at location: Int, line: Int) {
        boardRunsStale = true
        layoutBoardViews()
        guard let view = boardViews.first(where: { $0.sourceRange.location == location }) else { return }
        view.controller.beginEditing(line: line, caret: .end)
    }
}
