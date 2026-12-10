import AppKit

/// The motion of moving blocks (⌥⌘↑ / ⌥⌘↓). The moved blocks slide from where they were to where they
/// are now, over the block they pass (which slides the other way), with a soft accent wash that
/// travels with them and fades once they land.
///
/// Each sliding block is a bitmap of the page: at first the page as it was (so nothing changes at the
/// press), and from the moment it goes fastest the page as it now is (so it lands exactly on the real
/// text, which lines at fractional pixel positions would not let one bitmap do at both ends).
///
/// Every slide follows a `MoveSpring` kept here, with the bitmap it shows, so a press while blocks are
/// still sliding (a held key) picks each block up where it is on screen, at the speed it has.
extension TypeTextView {
    // MARK: Moving

    /// Moves the blocks (`change` makes the edit) with their slide and wash. Under Reduce Motion, only the wash.
    func animateMove(_ move: BlockMover.Move, change: () -> Void) {
        let carried = carriedMoveMotion()
        finishOutlineMotion()
        guard window != nil else { return change() }
        let visB = visibleRect
        let oldMoved = band(move.oldMoved), oldOther = band(move.oldNeighbour)
        let oldMovedPaint = paintBand(move.oldMoved), oldOtherPaint = paintBand(move.oldNeighbour)
        let oldBottom = max(oldMoved.maxY, oldOther.maxY)
        let before = Motion.reduced ? nil : moveShot(seen(visB, glide: carried.scroll), also: [oldMovedPaint, oldOtherPaint])
        change()
        // The lines the move wrote are laid out from their top before anything is measured. The page lays out
        // out of order: measured first, blocks that moved down past a tall one (a chapter's own text) would get
        // a place guessed for the lines above them, screens off where the page then shows them, and the page
        // would scroll to the guess and the slide land there.
        layoutManager?.ensureLayout(forCharacterRange: NSRange(location: move.range.location, length: (move.text as NSString).length))
        // Images, diagrams and boards are placed after an edit; the bitmaps need them where they go.
        layoutImageViews()
        keepOnScreen(move.moved)
        let moved = band(move.moved), other = band(move.neighbour)
        let movedPaint = paintBand(move.moved), otherPaint = paintBand(move.neighbour)
        guard let before, !moved.isNull, !oldMoved.isNull, !other.isNull, !oldOther.isNull,
              let stage = MoveStage(self, before: before, from: visB, glide: carried.scroll, also: [movedPaint, otherPaint]) else {
            return showWash(washRect(move.moved))
        }
        let newBottom = max(moved.maxY, other.maxY)
        let resized = abs(newBottom - oldBottom) > 0.25
        // Blocks still settling from the last press that this one leaves where they are.
        for track in carried.tracks where track.range != move.oldMoved && track.range != move.oldNeighbour
            && NSIntersectionRange(track.range, move.range).length == 0 && !(resized && track.band.minY >= oldBottom) {
            settle(track, on: stage)
        }
        if resized {
            // The blocks take more (or less) room than before: what is under them moves too, from below
            // where they draw (a table's outline reaches past its lines, and is drawn once, by its own slide).
            let to = NSRect(x: 0, y: newBottom, width: bounds.width, height: max(0, stage.after.rect.maxY - newBottom))
            let from = to.offsetBy(dx: 0, dy: oldBottom - newBottom)
            func below(_ r: NSRect, _ y: CGFloat) -> NSRect {
                r.minY >= y ? r : NSRect(x: r.minX, y: y, width: r.width, height: max(0, r.maxY - y))
            }
            stage.slide(nil, from: from, to: to, paint: (below(from, max(oldMovedPaint.maxY, oldOtherPaint.maxY)),
                                                         below(to, max(movedPaint.maxY, otherPaint.maxY))))
        }
        let passed = carried.track(move.oldNeighbour)
        if let slide = stage.slide(move.neighbour, from: oldOther, to: other, paint: (oldOtherPaint, otherPaint),
                                   carried: passed, lifted: passed?.lifted ?? false),
           let wash = passed?.wash {
            stage.wash(move.neighbour, on: slide, from: wash, settled: true)
        }
        // The moved blocks pass over their neighbour, on the page's colour, with the wash riding on them.
        let mover = carried.track(move.oldMoved)
        if let slide = stage.slide(move.moved, from: oldMoved, to: moved, paint: (oldMovedPaint, movedPaint), carried: mover, lifted: true) {
            stage.wash(move.moved, on: slide, from: mover?.wash ?? 0, settled: false)
        }
        stage.run()
    }

