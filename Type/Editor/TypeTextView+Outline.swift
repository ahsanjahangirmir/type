import AppKit

/// Outlining: folding a section or a list item's children, zooming into one section, and moving
/// blocks up and down. Folds and the zoom are view state (collapsed spans, see TypeTextView+Collapse):
/// the text itself never changes unless a block is moved.
extension TypeTextView {
    /// The page's blocks, worked out once per version of the text.
    var blockMap: BlockMap {
        let o = outlining
        if o.observer != nil, let cached = o.cachedMap, cached.version == o.version { return cached.map }
        let map = BlockMap(string as NSString)
        if o.observer != nil { o.cachedMap = (o.version, map) }
        return map
    }

    // MARK: Folding

    /// The heading or list item that folds on the line holding `location` (where its line starts), if any.
    func foldAnchor(onLineAt location: Int, map: BlockMap? = nil) -> Int? {
        let ns = string as NSString
        guard ns.length > 0, location <= ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
        guard line.location < ns.length else { return nil }
        return (map ?? blockMap).foldRange(at: line.location) != nil ? line.location : nil
    }

    func isFolded(_ anchor: Int) -> Bool { outlining.folds.contains(anchor) }

    /// Whether folding at `anchor` would hide what the zoom shows: the line it opens on, or a
    /// heading or item around it.
    func foldHidesZoom(_ anchor: Int) -> Bool {
        guard let zoom = outlining.zoom, anchor <= zoom.location, let range = blockMap.foldRange(at: anchor) else { return false }
        return NSIntersectionRange(range, zoom).length > 0 || anchor == zoom.location
    }

    /// The lines the fold at `anchor` hides now.
    func foldedRange(at anchor: Int) -> NSRange? { outlining.hidden[anchor] }

    func toggleFold(_ anchor: Int, animated: Bool = true) {
        var folds = outlining.folds
        if folds.contains(anchor) {
            folds.remove(anchor)
        } else {
            guard !foldHidesZoom(anchor) else { return }
            folds.insert(anchor)
        }
        setFolds(folds, focus: anchor, animated: animated)
    }

    func fold(_ anchor: Int, animated: Bool = true) {
        guard !isFolded(anchor), !foldHidesZoom(anchor), blockMap.foldRange(at: anchor) != nil else { return }
        setFolds(outlining.folds.union([anchor]), focus: anchor, animated: animated)
    }

    func unfold(_ anchor: Int, animated: Bool = true) {
        guard isFolded(anchor) else { return }
        setFolds(outlining.folds.subtracting([anchor]), focus: anchor, animated: animated)
    }

    /// The headings and list items that hold `location` and fold, innermost first: list items, then sections.
    private func foldCandidates(at location: Int, map: BlockMap) -> [Int] {
        var anchors: [Int] = []
        var item = map.itemIndex(containing: location)
        while let i = item {
            if map.items[i].children.length > 0 { anchors.append(map.items[i].line.location) }
            item = map.items[i].parent
        }
        let sections = map.sections.filter { NSLocationInRange(location, $0.range) && $0.body.length > 0 }
        anchors += sections.sorted { $0.range.location > $1.range.location }.map(\.heading.location)
        // While zoomed, only what is inside the zoom folds: folding its own line, or a heading or
        // item around it, would hide everything that shows.
        if let zoom = outlining.zoom { anchors.removeAll { $0 <= zoom.location || $0 >= NSMaxRange(zoom) } }
        return anchors
    }

    /// ⌥⌘←: folds the innermost block at the caret that isn't folded yet. False when there is none.
    @discardableResult
    func foldAtCaret() -> Bool {
        let map = blockMap
        guard let anchor = foldCandidates(at: selectedRange().location, map: map).first(where: { !isFolded($0) }) else { return false }
        fold(anchor)
        return true
    }

    /// ⌥⌘→: unfolds the fold on the caret's line, or the innermost one holding the caret.
    @discardableResult
    func unfoldAtCaret() -> Bool {
        guard let anchor = foldCandidates(at: selectedRange().location, map: blockMap).first(where: isFolded) else { return false }
        unfold(anchor)
        return true
    }

