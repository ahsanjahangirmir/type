import AppKit
import SwiftUI

/// Dragging cards and columns: our own drag, not the system's. The lifted copy follows the
/// pointer, the cards around its landing place part to make room, the board scrolls near its
/// edges, and on release the copy settles into the gap before the page changes. Esc sends it home.
extension BoardController {
    /// The spring the gap opens and the copy settles with.
    static let partSpring = Animation.spring(response: 0.3, dampingFraction: 0.82)
    /// Within this distance of the board's left or right edge a drag scrolls it.
    static let edgeZone: CGFloat = 64

    // MARK: Cards

    func beginCardDrag(_ card: BoardCard, at point: CGPoint) {
        guard drag == nil, let board, let place = board.card(holding: card.item.line) else { return }
        let id = id(ofLine: card.item.line)
        guard let frame = cardFrames[id] else { return }
        commitEditingIfNeeded()
        let content = CGPoint(x: point.x + scrollX, y: point.y)
        let d = BoardDrag(kind: .card, id: id, origin: frame,
                          grab: CGSize(width: content.x - frame.minX, height: content.y - frame.minY),
                          pointer: point, column: place.column, index: place.index)
        withAnimation(Self.partSpring) { drag = d }
        startDragSupport()
    }

    func moveDrag(to point: CGPoint) {
        guard var d = drag, !d.settling else { return }
        d.pointer = point
        switch d.kind {
        case .card: (d.column, d.index) = cardTarget(for: d)
        case .column: d.index = columnTarget(for: d)
        }
        if d.column != drag?.column || d.index != drag?.index {
            withAnimation(Self.partSpring) { drag = d }
        } else {
            drag = d
        }
    }

    /// Where a dragged card would land: the column under its centre, and its place among the others there.
    private func cardTarget(for d: BoardDrag) -> (Int, Int) {
        guard let board else { return (d.column, d.index) }
        let centre = CGPoint(x: d.pointer.x + scrollX - d.grab.width + d.origin.width / 2,
                             y: d.pointer.y - d.grab.height + d.origin.height / 2)
        var column = d.column
        var best = CGFloat.infinity
        for (i, c) in board.columns.enumerated() {
            guard let f = columnFrames[id(ofLine: c.title.line)] else { continue }
            if collapsedColumns.contains(id(ofLine: c.title.line)) { continue }
            let distance = centre.x < f.minX ? f.minX - centre.x : centre.x > f.maxX ? centre.x - f.maxX : 0
            if distance < best { best = distance; column = i }
        }
        let others = board.columns[column].cards.filter { id(ofLine: $0.item.line) != d.id }
        // Frames after the open gap sit lower by the gap: measure as if it were closed.
        let shift = d.origin.height + BoardMetrics.cardSpacing
        var index = 0
        for (i, card) in others.enumerated() {
            guard let f = cardFrames[id(ofLine: card.item.line)] else { continue }
            let mid = (column == d.column && i >= d.index) ? f.midY - shift : f.midY
            if centre.y > mid { index = i + 1 }
        }
        return (column, index)
    }

    /// Where a dragged column would land, among the other columns.
    private func columnTarget(for d: BoardDrag) -> Int {
        guard let board else { return d.index }
        let centre = d.pointer.x + scrollX - d.grab.width + d.origin.width / 2
        let others = board.columns.filter { id(ofLine: $0.title.line) != d.id }
        let shift = d.origin.width
        var index = 0
        for (i, c) in others.enumerated() {
            guard let f = columnFrames[id(ofLine: c.title.line)] else { continue }
            let mid = i >= d.index ? f.midX - shift : f.midX
            if centre > mid { index = i + 1 }
        }
        return index
    }

    /// Release: the copy settles into the gap, then the page changes (one undoable edit).
    func endDrag() {
        guard var d = drag, !d.settling, let board else { return }
        stopDragSupport()
        let change: BoardChange?
        let line = line(ofID: d.id) ?? -1
        switch d.kind {
        case .card: change = board.movingCard(line: line, toColumn: d.column, index: d.index)
        case .column:
            let from = board.columns.firstIndex { id(ofLine: $0.title.line) == d.id } ?? 0
            change = board.movingColumn(from: from, to: d.index)
        }
        let base = source
        d.settling = true
        d.settleFrame = gapFrame.map { $0.offsetBy(dx: -scrollX, dy: 0) }
        withAnimation(Self.partSpring) { drag = d }
        finishSettling(after: Motion.reduced ? 0.12 : 0.26) { [weak self] in
            guard let self else { return }
            self.justDropped = d.id
            self.apply(change, action: d.kind == .card ? "Move Card" : "Move Column", from: base)
        }
    }