    /// At the top or bottom nothing moves: the blocks nudge toward the edge and settle back.
    func bumpBlocks(_ range: NSRange?, direction: BlockMover.Direction) {
        let carried = carriedMoveMotion()
        finishOutlineMotion()
        guard let range, window != nil else { return }
        let visB = visibleRect
        keepOnScreen(range)
        guard !Motion.reduced else { return }
        let rect = band(range), paint = paintBand(range)
        // The blocks go a few points out and back: a section taller than the window is drawn only around what shows.
        guard !rect.isNull, let stage = MoveStage(self, before: nil, from: visB, glide: carried.scroll, also: [paint],
                                                  reach: 4 * abs(MoveSpring.bumpReach)) else { return }
        for track in carried.tracks where track.range != range { settle(track, on: stage) }
        // A push toward the edge, from wherever the blocks are (a held key brings them in still moving).
        let track = carried.track(range)
        let push = MoveSpring.bump * (direction == .up ? -1 : 1)
        if let slide = stage.slide(range, from: rect, to: rect, paint: (paint, paint), carried: track, push: push,
                                   response: MoveSpring.bumpResponse, lifted: track?.lifted ?? false),
           let wash = track?.wash {
            // The wash of the move that brought the blocks here goes on fading with them.
            stage.wash(range, on: slide, from: wash, settled: true)
        }
        stage.run()
    }

    // MARK: Pieces

    /// A block still settling from the last press, left to settle where it is.
    private func settle(_ track: MoveMotion.Carried.Track, on stage: MoveStage) {
        let rest = band(track.range), paint = paintBand(track.range)
        guard !rest.isNull, let slide = stage.slide(track.range, from: track.band, to: rest, paint: (paint, paint),
                                                    carried: track, lifted: track.lifted) else { return }
        if let wash = track.wash { stage.wash(track.range, on: slide, from: wash, settled: true) }
    }

    /// Where the running move's blocks are on screen, as they show and how fast they go (nothing when none runs).
    private func carriedMoveMotion() -> MoveMotion.Carried {
        guard let state = outlining.moveMotion, let overlay = state.overlay, outlining.motion === overlay else { return .init() }
        let now = MoveMotion.now
        var carried = MoveMotion.Carried()
        for track in state.tracks {
            let spring = track.spring.shown(at: now)
            let wash = track.wash.map { $0.opacity(at: now) }.flatMap { $0 < 0.02 ? nil : $0 }
            guard abs(spring.offset) > 0.05 || abs(spring.velocity) > 1 || wash != nil else { continue }
            carried.tracks.append(.init(range: track.range, band: track.band, spring: spring, piece: track.piece(at: now),
                                        lifted: track.lifted, wash: wash))
        }
        carried.scroll = state.scroll.map { $0.shown(at: now) }.flatMap { abs($0.offset) < 0.05 && abs($0.velocity) < 1 ? nil : $0 }
        return carried
    }

    /// The band the blocks at `range` draw in: their lines, and a table's outline where it reaches past them.
    private func paintBand(_ range: NSRange) -> NSRect {
        var paint = band(range)
        guard !paint.isNull, let storage = textStorage, NSMaxRange(range) <= storage.length else { return paint }
        var seen = Set<Int>()
        storage.enumerateAttribute(.typeTable, in: range) { value, run, _ in
            guard value != nil, let table = tableBlock(at: run.location), seen.insert(table.location).inserted,
                  let grid = tableGridRect(table) else { return }
            paint = paint.union(NSRect(x: paint.minX, y: grid.minY, width: paint.width, height: grid.height))
        }
        return paint
    }

    /// The page on screen now: the visible rect, or where the page shows while it glides there.
    private func seen(_ vis: NSRect, glide: MoveSpring?) -> NSRect {
        guard let glide else { return vis }
        return vis.union(vis.offsetBy(dx: 0, dy: -glide.offset))
    }

    /// A bitmap of the page in `rect` and `also` (at most a screen beyond the visible rect), on whole pixels.
    fileprivate func moveShot(_ rect: NSRect, also: [NSRect] = []) -> MoveShot? {
        var r = rect
        for a in also where !a.isNull { r = r.union(a) }
        let vis = visibleRect
        let scale = window?.backingScaleFactor ?? 2
        let top = max(bounds.minY, vis.minY - vis.height, r.minY), bottom = min(bounds.maxY, vis.maxY + vis.height, r.maxY)
        guard bottom > top else { return nil }
        let y0 = (top * scale).rounded(.down) / scale, y1 = (bottom * scale).rounded(.up) / scale
        let shot = NSRect(x: bounds.minX, y: y0, width: bounds.width, height: y1 - y0)
        return motionSnapshot(shot).map { MoveShot(image: $0, rect: shot) }
    }

    /// Takes the slices away once the blocks have landed (they match the text exactly by then), leaving
    /// the washes to fade over the real text; the overlay goes with them. An edit meanwhile ends it all.
    fileprivate func finishMove(_ state: MoveMotion, landing: CFTimeInterval, end: CFTimeInterval, layers: [CALayer]) {
        guard let overlay = state.overlay, let storage = textStorage else { return }
        state.observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil) { [weak self, weak overlay] note in
            guard (note.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) == true else { return }
            MainActor.assumeIsolated {
                guard let self, let overlay, self.outlining.motion === overlay else { return }
                self.finishOutlineMotion()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + landing) { [weak self, weak overlay] in
            guard let self, let overlay, self.outlining.motion === overlay else { return }
            for layer in layers { layer.removeFromSuperlayer() }
            self.caretOverlay.isHidden = false
        }
        let end = max(landing, end)
        overlay.finish(after: end)
        DispatchQueue.main.asyncAfter(deadline: .now() + end + 0.05) { [weak state] in state?.stopObserving() }
    }