    /// ⌥⇧⌘←: folds every heading's section.
    func foldAll() {
        let map = blockMap
        let zoom = outlining.zoom
        let all = Set(map.sections.filter { s in
            s.body.length > 0 && zoom.map { s.heading.location > $0.location && s.heading.location < NSMaxRange($0) } ?? true
        }.map(\.heading.location))
        setFolds(outlining.folds.union(all), focus: nil, animated: true)
    }

    /// ⌥⇧⌘→: unfolds everything.
    func unfoldAll() {
        setFolds([], focus: nil, animated: true)
    }

    /// Changes what is folded, with the drawer animation around `focus` (or a crossfade).
    func setFolds(_ folds: Set<Int>, focus: Int?, animated: Bool) {
        guard folds != outlining.folds else { return }
        let change = { [self] in
            outlining.folds = folds
            startOutlineTracking()
            refreshOutline()
            keepSelectionOutOfFolds()
            hideFoldChevronIfStale()
        }
        guard animated, window != nil else { return change() }
        if let focus { animateFold(at: focus, closing: folds.contains(focus), change: change) } else { crossfade(change) }
    }

    /// An edit that put the caret's line under a fold (Tab on the item below a folded one) opens
    /// that fold: the caret never rests in hidden text, where typing would change what doesn't show.
    private func openFoldsHoldingTheCaret() {
        let at = selectedRange().location
        let holding = outlining.hidden.filter { NSLocationInRange(at, $0.value) }.map(\.key)
        guard !holding.isEmpty else { return }
        setFolds(outlining.folds.subtracting(holding), focus: holding.min(), animated: true)
    }

    /// Works the folded and zoomed-away lines out again from the text and lays them out.
    func refreshOutline() {
        outlining.refreshScheduled = false
        let ns = string as NSString
        let map = blockMap
        var hidden: [Int: NSRange] = [:]
        for anchor in outlining.folds {
            if let r = map.foldRange(at: anchor) { hidden[anchor] = Self.foldExtent(r, keeping: outlining.hidden[anchor], in: ns) }
        }
        outlining.folds = Set(hidden.keys)
        outlining.hidden = hidden
        // The zoom goes when its heading or list item does (or the text no longer reaches its end, or
        // its section has become the whole page).
        if let zoom = outlining.zoom, NSMaxRange(zoom) > ns.length || (map.section(at: zoom.location) == nil && map.itemIndex(at: zoom.location) == nil)
            || map.section(at: zoom.location).map({ isWholePage($0, in: ns) }) == true {
            outlining.zoom = nil
            outlining.zoomScrollY = nil
            keepCaretInSight()
            outlining.onZoomChange?()
        }
        restyleForListZoom()
        var spans = Array(hidden.values)
        if let zoom = outlining.zoom {
            spans.append(NSRange(location: 0, length: zoom.location))
            spans.append(NSRange(location: NSMaxRange(zoom), length: ns.length - NSMaxRange(zoom)))
        }
        setCollapsedSpans(spans)
        dropBulletHover()
        outlining.onLayoutChange?()
        needsDisplay = true
    }

    // MARK: Zoom

    /// The section or list item zoomed into (its first line through its last), or nil when the whole
    /// page shows.
    var zoomedRange: NSRange? { outlining.zoom }

    /// The heading the page is zoomed into.
    var zoomedSection: BlockMap.Section? {
        guard let zoom = outlining.zoom else { return nil }
        return blockMap.section(at: zoom.location)
    }

    /// The list item the page is zoomed into, as an index into the block map's items.
    var zoomedItem: Int? {
        guard let zoom = outlining.zoom else { return nil }
        return blockMap.itemIndex(at: zoom.location)
    }

