import AppKit

/// The threads of an outline: a hairline from a list item's bullet, number or checkbox down to its
/// last child, so what is nested under an item (items and the lines written under it) reads as
/// belonging to it. Drawn with the page's other decorations, under the text.
extension TypeTextView {
    /// The colour of the threads: a quiet line, a little firmer than the page's dividers.
    var listThreadColor: NSColor { palette.rule.dynamicBlend(0.22, with: palette.muted) }

    /// Draws the thread of every list item with something under it that the characters `visible`
    /// reach (an item above them whose children run into them included).
    func drawListThreads(in visible: NSRange, rect: NSRect) {
        guard let s = textStorage, s.length > 0, visible.length > 0 || visible.location < s.length,
              mayShowThreads(visible) else { return }
        let items = threadItems(around: visible)
        guard !items.isEmpty else { return }
        listThreadColor.setFill()
        for item in items where item.children.length > 0 {
            guard NSIntersectionRange(item.range, visible).length > 0 || NSLocationInRange(visible.location, item.range) else { continue }
            for thread in listThreadRects(item) where thread.intersects(rect) { thread.fill() }
        }
    }

    /// Whether a thread can run beside the lines `visible` reaches: only a list item's line or a line
    /// indented under one has one beside it, so a stretch of plain lines needs no look at the page's structure.
    private func mayShowThreads(_ visible: NSRange) -> Bool {
        let ns = string as NSString
        var loc = ns.lineRange(for: NSRange(location: min(visible.location, ns.length), length: 0)).location
        let end = min(NSMaxRange(visible), ns.length)
        repeat {
            guard loc < ns.length else { break }
            let line = ns.lineRange(for: NSRange(location: loc, length: 0))
            let c = ns.character(at: line.location)
            // Indented (under an item), or a bullet ("-", "*", "+") or a number starting a list item.
            if c == 0x20 || c == 0x09 || c == 0x2D || c == 0x2A || c == 0x2B || (0x30...0x39).contains(c) { return true }
            loc = NSMaxRange(line)
        } while loc < end
        return false
    }