    /// Scrolls so the blocks at `range` (the moved blocks) show, with some room around them. Blocks taller
    /// than the view (a long section) show from their top: they stay where they are while their first line
    /// shows, and otherwise their top goes to the top.
    private func keepOnScreen(_ range: NSRange) {
        let rect = band(range)
        guard !rect.isNull, let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let vis = visibleRect
        let top = vis.minY + scroll.contentInsets.top, bottom = vis.maxY - scroll.contentInsets.bottom
        let room = min(48, max(0, (bottom - top - rect.height) / 2))
        var y = clip.bounds.origin.y
        if rect.height > bottom - top {
            let ns = string as NSString
            var line = ns.lineRange(for: NSRange(location: range.location, length: 0))
            if line.length > 1, ns.character(at: NSMaxRange(line) - 1) == 10 { line.length -= 1 }
            let first = band(line)
            guard rect.minY < top + 4 || (first.isNull ? rect.minY : first.maxY) > bottom - 4 else { return }
            y += rect.minY - (top + room)
        } else if rect.minY < top + 4 {
            y += rect.minY - (top + room)
        } else if rect.maxY > bottom - 4 {
            y += rect.maxY - (bottom - room)
        } else {
            return
        }
        y = max(-scroll.contentInsets.top, min(y, frame.height - clip.bounds.height))
        // On whole pixels, so the page draws as it did.
        let scale = window?.backingScaleFactor ?? 2
        y = (y * scale).rounded() / scale
        guard abs(y - clip.bounds.origin.y) > 0.25 else { return }
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    /// The column band around the text of `range` (its lines without the room above and below them), with a little padding.
    func washRect(_ range: NSRange) -> NSRect {
        guard let lm = layoutManager, range.length > 0 else { return .null }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var union = NSRect.null
        lm.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            if used.height > 0 { union = union.union(used) }
        }
        guard !union.isNull else { return .null }
        return NSRect(x: textContainerOrigin.x - 8, y: union.minY + textContainerOrigin.y - 3,
                      width: columnWidth + 16, height: union.height + 6)
    }

    fileprivate var washColor: CGColor {
        var color = palette.accent.withAlphaComponent(0.13).cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = palette.accent.withAlphaComponent(0.13).cgColor }
        return color
    }

    /// Reduce Motion: the wash alone, fading over the moved blocks.
    private func showWash(_ rect: NSRect) {
        guard !rect.isNull, rect.intersects(visibleRect) else { return }
        let vis = visibleRect
        let start = MoveMotion.now
        let state = MoveMotion(start: start)
        let overlay = beginMotion(vis)
        caretOverlay.isHidden = false
        let geometry = MoveGeometry(overlay: overlay.bounds.size, top: vis.minY, scale: window?.backingScaleFactor ?? 2)
        let layer = geometry.wash(rect, color: washColor)
        overlay.layer?.addSublayer(layer)
        let wash = MoveWash(start: start, from: 1, settled: true)
        geometry.fade(layer, wash)
        state.overlay = overlay
        outlining.moveMotion = state
        finishMove(state, landing: 0, end: wash.end, layers: [])
    }
}

/// Puts one press's motion together over the page: the slides, what they cover, the washes.
///
/// Everything is laid out first and drawn in `run`, once the press's frames are planned. A slide shows the
/// page as it was until it swaps to the page as it is; each bitmap holds a screen beyond what showed (see
/// `moveShot`). A long move (a section passing one taller than the window, the page gliding screens away)
/// would show more than that: it is cut once, at the swap, where everything jumps on toward where it lands
/// by the same share of the way left, so no stretch the bitmaps don't hold ever shows (see `plan`).
@MainActor
private final class MoveStage {
    unowned let view: TypeTextView
    let start: CFTimeInterval
    let state: MoveMotion
    let overlay: OutlineMotionView
    let geometry: MoveGeometry
    /// The page before the press (the same as `after` for a bump) and after it.
    let before: MoveShot
    let after: MoveShot
    private let unchanged: Bool
    /// The visible rect after the press: the overlay's place, and where the slides rest.
    private let visA: NSRect
    /// Everything slides in here; it glides with the page when the press scrolled.
    private let content = CALayer()
    /// The page gliding from where it showed at the press to where it was scrolled, if it was.
    private var glide: MoveSpring?
    private var slides: [Slide] = []
    private var washes: [(range: NSRange, slide: Int, from: CGFloat, settled: Bool)] = []
    /// Taken away when the blocks land (the washes stay to fade).
    private var landed: [CALayer] = []