    /// What zooming into `anchor` shows: the section under a heading, or a list item with the items
    /// nested under it. The first line and the whole range; nil when nothing zooms there.
    func zoomTarget(at anchor: Int, map: BlockMap) -> (line: NSRange, range: NSRange)? {
        if let section = map.section(at: anchor) { return (section.heading, section.range) }
        if let i = map.itemIndex(at: anchor) { return (map.items[i].line, map.items[i].range) }
        return nil
    }

    /// Shows only the section whose heading starts at `anchor`, or the list item whose line does
    /// (with the items under it). False when nothing zooms there.
    @discardableResult
    func zoom(into anchor: Int, animated: Bool = true) -> Bool {
        let map = blockMap
        if let section = map.section(at: anchor), isWholePage(section, in: map.text) {
            // A title heading's section is the page: zooming there shows it all.
            guard outlining.zoom != nil else { return false }
            zoomOut(animated: animated)
            return true
        }
        guard let target = zoomTarget(at: anchor, map: map), target.range != outlining.zoom else { return false }
        let old = outlining.zoom
        let change = { [self] in
            if old == nil, let clip = enclosingScrollView?.contentView { outlining.zoomScrollY = clip.bounds.origin.y }
            // The caret stays where it was when the zoom shows it (the very end of the page too);
            // otherwise it goes to the end of the heading or item zoomed into.
            let selection = selectedRange()
            let kept = keptInZoom(selection, target.range)
            outlining.zoom = target.range
            outlining.folds.remove(anchor)
            // Nor does a fold around it hide it (it may sit in a folded section: the crumbs, back and forward).
            // (Folds inside it stay.)
            for (fold, hides) in outlining.hidden where fold < target.range.location && NSLocationInRange(target.range.location, hides) {
                outlining.folds.remove(fold)
            }
            startOutlineTracking()
            refreshOutline()
            if kept != selection {
                var end = NSMaxRange(target.line)
                if end > target.line.location, (string as NSString).character(at: end - 1) == 10 { end -= 1 }
                setSelectedRange(NSRange(location: end, length: 0))
            }
            scrollToTop()
            centerCaretIfNeeded(animated: false)
            outlining.onZoomChange?()
        }
        guard animated, window != nil else { change(); return true }
        // Zooming in, the new section carries over; zooming out to a parent, the old one does.
        var carried = anchor
        if let old, NSLocationInRange(old.location, target.range) { carried = old.location }
        animateZoom(carrying: carried, change: change)
        return true
    }

    /// ⌥⌘↩: zooms into the innermost list item at the caret (bulleted, numbered or checklist, with
    /// or without children), or when the caret is in none, the innermost section. Never out: false
    /// when that is already the zoom, or holds it.
    @discardableResult
    func zoomIntoSectionAtCaret() -> Bool {
        let map = blockMap
        let caret = selectedRange().location
        if let i = map.itemIndex(containing: caret) {
            let item = map.items[i]
            guard outlining.zoom.map({ item.line.location > $0.location }) ?? true else { return false }
            return zoom(into: item.line.location)
        }
        guard let section = map.section(containing: caret) else { return false }
        if let zoom = outlining.zoom, section.range.location <= zoom.location { return false }
        return zoom(into: section.heading.location)
    }

    /// Shows the whole page again.
    func zoomOut(animated: Bool = true) {
        guard let old = outlining.zoom else { return }
        let change = { [self] in
            outlining.zoom = nil
            refreshOutline()
            if let y = outlining.zoomScrollY, let scroll = enclosingScrollView {
                let clip = scroll.contentView
                layoutManager?.ensureLayout(for: textContainer!)
                let top = -scroll.contentInsets.top
                clip.setBoundsOrigin(NSPoint(x: 0, y: max(top, min(y, frame.height - clip.bounds.height))))
                scroll.reflectScrolledClipView(clip)
            }
            outlining.zoomScrollY = nil
            keepCaretInSight()
            outlining.onZoomChange?()
        }
        guard animated, window != nil else { return change() }
        animateZoom(carrying: old.location, change: change)
    }