    /// The list items whose threads may reach `visible`. On a long page these come from the stretch
    /// between the headings around it rather than the whole page: a heading ends every list item, so
    /// the items there are the same, and typing doesn't work out the whole page's structure on every
    /// keystroke. Kept for each version of the text.
    func threadItems(around visible: NSRange) -> [BlockMap.Item] {
        let ns = string as NSString
        guard ns.length > Self.threadWindowLength, let s = textStorage else { return blockMap.items }
        // A heading as it is styled: one in a code block or a comment isn't, and a list item zoomed into,
        // styled as the title, doesn't start with "#".
        func isHeading(_ line: NSRange) -> Bool {
            guard line.length > 0, ns.character(at: line.location) == 0x23 else { return false }
            let at = s.attributes(at: line.location, effectiveRange: nil)
            // (A "#" line in a comment or a code block may keep a heading's styling under theirs.)
            return at[.typeHeading] != nil && at[.typeComment] == nil && at[.typeCodeBlock] == nil && at[.typeCode] == nil
        }
        var start = ns.lineRange(for: NSRange(location: min(visible.location, ns.length - 1), length: 0)).location
        while start > 0, !isHeading(ns.lineRange(for: NSRange(location: start, length: 0))) {
            start = ns.lineRange(for: NSRange(location: start - 1, length: 0)).location
        }
        var end = min(NSMaxRange(visible), ns.length)
        if end < ns.length { end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0))) }
        while end < ns.length {
            let line = ns.lineRange(for: NSRange(location: end, length: 0))
            if isHeading(line) { break }
            end = NSMaxRange(line)
        }
        let window = NSRange(location: start, length: end - start)
        // No heading near: the page's own map (kept per version of the text) is as quick.
        guard window.length < ns.length else { return blockMap.items }
        let o = outlining
        if o.observer == nil { startOutlineTracking() }
        if let cached = o.threadCache, cached.version == o.version, cached.window == window { return cached.items }
        let shift = window.location
        func moved(_ r: NSRange) -> NSRange { NSRange(location: r.location + shift, length: r.length) }
        let items = BlockMap(ns.substring(with: window) as NSString).items.map { item -> BlockMap.Item in
            var item = item
            item.line = moved(item.line)
            item.range = moved(item.range)
            return item
        }
        o.threadCache = (o.version, window, items)
        return items
    }

    /// From how long a page threads are worked out from the stretch drawn rather than the whole page.
    static let threadWindowLength = 20_000

    /// Where an item's thread is drawn (view coordinates), or nothing when it has none showing: it
    /// has nothing under it, is folded or hidden, or is the item zoomed into (drawn as the title). A
    /// device pixel wide, on the pixel grid, centred under the marker's ink; it starts a little
    /// below the marker (and the halo a bullet shows under the pointer) and ends with the last
    /// line under the item. A block drawn across it (a code block, quote, table, rule or image
    /// nested in the item) breaks it: it runs beside the lines on either side, never over the block.
    func listThreadRects(_ item: BlockMap.Item) -> [NSRect] {
        let anchor = item.line.location
        guard item.children.length > 0, !outlining.folds.contains(anchor), anchor != outlining.zoom?.location, !isCollapsed(anchor),
              let lm = layoutManager, let s = textStorage, let ring = foldedBulletRingRect(anchor) else { return [] }
        let ink = ring.ink
        let scale = window?.backingScaleFactor ?? 2
        let x = (ink.midX * scale).rounded(.down) / scale
        var markerBottom = ink.maxY
        if !ring.box, s.attribute(.typeGlyph, at: markerLocation(anchor), effectiveRange: nil) != nil {
            markerBottom = max(markerBottom, ink.midY + BulletHaloView.haloDiameter(ring: ring.rect, room: bulletHaloRoom(anchor, ink: ink)) / 2)
        }
        markerBottom += ((config?.fontSize ?? 16) * 0.12).rounded()
        // The runs of lines under the item that show (a folded child's own line, not what it hides),
        // split where a block is drawn across the thread; blank lines neither start nor end one.
        let ns = s.string as NSString
        var runs: [(first: Int, last: Int, afterBlock: Bool)] = []
        var open: (first: Int, last: Int, afterBlock: Bool)?
        var blocked = false
        var loc = item.children.location
        while loc < NSMaxRange(item.range) {
            let line = ns.lineRange(for: NSRange(location: loc, length: 0))
            loc = NSMaxRange(line)
            guard !isCollapsed(line.location) else { continue }
            var first = line.location
            while first < NSMaxRange(line), ns.character(at: first) == 32 || ns.character(at: first) == 9 { first += 1 }
            guard first < NSMaxRange(line), ns.character(at: first) != 10 else { continue }
            if blocksThread(line) {
                if let o = open { runs.append(o); open = nil }
                blocked = true
            } else if open == nil {
                open = (line.location, line.location, blocked)
            } else {
                open?.last = line.location
            }
        }
        if let o = open { runs.append(o) }
        let o = textContainerOrigin
        return runs.compactMap { run in
            func used(_ i: Int) -> NSRect? {
                let glyph = lm.glyphIndexForCharacter(at: i)
                guard glyph < lm.numberOfGlyphs else { return nil }
                return lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: o.x, dy: o.y)
            }
            let line = ns.lineRange(for: NSRange(location: run.last, length: 0))
            var end = NSMaxRange(line) - 1
            if end > line.location, ns.character(at: end) == 10 { end -= 1 }
            guard let bottom = used(end)?.maxY else { return nil }
            // From the marker, or after a block, from the top of the first line past it.
            guard let top = run.afterBlock ? used(run.first)?.minY : markerBottom, bottom - top > 2 else { return nil }
            // Each edge on the pixel grid (rounding the length instead could leave the end off by a pixel).
            let y0 = (top * scale).rounded() / scale, y1 = (bottom * scale).rounded() / scale
            return NSRect(x: x, y: y0, width: 1 / scale, height: y1 - y0)
        }
    }

    /// Whether the line is a block drawn across an item's thread: a code block, quote, table, rule,
    /// image or diagram (the lines under an item, and its items, sit beside it).
    private func blocksThread(_ line: NSRange) -> Bool {
        guard let s = textStorage else { return false }
        return [NSAttributedString.Key.typeCodeBlock, .typeQuoteBar, .typeTable, .typeAtomic, .typeBoard]
            .contains { s.attribute($0, at: line.location, effectiveRange: nil) != nil }
    }

    /// Where the bullet or number of the item at `anchor` is in the text.
    private func markerLocation(_ anchor: Int) -> Int {
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: anchor, length: 0))
        guard let m = MDPattern.list.firstMatch(in: ns.substring(with: line), range: NSRange(location: 0, length: line.length)) else { return anchor }
        return line.location + m.range(at: 2).location
    }
}