    /// A band of the page sliding from where it was to where it is.
    private struct Slide {
        /// The blocks (nil: nothing the next press follows), where they rest, and where they draw then and now.
        var range: NSRange?
        var to: NSRect
        var paint: (from: NSRect, to: NSRect)
        /// What it shows until the swap (the page before, or what the last press showed) and after it.
        var first: MovePiece?
        var last: MovePiece?
        /// Where `first` rests, when it is the page before there (nil when it's carried over from the last press).
        var band: NSRect?
        var spring: MoveSpring
        var lifted: Bool
        /// Seconds into the press it swaps to `last` (0: it doesn't).
        var swap: CFTimeInterval = 0
    }

    /// `before` is the page before the press (nil when it didn't change), `visB` the visible rect then,
    /// `glide` the page still gliding from the last press; `also` are bands the slides need drawn, out to
    /// `reach` beyond what shows (a screen at most).
    init?(_ view: TypeTextView, before: MoveShot?, from visB: NSRect, glide: MoveSpring?, also: [NSRect], reach: CGFloat? = nil) {
        let visA = view.visibleRect
        // The page glides from where it showed to where it was scrolled, however far that is: a long glide
        // is cut short (see `plan`), never started nearer than where the page showed.
        let total = visA.minY - visB.minY + (glide?.offset ?? 0)
        let gliding = abs(total) > 0.25 || abs(glide?.velocity ?? 0) > 1
        let seen = gliding ? visA.union(visA.offsetBy(dx: 0, dy: -total)) : visA
        let near = reach.map { r in also.map { $0.intersection(seen.insetBy(dx: 0, dy: -r)) } } ?? also
        guard let after = view.moveShot(seen, also: near) else { return nil }
        self.view = view
        self.visA = visA
        self.after = after
        self.before = before ?? after
        unchanged = before == nil
        start = MoveMotion.now
        state = MoveMotion(start: start)
        overlay = view.beginMotion(visA)
        geometry = MoveGeometry(overlay: overlay.bounds.size, top: visA.minY, scale: view.window?.backingScaleFactor ?? 2)
        content.frame = overlay.bounds
        overlay.layer?.addSublayer(content)
        if gliding { self.glide = MoveSpring(start: start, offset: total, velocity: glide?.velocity ?? 0) }
    }

    /// Slides the blocks at `range` (nil: nothing the next press follows) from `from` (their lines in
    /// the page before) to `to`, or on from where `carried` has them. `paint` is where they draw, when
    /// that reaches past their lines (a table's outline). Returns the slide, for its wash; nil when
    /// nothing of it can be drawn.
    @discardableResult
    func slide(_ range: NSRange?, from: NSRect, to: NSRect, paint: (from: NSRect, to: NSRect)? = nil,
               carried track: MoveMotion.Carried.Track? = nil, push: CGFloat = 0, response: CFTimeInterval? = nil,
               lifted: Bool = false) -> Int? {
        let paint = paint ?? (from, to)
        let first: MovePiece?
        let band: NSRect?
        let spring: MoveSpring
        if let track {
            first = track.piece.moved(by: to.minY - track.band.minY, exact: track.piece.exact && track.band == to)
            band = nil
            spring = MoveSpring(start: start, offset: track.band.minY - to.minY + track.spring.offset,
                                velocity: track.spring.velocity + push, response: response ?? track.spring.response)
        } else {
            first = before.piece(paint.from)?.moved(by: to.minY - from.minY, exact: unchanged && from == to)
            band = paint.from.offsetBy(dx: 0, dy: to.minY - from.minY)
            spring = MoveSpring(start: start, offset: from.minY - to.minY, velocity: push, response: response ?? MoveSpring.response)
        }
        let last = first?.exact == true ? nil : after.piece(paint.to)
        guard first != nil || last != nil else { return nil }
        slides.append(Slide(range: range, to: to, paint: paint, first: first, last: last, band: band, spring: spring, lifted: lifted))
        return slides.count - 1
    }

    /// The accent wash over the blocks at `range`, riding on `slide`; `from` is how strong it shows now.
    func wash(_ range: NSRange, on slide: Int, from: CGFloat, settled: Bool) {
        washes.append((range, slide, from, settled))
    }