    /// Out of a zoom, the caret stays in sight, though it moved while zoomed (in typewriter mode, in the middle).
    private func keepCaretInSight() {
        if config?.typewriterScrolling == true {
            centerCaretIfNeeded(animated: false)
        } else if let caret = caretFrame(), !visibleRect.intersects(caret) {
            scrollRangeToVisible(selectedRange())
        }
    }

    /// Esc while zoomed: out to the list item or section around this one, or the whole page. False
    /// when not zoomed.
    @discardableResult
    func stepOutOfZoom() -> Bool {
        guard outlining.zoom != nil else { return false }
        // One breadcrumb back (see zoomChain).
        let chain = zoomChain()
        if chain.count > 1 { zoom(into: chain[chain.count - 2]) } else { zoomOut() }
        return true
    }

    // MARK: Bullets

    /// The list item whose bullet is under `point` (a click there zooms into the item), if any.
    /// Bullets only: a number is text to edit and a checkbox ticks.
    func bulletAnchor(at point: NSPoint) -> Int? {
        guard let lm = layoutManager, let container = textContainer, let s = textStorage, s.length > 0 else { return nil }
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = lm.glyphIndex(for: inContainer, in: container)
        guard glyph < lm.numberOfGlyphs else { return nil }
        let ns = s.string as NSString
        let line = ns.lineRange(for: NSRange(location: lm.characterIndexForGlyph(at: glyph), length: 0))
        // The item zoomed into is already all that shows: its bullet does nothing.
        guard !isCollapsed(line.location), line.location != outlining.zoom?.location, isBulletItem(line) else { return nil }
        guard let ring = foldedBulletRingRect(line.location), !ring.box, ring.rect.insetBy(dx: -2, dy: -2).contains(point) else { return nil }
        return line.location
    }

    /// The item a mouse-down zooms into: a plain single click on a bullet (a modified or double
    /// click selects as usual).
    func bulletZoomAnchor(for event: NSEvent) -> Int? {
        guard event.type == .leftMouseDown, event.clickCount == 1, !hasMarkedText(),
              event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              let anchor = bulletAnchor(at: convert(event.locationInWindow, from: nil)),
              let target = zoomTarget(at: anchor, map: blockMap), target.range != outlining.zoom else { return nil }
        return anchor
    }

