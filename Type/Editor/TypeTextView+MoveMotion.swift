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
        // Images, diagrams and boards are placed after an edit; the bitmaps need them where they go.
        layoutImageViews()
        keepOnScreen(band(move.moved))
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
        if let spring = stage.slide(move.neighbour, from: oldOther, to: other, paint: (oldOtherPaint, otherPaint),
                                    carried: passed, lifted: passed?.lifted ?? false),
           let wash = passed?.wash {
            stage.wash(move.neighbour, spring, from: wash, settled: true)
        }
        // The moved blocks pass over their neighbour, on the page's colour, with the wash riding on them.
        let mover = carried.track(move.oldMoved)
        if let spring = stage.slide(move.moved, from: oldMoved, to: moved, paint: (oldMovedPaint, movedPaint), carried: mover, lifted: true) {
            stage.wash(move.moved, spring, from: mover?.wash ?? 0, settled: false)
        }
        stage.run()
    }

    /// At the top or bottom nothing moves: the blocks nudge toward the edge and settle back.
    func bumpBlocks(_ range: NSRange?, direction: BlockMover.Direction) {
        let carried = carriedMoveMotion()
        finishOutlineMotion()
        guard let range, window != nil else { return }
        let visB = visibleRect
        keepOnScreen(band(range))
        guard !Motion.reduced else { return }
        let rect = band(range), paint = paintBand(range)
        guard !rect.isNull, let stage = MoveStage(self, before: nil, from: visB, glide: carried.scroll, also: [paint]) else { return }
        for track in carried.tracks where track.range != range { settle(track, on: stage) }
        // A push toward the edge, from wherever the blocks are (a held key brings them in still moving).
        let track = carried.track(range)
        let push = MoveSpring.bump * (direction == .up ? -1 : 1)
        if let spring = stage.slide(range, from: rect, to: rect, paint: (paint, paint), carried: track, push: push,
                                    response: MoveSpring.bumpResponse, lifted: track?.lifted ?? false),
           let wash = track?.wash {
            // The wash of the move that brought the blocks here goes on fading with them.
            stage.wash(range, spring, from: wash, settled: true)
        }
        stage.run()
    }

    // MARK: Pieces

    /// A block still settling from the last press, left to settle where it is.
    private func settle(_ track: MoveMotion.Carried.Track, on stage: MoveStage) {
        let rest = band(track.range), paint = paintBand(track.range)
        guard !rest.isNull, let spring = stage.slide(track.range, from: track.band, to: rest, paint: (paint, paint),
                                                     carried: track, lifted: track.lifted) else { return }
        if let wash = track.wash { stage.wash(track.range, spring, from: wash, settled: true) }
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

    /// Scrolls so `rect` (the moved blocks) shows, with some room around it.
    private func keepOnScreen(_ rect: NSRect) {
        guard !rect.isNull, let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let vis = visibleRect
        let top = vis.minY + scroll.contentInsets.top, bottom = vis.maxY - scroll.contentInsets.bottom
        let room = min(48, max(0, (bottom - top - rect.height) / 2))
        var y = clip.bounds.origin.y
        if rect.minY < top + 4 || rect.height > bottom - top {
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
    /// Everything slides in here; it glides with the page when the press scrolled.
    private let content = CALayer()
    private var springs: [MoveSpring] = []
    private var covers: [NSRect] = []
    private var lower: [CALayer] = [], upper: [CALayer] = [], washes: [CALayer] = []
    /// Taken away when the blocks land (the washes stay to fade).
    private var landed: [CALayer] = []
    private var washEnd: CFTimeInterval = 0

    /// `before` is the page before the press (nil when it didn't change), `visB` the visible rect then,
    /// `glide` the page still gliding from the last press; `also` are bands the slides need drawn.
    init?(_ view: TypeTextView, before: MoveShot?, from visB: NSRect, glide: MoveSpring?, also: [NSRect]) {
        let visA = view.visibleRect
        // The page glides from where it showed to where it was scrolled (a screen at most).
        let scrolled = max(-visA.height, min(visA.height, visA.minY - visB.minY))
        let total = scrolled + (glide?.offset ?? 0)
        let gliding = abs(total) > 0.25 || abs(glide?.velocity ?? 0) > 1
        let seen = gliding ? visA.union(visA.offsetBy(dx: 0, dy: -total)) : visA
        guard let after = view.moveShot(seen, also: also) else { return nil }
        self.view = view
        self.after = after
        self.before = before ?? after
        unchanged = before == nil
        start = MoveMotion.now
        state = MoveMotion(start: start)
        overlay = view.beginMotion(visA)
        geometry = MoveGeometry(overlay: overlay.bounds.size, top: visA.minY, scale: view.window?.backingScaleFactor ?? 2)
        content.frame = overlay.bounds
        overlay.layer?.addSublayer(content)
        if gliding {
            // The whole page, over the page's colour, glides; the text view under it doesn't show.
            let page = CALayer()
            page.frame = overlay.bounds
            page.backgroundColor = view.pageColor
            overlay.layer?.insertSublayer(page, below: content)
            let image = geometry.layer(after.whole)
            content.addSublayer(image)
            landed += [page, image]
            let spring = MoveSpring(start: start, offset: total, velocity: glide?.velocity ?? 0)
            geometry.slide(content, spring)
            state.scroll = spring
            springs.append(spring)
        }
    }

    /// Slides the blocks at `range` (nil: nothing the next press follows) from `from` (their lines in
    /// the page before) to `to`, or on from where `carried` has them. `paint` is where they draw, when
    /// that reaches past their lines (a table's outline). Returns the spring they follow.
    @discardableResult
    func slide(_ range: NSRange?, from: NSRect, to: NSRect, paint: (from: NSRect, to: NSRect)? = nil,
               carried track: MoveMotion.Carried.Track? = nil, push: CGFloat = 0, response: CFTimeInterval? = nil,
               lifted: Bool = false) -> MoveSpring? {
        let paint = paint ?? (from, to)
        let first: MovePiece?
        let spring: MoveSpring
        if let track {
            first = track.piece.moved(by: to.minY - track.band.minY, exact: track.piece.exact && track.band == to)
            spring = MoveSpring(start: start, offset: track.band.minY - to.minY + track.spring.offset,
                                velocity: track.spring.velocity + push, response: response ?? track.spring.response)
        } else {
            first = before.piece(paint.from)?.moved(by: to.minY - from.minY, exact: unchanged && from == to)
            spring = MoveSpring(start: start, offset: from.minY - to.minY, velocity: push, response: response ?? MoveSpring.response)
        }
        let last = first?.exact == true ? nil : after.piece(paint.to)
        guard let shown = first ?? last else { return nil }
        // Drawn as the page was until it goes fastest, then as the page is.
        let swap = first != nil && last != nil ? spring.fastest : 0
        for (piece, early) in [(first, true), (last, false)] {
            guard let piece else { continue }
            let layer = geometry.layer(piece)
            if lifted { layer.backgroundColor = view.pageColor }
            geometry.slide(layer, spring)
            if swap > 0 { geometry.show(layer, start: start, until: swap, early: early) }
            if lifted { upper.append(layer) } else { lower.append(layer) }
        }
        covers += [paint.from, paint.to]
        springs.append(spring)
        if let range {
            state.tracks.append(.init(range: range, band: to, spring: spring, first: shown, last: swap > 0 ? last : nil,
                                      swap: start + swap, lifted: lifted))
        }
        return spring
    }

    /// The accent wash over the blocks at `range`, riding on their spring; `from` is how strong it shows now.
    func wash(_ range: NSRange, _ spring: MoveSpring, from: CGFloat, settled: Bool) {
        let rect = view.washRect(range)
        guard !rect.isNull else { return }
        let wash = MoveWash(start: start, from: from, settled: settled)
        let layer = geometry.wash(rect, color: view.washColor)
        geometry.slide(layer, spring)
        geometry.fade(layer, wash)
        washes.append(layer)
        washEnd = max(washEnd, wash.end)
        if let i = state.tracks.lastIndex(where: { $0.range == range }) { state.tracks[i].wash = wash }
    }

    /// Puts the layers up and lets them run.
    func run() {
        // What the slides draw is covered (the real text under it is already where it ends up).
        let covering = covers.filter { !$0.isNull }.map { geometry.cover($0, color: view.pageColor) }
        for layer in covering + lower + upper + washes { content.addSublayer(layer) }
        landed += covering + lower + upper
        state.overlay = overlay
        view.outlining.moveMotion = state
        view.finishMove(state, landing: springs.map(\.duration).max() ?? 0, end: washEnd, layers: landed)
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
    static let bump: CGFloat = 5 * 2 * .pi / CGFloat(bumpResponse) * CGFloat(M_E)
    /// Slides are drawn a frame at a time, this many a second, on whole pixels.
    static let rate: Double = 120

    var start: CFTimeInterval
    var offset: CGFloat
    var velocity: CGFloat
    var response: CFTimeInterval = MoveSpring.response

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

    /// The motion as it shows at `time` (a frame at a time), restarted there.
    func shown(at time: CFTimeInterval) -> MoveSpring {
        let frame = MoveSpring.frame(time, since: start)
        let v = frame >= frames ? (offset: CGFloat(0), velocity: CGFloat(0)) : value(after: Double(max(0, frame)) / MoveSpring.rate)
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
            let offset = i < n ? spring.value(after: Double(i) / MoveSpring.rate).offset : 0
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