    /// Plans the frames, puts the layers up and lets them run.
    func run() {
        let cut = plan()
        if let cut {
            glide?.cut = (cut.frame, cut.scale)
            for k in slides.indices {
                slides[k].spring.cut = (cut.frame, cut.scale)
                if slides[k].first != nil && slides[k].last != nil { slides[k].swap = Double(cut.frame) / MoveSpring.rate }
            }
        } else {
            for k in slides.indices where slides[k].first != nil && slides[k].last != nil { slides[k].swap = slides[k].spring.fastest }
        }
        if let glide {
            // The whole page, over the page's colour, glides; the text view under it doesn't show. It is the page as
            // it is, or (where that holds too little of where the glide starts) as it was until the cut.
            let page = CALayer()
            page.frame = overlay.bounds
            page.backgroundColor = view.pageColor
            overlay.layer?.insertSublayer(page, below: content)
            landed.append(page)
            var images = [(after.whole, false)]
            if let cut, let early = cut.early { images = [(early.whole, true), (after.whole, false)] }
            for (piece, early) in images {
                let image = geometry.layer(piece)
                if images.count > 1 { geometry.show(image, start: start, until: Double(cut!.frame) / MoveSpring.rate, early: early) }
                content.addSublayer(image)
                landed.append(image)
            }
            geometry.slide(content, glide)
            state.scroll = glide
        }
        // What the slides draw is covered (the real text under it is already where it ends up).
        let covering = slides.flatMap { [$0.paint.from, $0.paint.to] }.filter { !$0.isNull }.map { geometry.cover($0, color: view.pageColor) }
        var lower: [CALayer] = [], upper: [CALayer] = []
        for s in slides {
            for (piece, early) in [(s.first, true), (s.last, false)] {
                guard let piece else { continue }
                let layer = geometry.layer(piece)
                if s.lifted { layer.backgroundColor = view.pageColor }
                geometry.slide(layer, s.spring)
                if s.swap > 0 { geometry.show(layer, start: start, until: s.swap, early: early) }
                if s.lifted { upper.append(layer) } else { lower.append(layer) }
            }
            if let range = s.range, let shown = s.first ?? s.last {
                state.tracks.append(.init(range: range, band: s.to, spring: s.spring, first: shown, last: s.swap > 0 ? s.last : nil,
                                          swap: start + s.swap, lifted: s.lifted))
            }
        }
        var washLayers: [CALayer] = []
        var washEnd: CFTimeInterval = 0
        for w in washes {
            let rect = view.washRect(w.range)
            guard !rect.isNull else { continue }
            let wash = MoveWash(start: start, from: w.from, settled: w.settled)
            let layer = geometry.wash(rect, color: view.washColor)
            geometry.slide(layer, slides[w.slide].spring)
            geometry.fade(layer, wash)
            washLayers.append(layer)
            washEnd = max(washEnd, wash.end)
            if let i = state.tracks.lastIndex(where: { $0.range == w.range }) { state.tracks[i].wash = wash }
        }
        for layer in covering + lower + upper + washLayers { content.addSublayer(layer) }
        landed += covering + lower + upper
        state.overlay = overlay
        view.outlining.moveMotion = state
        let springs = [glide].compactMap { $0 } + slides.map(\.spring)
        view.finishMove(state, landing: springs.map(\.duration).max() ?? 0, end: washEnd, layers: landed)
    }

    // MARK: Planning the frames