    /// Follows the mouse after `down` until it's let go (true) or dragged a few points away (false,
    /// a selection starting on the bullet).
    func mouseStaysPut(after down: NSEvent) -> Bool {
        guard let window else { return true }
        let start = down.locationInWindow
        while true {
            guard let e = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: Date(timeIntervalSinceNow: 0.05),
                                           inMode: .eventTracking, dequeue: true) else {
                // Nothing queued and the button is up: the release was never posted here.
                if NSEvent.pressedMouseButtons & 1 == 0 { return true }
                continue
            }
            if e.type == .leftMouseUp { return true }
            if hypot(e.locationInWindow.x - start.x, e.locationInWindow.y - start.y) > 3 { return false }
        }
    }

    /// Whether `line` is a bulleted list item drawn with its "•" (not a checklist item; the styler
    /// draws no bullet in code).
    private func isBulletItem(_ line: NSRange) -> Bool {
        let ns = string as NSString
        guard let m = MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)),
              m.range(at: 3).location == NSNotFound else { return false }
        let marker = NSRange(location: line.location + m.range(at: 2).location, length: m.range(at: 2).length)
        return "-*+".contains(ns.substring(with: marker))
            && (textStorage?.attribute(.typeGlyph, at: marker.location, effectiveRange: nil) as? String) == "•"
    }

    /// The pointing hand over each bullet on screen (a click zooms into its item).
    func addBulletCursorRects() {
        let ns = string as NSString
        let visible = visibleRect
        for (range, value) in attributeRuns(.typeGlyph, in: visibleCharacterRange()) where (value as? String) == "•" && !isCollapsed(range.location) {
            let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
            guard line.location != outlining.zoom?.location, isBulletItem(line),
                  let ring = foldedBulletRingRect(line.location), !ring.box, ring.rect.intersects(visible) else { continue }
            addCursorRect(ring.rect.insetBy(dx: -2, dy: -2), cursor: .pointingHand)
        }
    }

    private func scrollToTop() {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.setBoundsOrigin(NSPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(clip)
    }

    /// While zoomed, Select All selects the section shown.
    override func selectAll(_ sender: Any?) {
        guard let zoom = outlining.zoom else { return super.selectAll(sender) }
        setSelectedRange(zoom)
    }

    /// `range` kept inside the zoomed section. It stops before the section's last newline when a
    /// hidden heading follows: removing that newline would join the heading onto a shown line. It
    /// starts no earlier than the text of the heading or item zoomed into: its prefix stays.
    func keptInZoom(_ range: NSRange, _ zoom: NSRange) -> NSRange {
        let ns = string as NSString
        guard NSMaxRange(zoom) <= ns.length else { return range }
        var end = NSMaxRange(zoom)
        if end < ns.length, end > zoom.location, ns.character(at: end - 1) == 10 { end -= 1 }
        let start = min(blockPrefixEnd(of: contentLineRange(at: zoom.location)), end)
        let lower = min(max(range.location, start), end)
        let upper = max(min(NSMaxRange(range), end), lower)
        return NSRange(location: lower, length: upper - lower)
    }

    // MARK: Revealing

    /// Unfolds whatever hides `range`, and zooms out if it is outside the zoomed section, so it can be shown.
    func revealOutline(_ range: NSRange) {
        let o = outlining
        guard !o.folds.isEmpty || o.zoom != nil else { return }
        var changed = false
        if let zoom = o.zoom, range.location < zoom.location || NSMaxRange(range) > NSMaxRange(zoom) {
            o.zoom = nil
            o.zoomScrollY = nil
            changed = true
            o.onZoomChange?()
        }
        let hiding = o.hidden.filter { NSLocationInRange(range.location, $0.value) || NSIntersectionRange(range, $0.value).length > 0 }.keys
        if !hiding.isEmpty {
            o.folds.subtract(hiding)
            changed = true
        }
        if changed { refreshOutline() }
    }

    /// Forgets the folds and zoom (another page is about to be shown).
    func resetOutline() {
        finishOutlineMotion()
        let o = outlining
        let zoomed = o.zoom != nil
        o.folds = []
        o.hidden = [:]
        o.zoom = nil
        o.zoomScrollY = nil
        o.refreshScheduled = false
        o.styledZoom = nil
        o.listZoomCache = nil
        o.zoomEdit = nil
        setFoldHover(nil)
        setCollapsedSpans([])
        if zoomed { o.onZoomChange?() }
    }

    /// Puts back a page's folds and zoom (see `OutlineViewState`).
    func restoreOutline(_ state: OutlineViewState) {
        let length = (string as NSString).length
        outlining.folds = Set(state.folds.filter { $0 < length })
        outlining.hidden = state.hidden.filter { outlining.folds.contains($0.key) && NSMaxRange($0.value) <= length }
        outlining.zoom = state.zoom.flatMap { NSMaxRange($0) <= length ? $0 : nil }
        outlining.zoomScrollY = outlining.zoom == nil ? nil : state.zoomScrollY
        if !outlining.folds.isEmpty || outlining.zoom != nil { startOutlineTracking() }
        refreshOutline()
        outlining.onZoomChange?()
    }

    // MARK: Following edits

    func startOutlineTracking() {
        guard outlining.observer == nil, let storage = textStorage else { return }
        outlining.observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                                    object: storage, queue: nil) { [weak self] note in
            guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
            let edited = storage.editedRange, delta = storage.changeInLength
            MainActor.assumeIsolated {
                guard let outline = self?.outlining else { return }
                outline.version += 1
                if let cached = outline.cachedMap {
                    let updated = cached.map.updating(to: storage.string as NSString, range: edited, delta: delta)
                    outline.cachedMap = updated.map { (outline.version, $0) }
                }
                self?.listZoomTextChanged(edited: edited, delta: delta)
                self?.outlineTextChanged(edited: edited, delta: delta)
            }
        }
    }

    /// Folds and the zoom follow an edit. A fold stays with the line just above what it hides, and is
    /// dropped when the edit reaches into those lines (see `foldsFollowing`) or the line no longer
    /// folds; the zoom is dropped when the edit crosses its edges.
    /// `edited` is in the new text; it covered `edited.length - delta` characters before.
    func outlineTextChanged(edited: NSRange, delta: Int) {
        let o = outlining
        guard !o.folds.isEmpty || o.zoom != nil else { return }
        let oldEnd = NSMaxRange(edited) - delta
        // The zoom follows every edit, moves and their undo too (which carry the folds themselves): one that
        // changes the length inside it (a blank line a move adds, Tab on a folded item) moves its end.
        followZoom(edited: edited, oldEnd: oldEnd, delta: delta)
        guard o.suspended == 0 else { return }
        let ns = string as NSString
        // The storage's edited range also takes in characters only restyled; the edit itself is the
        // one `shouldChangeText` was asked about (see `foldsWillChange`), when that fits inside it.
        var old = NSRange(location: edited.location, length: oldEnd - edited.location)
        var replacement = NSRange(location: edited.location, length: edited.length)
        var removed: NSString?
        if let pending = o.pendingEdit, pending.range.location >= old.location, NSMaxRange(pending.range) <= NSMaxRange(old),
           pending.range.length + delta >= 0 {
            old = pending.range
            replacement = NSRange(location: pending.range.location, length: pending.range.length + delta)
            removed = pending.removed
        }
        o.pendingEdit = nil
        let followed = Self.foldsFollowing(old, replacement: ns.substring(with: replacement) as NSString, folds: o.folds,
                                           hidden: o.hidden, text: ns, oldLength: ns.length - delta, removed: removed,
                                           keepingLineEdits: o.keepsHiddenLineEdits > 0)
        o.folds = followed.folds
        o.hidden = followed.hidden
        guard !o.refreshScheduled else { return }
        o.refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.outlining.refreshScheduled else { return }
            self.refreshOutline()
            self.openFoldsHoldingTheCaret()
        }
    }

    /// The zoom through an edit: one inside it grows or shrinks it, one before it moves it, and one across
    /// its edges ends it. So does undoing or redoing something outside it, so what that changes shows.
    private func followZoom(edited: NSRange, oldEnd: Int, delta: Int) {
        let o = outlining
        guard let zoom = o.zoom else { return }
        let inside = edited.location >= zoom.location && oldEnd <= NSMaxRange(zoom)
        let unseen = !inside && (undoManager?.isUndoing == true || undoManager?.isRedoing == true)
        if inside {
            o.zoom = NSRange(location: zoom.location, length: zoom.length + delta)
        } else if oldEnd <= zoom.location && edited.location < zoom.location && !unseen {
            o.zoom = NSRange(location: zoom.location + delta, length: zoom.length)
        } else if edited.location < NSMaxRange(zoom) || unseen {
            o.zoom = nil
            o.zoomScrollY = nil
            DispatchQueue.main.async { [weak self] in self?.outlining.onZoomChange?() }
        }
    }

    // MARK: Moving blocks

    /// ⌥⌘↑ / ⌥⌘↓: moves the block at the caret, or every block the selection touches, past its
    /// neighbour; a heading carries its section past the section beside it at its level (see BlockMover).
    /// At the top or bottom (of the page, its list, its section, or the zoomed section) the block only nudges.
    @discardableResult
    func moveBlocks(_ direction: BlockMover.Direction) -> Bool {
        let selection = selectedRange()
        var move: BlockMover.Move?
        var bump: NSRange?
        if let nested = zoomedItemLines() {
            // Zoomed into a list item: what shows at its top level (its child items and the notes written
            // under it) moves as a page's blocks do, never out of the item.
            move = nested.move(selection: selection, direction: direction, folded: outlining.folds, hidden: outlining.hidden)
            if move == nil { bump = nested.plan(selection: selection, direction: direction, folded: outlining.folds, hidden: outlining.hidden)?.units }
        } else {
            let limit = outlining.zoom.map { zoom -> NSRange in
                let heading = (string as NSString).lineRange(for: NSRange(location: zoom.location, length: 0))
                return NSRange(location: NSMaxRange(heading), length: NSMaxRange(zoom) - NSMaxRange(heading))
            }
            move = BlockMover.move(in: string, selection: selection, direction: direction, folded: outlining.folds,
                                   hidden: outlining.hidden, limit: limit)
            if move == nil {
                bump = BlockMover.plan(blockMap, selection: selection, direction: direction, folded: outlining.folds,
                                       hidden: outlining.hidden, limit: limit)?.units
            }
        }
        guard let move else {
            bumpBlocks(bump, direction: direction)
            return false
        }
        let lines = EditLineMap(move.range, length: (move.text as NSString).length, in: string as NSString, map: move.map)
        let kept = foldsCarried(replacing: move.range, with: move.text, lines: lines)
        animateMove(move) { [self] in
            applyOutlineEdit(move.range, with: move.text, selection: move.selection, folds: kept.folds, hidden: kept.hidden,
                             lines: lines, actionName: "Move")
        }
        return true
    }

    /// The lines under the list item zoomed into, read as a page of their own; nil unless zoomed into one.
    private func zoomedItemLines() -> BlockMover.Nested? {
        guard let z = listZoomStyle() else { return nil }
        let start = NSMaxRange(z.title)
        return BlockMover.Nested(string as NSString, lines: NSRange(location: start, length: max(0, NSMaxRange(z.range) - start)),
                                 columns: z.columns)
    }

    /// Replaces `range` with `text` as one undo step that carries the folds. `folds` and `hidden` are
    /// what is folded afterwards (without `hidden`, folds before and after the edit keep their lines, and
    /// those in it hide what they fold anew). `lines` says where each line in `range` goes (by default,
    /// each stays where it is: an edit that changes lines in place). Undo and redo carry the folds as they
    /// are then back through the edit (one made or opened since stays so, see `foldsCarried`) and fold
    /// again what the edit opened; the zoom follows them as it follows typing.
    func applyOutlineEdit(_ range: NSRange, with text: String, selection: NSRange, folds: Set<Int>,
                          hidden: [Int: NSRange]? = nil, lines: EditLineMap? = nil, actionName: String) {
        let ns = string as NSString
        guard NSMaxRange(range) <= ns.length else { return }
        let old = ns.substring(with: range)
        let lines = lines ?? EditLineMap(inPlace: range, old: old as NSString, new: text as NSString)
        let oldSelection = selectedRange()
        let oldFolds = outlining.folds
        let oldHidden = outlining.hidden
        let wasZoomed = outlining.zoom != nil
        let delta = (text as NSString).length - range.length
        let um = undoManager
        // The page as it was (`ns` is the storage's own string, which the edit changes).
        let before = ns.copy() as! NSString
        breakUndoCoalescing()
        um?.disableUndoRegistration()
        outlining.suspended += 1
        carryBlockViews(replacing: range, with: text, lines: lines)
        replace(range, with: text, caret: nil, select: selection)
        outlining.suspended -= 1
        um?.enableUndoRegistration()
        // What undo takes back: the edit as the text now stands. Should anything else have changed the
        // text meanwhile (unregistered, as the edit is), that goes back with it, so undo never finds
        // other text than it expects.
        var written = (range: range, old: old, text: text, lines: lines)
        let now = string as NSString
        if now.length != before.length + delta
            || now.substring(with: NSRange(location: range.location, length: (text as NSString).length)) != text {
            let (r, t) = Self.trimmedEdit(old: before, new: now, at: NSRange(location: 0, length: before.length))
            let o = before.substring(with: r)
            written = (r, o, t, EditLineMap(inPlace: r, old: o as NSString, new: t as NSString))
        }
        var hidden = hidden ?? oldHidden.reduce(into: [:]) { kept, fold in
            let (anchor, h) = fold
            if NSMaxRange(h) <= range.location { kept[anchor] = h }
            else if anchor >= NSMaxRange(range) { kept[anchor + delta] = NSRange(location: h.location + delta, length: h.length) }
        }
        var folds = folds
        // No fold hides what the zoom shows (undo can fold again a heading around it).
        if let zoom = outlining.zoom {
            for anchor in folds where anchor < zoom.location {
                guard let h = hidden[anchor] ?? blockMap.foldRange(at: anchor), NSLocationInRange(zoom.location, h) else { continue }
                folds.remove(anchor)
                hidden[anchor] = nil
            }
        }
        outlining.hidden = hidden
        outlining.folds = folds
        if !folds.isEmpty { startOutlineTracking() }
        outlining.onOutlineEdit?(written.lines)
        refreshOutline()
        setSelectedRange(selection)
        // Zoomed out by the edit (undoing a move made outside the zoom): what changed comes into sight.
        if wasZoomed, outlining.zoom == nil { keepCaretInSight() }
        // The folds this edit opened, which undoing it folds again, and those it kept, which undoing it puts back
        // as they were while each is still as the edit left it (the text will be as it was too).
        var reopen: [Int: NSRange?] = [:]
        var kept: [(now: Int, hides: NSRange?, was: Int, hid: NSRange?)] = []
        for anchor in oldFolds {
            if let now = written.lines(anchor), outlining.folds.contains(now) { kept.append((now, outlining.hidden[now], anchor, oldHidden[anchor])) }
            else { reopen[anchor] = oldHidden[anchor] }
        }
        let back = written.lines.inverse
        let (was, wrote) = (written.old, written.text)
        let changed = NSRange(location: written.range.location, length: (wrote as NSString).length)
        let pageLength = now.length
        um?.registerUndo(withTarget: self) { [weak um] tv in
            // Only while this view still edits the page the move was made on (the window may show
            // another page by now, with this page's undo reached from elsewhere).
            guard tv.undoManager === um else { return }
            let ns = tv.string as NSString
            guard NSMaxRange(changed) <= ns.length else { return NSSound.beep() }
            guard ns.substring(with: changed) == wrote else {
                // Changed since without undo knowing: what the edit replaced goes back over it, line for
                // line (its own undo the redo), so the undo steps stay whole. Only while the page is as
                // long as the edit left it: else what changed may have shifted the text, and writing
                // over the old span would cut or repeat some of it.
                guard ns.length == pageLength else { return NSSound.beep() }
                let now = ns.substring(with: changed)
                let lines = EditLineMap(inPlace: changed, old: now as NSString, new: was as NSString)
                let carried = tv.foldsCarried(replacing: changed, with: was, lines: lines)
                let length = ns.length - changed.length + (was as NSString).length
                let start = min(oldSelection.location, length)
                tv.applyOutlineEdit(changed, with: was, selection: NSRange(location: start, length: min(oldSelection.length, length - start)),
                                    folds: carried.folds, hidden: carried.hidden, lines: lines, actionName: actionName)
                return
            }
            var carried = tv.foldsCarried(replacing: changed, with: was, lines: back)
            for (anchor, h) in reopen where !carried.folds.contains(anchor) {
                carried.folds.insert(anchor)
                carried.hidden[anchor] = h
            }
            for k in kept where tv.outlining.folds.contains(k.now) && tv.outlining.hidden[k.now] == k.hides {
                carried.folds.insert(k.was)
                carried.hidden[k.was] = k.hid
            }
            tv.applyOutlineEdit(changed, with: was, selection: oldSelection, folds: carried.folds, hidden: carried.hidden,
                                lines: back, actionName: actionName)
        }
        um?.setActionName(actionName)
    }
}