    /// Esc: the copy goes back where it came from and nothing changes.
    func cancelDrag() {
        guard var d = drag, !d.settling, let board else { return }
        stopDragSupport()
        dragSpent = NSEvent.pressedMouseButtons & 1 != 0
        if d.kind == .card, let line = line(ofID: d.id), let place = board.card(holding: line) {
            d.column = place.column
            d.index = place.index
        } else if d.kind == .column {
            d.index = board.columns.firstIndex { id(ofLine: $0.title.line) == d.id } ?? d.index
        }
        d.settling = true
        d.settleFrame = d.origin.offsetBy(dx: -scrollX, dy: 0)
        withAnimation(Self.partSpring) { drag = d }
        finishSettling(after: Motion.reduced ? 0.12 : 0.28) {}
    }

    private func finishSettling(after delay: Double, _ body: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                body()
                self.drag = nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.justDropped = nil }
        }
    }

    // MARK: Columns

    func beginColumnDrag(_ column: BoardColumn, at point: CGPoint) {
        guard drag == nil, let board, let index = board.columns.firstIndex(of: column) else { return }
        let id = id(ofLine: column.title.line)
        guard let frame = columnFrames[id] else { return }
        commitEditingIfNeeded()
        let content = CGPoint(x: point.x + scrollX, y: point.y)
        let d = BoardDrag(kind: .column, id: id, origin: frame,
                          grab: CGSize(width: content.x - frame.minX, height: content.y - frame.minY),
                          pointer: point, column: index, index: index)
        withAnimation(Self.partSpring) { drag = d }
        startDragSupport()
    }

    // MARK: Edge scrolling and Esc

    /// The gesture that begins a drag belongs to the card or column it lifts, and that view leaves
    /// the list as the drag begins (the lifted copy stands in for it), which can end the gesture
    /// without a word. So the drag follows the mouse itself: each move carries the copy, and the
    /// release drops it (or, after Esc, lets the next drag begin).
    func handleDragMouse(_ type: NSEvent.EventType, windowLocation: CGPoint) {
        switch type {
        case .leftMouseDragged:
            guard let d = drag, !d.settling, let a = dragAnchor else { return }
            moveDrag(to: CGPoint(x: a.board.x + windowLocation.x - a.window.x, y: a.board.y - (windowLocation.y - a.window.y)))
        case .leftMouseUp:
            dragSupport.removeMouse()
            dragAnchor = nil
            dragSpent = false
            if let d = drag, !d.settling { endDrag() }
        default:
            break
        }
    }

    /// The gesture saw the pointer at `point`: the mouse monitor measures from here.
    func noteDragPointer(_ point: CGPoint) {
        guard let event = NSApp.currentEvent, event.type == .leftMouseDragged || event.type == .leftMouseDown else { return }
        dragAnchor = (point, event.locationInWindow)
    }

    private func startDragSupport() {
        let support = dragSupport
        support.tearDown()
        // Each holds the controller weakly; one that finds it gone takes everything down.
        support.mouse = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return support.tearDown() }
                self.handleDragMouse(event.type, windowLocation: event.locationInWindow)
            }
            return event
        }
        NSCursor.closedHand.push()
        support.cursorPushed = true
        support.esc = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { support.tearDown(); return event }
                guard event.keyCode == 53, self.drag != nil else { return event }
                self.cancelDrag()
                return nil
            }
        }
        support.timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return support.tearDown() }
                self.edgeScroll()
            }
        }
    }

    private func stopDragSupport() { dragSupport.stop() }

    /// Near the board's left or right edge, scroll toward it: faster the closer the pointer is.
    private func edgeScroll() {
        guard let d = drag, !d.settling, contentWidth > visibleWidth else { return }
        let x = d.pointer.x
        var speed: CGFloat = 0
        if x < Self.edgeZone { speed = -(Self.edgeZone - x) / Self.edgeZone }
        if x > visibleWidth - Self.edgeZone { speed = (x - (visibleWidth - Self.edgeZone)) / Self.edgeZone }
        guard speed != 0 else { return }
        let step = max(-1, min(1, speed)) * 14
        let target = max(0, min(contentWidth - visibleWidth, scrollX + step))
        guard abs(target - scrollX) > 0.5 else { return }
        scrollPosition.scrollTo(x: target)
        scrollX = target
        moveDrag(to: d.pointer)
    }

    private func commitEditingIfNeeded() {
        if editingID != nil { NSApp.keyWindow?.makeFirstResponder(host?.textView) }
    }
}

/// What a board drag installs, held apart from its controller so that a controller freed mid-drag
/// (its board deleted, the page closed) still has it all taken down by the next event or tick.
@MainActor
final class DragSupport {
    var mouse: Any?
    var esc: Any?
    var timer: Timer?
    var cursorPushed = false

    func removeMouse() {
        if let mouse { NSEvent.removeMonitor(mouse) }
        mouse = nil
    }

    /// Everything but the mouse monitor, which stays until the release.
    func stop() {
        if cursorPushed { NSCursor.pop() }
        cursorPushed = false
        if let esc { NSEvent.removeMonitor(esc) }
        esc = nil
        timer?.invalidate()
        timer = nil
    }

    func tearDown() {
        removeMouse()
        stop()
    }
}