    /// Where the press is cut, if it must be: from `frame` on, everything shows `scale` of the way it still has
    /// to go, and the page glides on as it is (`early`: the page as it was, shown until then, where the page
    /// as it is holds too little of where the glide starts). Nil when every frame shows only what the bitmaps
    /// hold as it is (each slide swapping where it goes fastest).
    private func plan() -> (frame: Int, scale: CGFloat, early: MoveShot?)? {
        let frames = ([glide].compactMap { $0 } + slides.map(\.spring)).map(\.frames).max() ?? 1
        let scale = view.window?.backingScaleFactor ?? 2
        let slack = 1 / scale + 0.01
        /// Each spring's offset at every frame, worked out once.
        func offsets(_ s: MoveSpring?) -> [CGFloat] {
            guard let s else { return Array(repeating: 0, count: frames + 1) }
            let n = s.frames
            return (0...frames).map { $0 < n ? s.value(after: Double($0) / MoveSpring.rate).offset : 0 }
        }
        let page = offsets(glide)
        let own = slides.map { offsets($0.spring) }
        // What the covers hide of the page image (the slides draw there), as merged spans of y.
        var covered: [(CGFloat, CGFloat)] = []
        for r in slides.flatMap({ [$0.paint.from, $0.paint.to] }) where !r.isNull {
            covered.append((r.minY, r.maxY))
        }
        covered.sort { $0.0 < $1.0 }
        var merged: [(CGFloat, CGFloat)] = []
        for c in covered {
            if let last = merged.last, c.0 <= last.1 { merged[merged.count - 1].1 = max(last.1, c.1) } else { merged.append(c) }
        }
        /// Whether `piece` holds what shows of `band` (where it rests) with the page at `offset` from rest.
        func holds(_ piece: MovePiece, _ band: NSRect, _ offset: CGFloat) -> Bool {
            let lo = max(band.minY, visA.minY - offset), hi = min(band.maxY, visA.maxY - offset)
            return hi <= lo + slack || (piece.rect.minY <= lo + slack && piece.rect.maxY >= hi - slack)
        }
        /// Whether `image` holds what shows of the page outside the covers with it `offset` from rest.
        func pageHolds(_ image: MoveShot, _ offset: CGFloat) -> Bool {
            var lo = visA.minY - offset
            let hi = visA.maxY - offset
            for c in merged where c.1 > lo && c.0 < hi {
                if c.0 > lo + slack && !(image.rect.minY <= lo + slack && image.rect.maxY >= c.0 - slack) { return false }
                lo = max(lo, c.1)
            }
            return hi <= lo + slack || (image.rect.minY <= lo + slack && image.rect.maxY >= hi - slack)
        }
        /// Whether frame `i` shows only what the bitmaps hold, with the slides at `swap` and offsets after it times `k`.
        func shows(_ i: Int, swap: (Int) -> Int, k: CGFloat, image: MoveShot?) -> Bool {
            let p = page[i] * (i >= swap(-1) ? k : 1)
            if glide != nil, let image, !pageHolds(image, p) { return false }
            for (n, s) in slides.enumerated() {
                let late = i >= swap(n)
                let o = p + own[n][i] * (late ? k : 1)
                if late || s.first == nil, let last = s.last {
                    if !holds(last, s.paint.to, o) { return false }
                } else if let first = s.first, let band = s.band, !holds(first, band, o) {
                    return false
                }
            }
            return true
        }
        // As the slides would go uncut: each swaps where it goes fastest.
        let fastest = slides.map { s in s.first != nil && s.last != nil ? Int((s.spring.fastest * MoveSpring.rate).rounded()) : Int.max }
        let mainFastest = [glide].compactMap { $0 }.map { Int(($0.fastest * MoveSpring.rate).rounded()) }.first
            ?? fastest.filter { $0 < Int.max }.min() ?? 1
        if (0...frames).allSatisfy({ shows($0, swap: { $0 < 0 ? Int.max : fastest[$0] }, k: 1, image: after) }) { return nil }
        // The latest swap no later than where the motion goes fastest that the page as it was (or is) holds up to.
        let earlies: [(image: MoveShot, before: Bool)] = unchanged ? [(after, false)] : [(after, false), (before, true)]
        var cutFrame = 1, early: MoveShot?
        search: for f in stride(from: max(1, min(mainFastest, frames)), through: 1, by: -1) {
            for e in earlies where (0..<f).allSatisfy({ shows($0, swap: { _ in Int.max }, k: 1, image: e.image) }) {
                cutFrame = f
                early = e.before && glide != nil ? e.image : nil
                break search
            }
        }
        // The most of the way left that the page as it is holds, from the cut on.
        func fits(_ k: CGFloat) -> Bool { (cutFrame...frames).allSatisfy { shows($0, swap: { _ in cutFrame }, k: k, image: after) } }
        var lo: CGFloat = 0, hi: CGFloat = 1
        if fits(1) { lo = 1 } else {
            for _ in 0..<14 {
                let mid = (lo + hi) / 2
                if fits(mid) { lo = mid } else { hi = mid }
            }
        }
        return (cutFrame, lo, early)
    }
}

/// A bitmap of the page and where it was drawn (view coordinates, on whole pixels).
struct MoveShot {
    let image: CGImage
    let rect: NSRect

    var whole: MovePiece { MovePiece(image: image, rect: rect, exact: true) }

    /// The part under `band`, out to whole pixels.
    func piece(_ band: NSRect) -> MovePiece? {
        let px = CGFloat(image.height) / rect.height
        let y0 = max(0, ((band.minY - rect.minY) * px).rounded(.down))
        let y1 = min(CGFloat(image.height), ((band.maxY - rect.minY) * px).rounded(.up))
        guard y1 > y0, let crop = image.cropping(to: CGRect(x: 0, y: y0, width: CGFloat(image.width), height: y1 - y0)) else { return nil }
        return MovePiece(image: crop, rect: NSRect(x: rect.minX, y: rect.minY + y0 / px, width: rect.width, height: (y1 - y0) / px), exact: true)
    }
}

/// A bitmap of part of the page and where it sits when its blocks are at rest.
struct MovePiece {
    let image: CGImage
    var rect: NSRect
    /// It is the page as it now is there (taking it away for the real text changes nothing).
    var exact: Bool

    func moved(by dy: CGFloat, exact: Bool) -> MovePiece {
        MovePiece(image: image, rect: rect.offsetBy(dx: 0, dy: dy), exact: exact && abs(dy) < 0.001)
    }
}

/// A running move's motion: each block's slide, so the next press carries on from it.
@MainActor
final class MoveMotion {
    struct Track {
        /// The blocks, in the text as it is after the move, and where they rest.
        var range: NSRange
        var band: NSRect
        var spring: MoveSpring
        /// What they show: `first` until `swap`, then `last`.
        var first: MovePiece
        var last: MovePiece?
        var swap: CFTimeInterval
        /// Drawn on the page's colour, over the other slides (the blocks being moved).
        var lifted = false
        var wash: MoveWash?

        func piece(at time: CFTimeInterval) -> MovePiece {
            if let last, MoveSpring.frame(time, since: swap) >= 0 { return last }
            return first
        }
    }

    let start: CFTimeInterval
    weak var overlay: OutlineMotionView?
    var tracks: [Track] = []
    /// The page gliding to where it was scrolled to keep the moved blocks in view.
    var scroll: MoveSpring?
    var observer: NSObjectProtocol?

    /// A running move picked up by the next press: each block where it shows, as it shows.
    struct Carried {
        struct Track {
            var range: NSRange
            var band: NSRect
            /// Restarted at the press, from where the blocks show.
            var spring: MoveSpring
            var piece: MovePiece
            var lifted: Bool
            /// How strong its wash shows, if it has one.
            var wash: CGFloat?
        }

        var tracks: [Track] = []
        var scroll: MoveSpring?

        func track(_ range: NSRange) -> Track? { tracks.first { $0.range == range } }
    }

    init(start: CFTimeInterval) { self.start = start }

    /// The time motion is measured in (tests replay a held key at exact intervals).
    static var clock: () -> CFTimeInterval = { CACurrentMediaTime() }
    static var now: CFTimeInterval { clock() }

    func stopObserving() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

/// A critically damped spring taking an offset (points, down positive) to zero: where it is and how
/// fast it goes at any time, so a slide can be taken over midway without a jump or a jolt.
struct MoveSpring {
    /// The slide's perceptual duration, and the bump's (snappier).
    static let response: CFTimeInterval = 0.34
    static let bumpResponse: CFTimeInterval = 0.26
    /// How hard a bump pushes the blocks toward the edge (points per second): about 5 points out.
    static let bump: CGFloat = bumpReach * 2 * .pi / CGFloat(bumpResponse) * CGFloat(M_E)
    static let bumpReach: CGFloat = 5
    /// Slides are drawn a frame at a time, this many a second, on whole pixels.
    static let rate: Double = 120

    var start: CFTimeInterval
    var offset: CGFloat
    var velocity: CGFloat
    var response: CFTimeInterval = MoveSpring.response
    /// From this frame on, it shows `scale` of where the spring is (a long move cut short, see MoveStage).
    var cut: (frame: Int, scale: CGFloat)?

    private var omega: Double { 2 * .pi / response }

    /// The frame showing at `time`, counted from `start` (negative before it).
    static func frame(_ time: CFTimeInterval, since start: CFTimeInterval) -> Int {
        Int(((time - start) * rate + 1e-6).rounded(.down))
    }

    /// The offset and velocity `t` seconds after `start`.
    func value(after t: CFTimeInterval) -> (offset: CGFloat, velocity: CGFloat) {
        let t = max(0, t)
        let w = omega, x0 = Double(offset), v0 = Double(velocity)
        // x(t) = (x0 + (v0 + w x0) t) e^(-w t)
        let b = v0 + w * x0
        let e = exp(-w * t)
        return (CGFloat((x0 + b * t) * e), CGFloat((b - w * (x0 + b * t)) * e))
    }

    /// Where frame `i` shows the blocks and how fast they go (at rest from frame `frames` on), cut short from `cut` on.
    func drawn(_ i: Int, frames n: Int? = nil) -> (offset: CGFloat, velocity: CGFloat) {
        guard i < (n ?? frames) else { return (0, 0) }
        let v = value(after: Double(max(0, i)) / MoveSpring.rate)
        guard let cut, i >= cut.frame else { return v }
        return (v.offset * cut.scale, v.velocity * cut.scale)
    }

    /// The motion as it shows at `time` (a frame at a time), restarted there.
    func shown(at time: CFTimeInterval) -> MoveSpring {
        let v = drawn(MoveSpring.frame(time, since: start))
        return MoveSpring(start: time, offset: v.offset, velocity: v.velocity, response: response)
    }

    /// How long until it is within a hundredth of a point of rest.
    var duration: CFTimeInterval {
        guard abs(offset) > 0.01 || abs(velocity) > 0.01 else { return 0 }
        var t = 0.0
        while t < 3 {
            t += 1.0 / 240
            let v = value(after: t)
            if abs(v.offset) < 0.01 && abs(v.velocity) < 0.5 { return t }
        }
        return t
    }

    /// The frames it is drawn in (the last at rest).
    var frames: Int { max(1, Int((duration * MoveSpring.rate).rounded(.up))) }

    /// When it goes fastest (a frame in at the soonest): where a slice can change bitmaps unseen.
    var fastest: CFTimeInterval {
        var best = 1, top: CGFloat = -1
        for i in 1...frames {
            let v = abs(value(after: Double(i) / MoveSpring.rate).velocity)
            if v > top { top = v; best = i }
        }
        return Double(best) / MoveSpring.rate
    }
}

/// The wash's strength over time: up to full while the blocks travel, then a slow fade.
struct MoveWash {
    var start: CFTimeInterval
    /// Its strength when it starts (a wash already showing carries on from where it is).
    var from: CGFloat
    /// The blocks are where they stay (a bump, Reduce Motion): the fade starts at once.
    var settled = false

    static let rise: CFTimeInterval = 0.1
    static let hold: CFTimeInterval = 0.26
    static let fade: CFTimeInterval = 0.5

    var fadeStart: CFTimeInterval { settled ? 0.12 : MoveWash.hold }
    var end: CFTimeInterval { fadeStart + MoveWash.fade }

    func opacity(at time: CFTimeInterval) -> CGFloat {
        let t = max(0, time - start)
        if t < MoveWash.rise && !settled { return from + (1 - from) * CGFloat(1 - pow(1 - t / MoveWash.rise, 2)) }
        let top: CGFloat = settled ? from : 1
        if t < fadeStart { return top }
        let f = min(1, (t - fadeStart) / MoveWash.fade)
        return top * CGFloat(1 - f * f)
    }

    /// Its strength a frame apart, from the start to the end.
    func samples() -> [CGFloat] {
        let n = Int((end * MoveSpring.rate).rounded(.up))
        return (0...n).map { opacity(at: start + Double($0) / MoveSpring.rate) }
    }
}

/// Builds the layers of a move's motion: bands of the page given by where they are in the text view
/// (top down), placed in the overlay (whose layer counts from the bottom) and kept on whole pixels.
@MainActor
struct MoveGeometry {
    /// The overlay's size, where its top is in the text view, and pixels per point.
    let overlay: CGSize
    let top: CGFloat
    let scale: CGFloat

    /// A layer frame for a band from `y` (text view coordinates) `h` tall.
    func frame(_ y: CGFloat, _ h: CGFloat, x: CGFloat = 0, width w: CGFloat? = nil) -> CGRect {
        CGRect(x: x, y: overlay.height - (y - top) - h, width: w ?? overlay.width, height: h)
    }

    /// Page colour over `rect`, out to whole pixels so no hairline of the text under it shows.
    func cover(_ rect: NSRect, color: CGColor) -> CALayer {
        let l = CALayer()
        let y0 = ((rect.minY - top) * scale).rounded(.down) / scale + top
        let y1 = ((rect.maxY - top) * scale).rounded(.up) / scale + top
        l.frame = frame(y0, y1 - y0)
        l.backgroundColor = color
        return l
    }

    /// A bitmap of the page, where its blocks rest.
    func layer(_ piece: MovePiece) -> CALayer {
        let l = CALayer()
        l.frame = frame(piece.rect.minY, piece.rect.height, x: piece.rect.minX, width: piece.rect.width)
        l.contents = piece.image
        l.contentsScale = CGFloat(piece.image.height) / piece.rect.height
        l.contentsGravity = .resize
        return l
    }

    func wash(_ rect: NSRect, color: CGColor) -> CALayer {
        let l = CALayer()
        guard !rect.isNull else { return l }
        l.frame = frame(rect.minY, rect.height, x: rect.minX, width: rect.width)
        l.backgroundColor = color
        l.cornerRadius = 7
        l.cornerCurve = .continuous
        return l
    }

    /// Moves `layer` by the spring's offset, a frame at a time, its top on whole pixels all the way.
    func slide(_ layer: CALayer, _ spring: MoveSpring) {
        let n = spring.frames
        let minY = layer.frame.minY, half = layer.frame.height / 2
        let values = (0...n).map { i -> CGFloat in
            let offset = spring.drawn(i, frames: n).offset
            // Down the page is down the layer's y.
            return ((minY - offset) * scale).rounded() / scale + half
        }
        guard values.contains(where: { abs($0 - layer.position.y) > 0.001 }) else { return }
        let a = CAKeyframeAnimation(keyPath: "position.y")
        a.values = values
        a.calculationMode = .discrete
        a.duration = Double(n + 1) / MoveSpring.rate
        a.beginTime = layer.convertTime(spring.start, from: nil)
        a.fillMode = .backwards
        layer.add(a, forKey: "slide")
    }

    /// Shows `layer` only for `until` seconds from `start` (`early`), or only after.
    func show(_ layer: CALayer, start: CFTimeInterval, until: CFTimeInterval, early: Bool) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = early ? 1 : 0
        a.toValue = a.fromValue
        a.duration = until
        a.beginTime = layer.convertTime(start, from: nil)
        a.fillMode = .backwards
        layer.opacity = early ? 0 : 1
        layer.add(a, forKey: "swap")
    }

    func fade(_ layer: CALayer, _ wash: MoveWash) {
        let a = CAKeyframeAnimation(keyPath: "opacity")
        let samples = wash.samples()
        a.values = samples.map { Float($0) }
        a.duration = Double(samples.count - 1) / MoveSpring.rate
        a.beginTime = layer.convertTime(wash.start, from: nil)
        a.fillMode = .backwards
        layer.opacity = 0
        layer.add(a, forKey: "wash")
    }
}
