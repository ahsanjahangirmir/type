import AppKit
import SwiftUI

/// Dragging cards and columns: our own drag, not the system's. A copy lifts off the board and
/// follows the pointer while the item itself, hidden, holds its landing place (so the cards around
/// it part to make room and close behind it). The board scrolls near its edges. On release the
/// page changes at once, with the item already where it was shown landing, and the copy glides
/// into it; Esc sends the copy home instead.
extension BoardController {
    /// The spring the cards part with.
    static let partSpring = Animation.spring(response: 0.3, dampingFraction: 0.82)
    /// How a copy lifts off.
    static let liftSpring = Animation.spring(response: 0.24, dampingFraction: 0.72)
    /// Within this distance of the board's left or right edge a drag scrolls it.
    static let edgeZone: CGFloat = 64

    // MARK: Starting

    func beginCardDrag(id: Int, at point: CGPoint) {
        guard drag == nil, let board, let item = board.item(withID: id), let place = board.card(holding: item.line),
              place.card.item.uid == id, let frame = cardFrames[id] else { return }
        beginDrag(BoardDrag(kind: .card, id: id, origin: frame, grab: grab(point, in: frame), column: place.column, index: place.index),
                  at: point)
    }

    func beginColumnDrag(id: Int, at point: CGPoint) {
        guard drag == nil, let board, let index = board.columns.firstIndex(where: { $0.title.uid == id }),
              let frame = columnFrames[id] else { return }
        beginDrag(BoardDrag(kind: .column, id: id, origin: frame, grab: grab(point, in: frame), column: index, index: index), at: point)
    }

    /// Where in the item (content space) the pointer (board space) took hold of it.
    private func grab(_ point: CGPoint, in frame: CGRect) -> CGSize {
        CGSize(width: point.x + scrollX - frame.minX, height: point.y - frame.minY)
    }

    private func beginDrag(_ d: BoardDrag, at point: CGPoint) {
        commitEditingIfNeeded()
        // Still flying from an earlier move: it's taken from where it is now.
        let from = floaters[d.id]?.frame
        flights[d.id] = nil
        dragPointer = point
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            drag = d
            floaters[d.id] = BoardFloater(id: d.id, kind: d.kind == .card ? .card : .column,
                                          frame: from ?? d.origin.offsetBy(dx: -scrollX, dy: 0), lift: 0)
            floating.insert(d.id)
        }
        withAnimation(Motion.reduced ? nil : Self.liftSpring) {
            floaters[d.id]?.lift = 1
            floaters[d.id]?.frame.origin = copyOrigin(for: d)
        }
        startDragSupport()
    }

    /// Where the copy is drawn for the pointer now (board space).
    private func copyOrigin(for d: BoardDrag) -> CGPoint {
        CGPoint(x: dragPointer.x - d.grab.width, y: dragPointer.y - d.grab.height)
    }

    // MARK: Moving

    func moveDrag(to point: CGPoint) {
        guard var d = drag else { return }
        dragPointer = point
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { floaters[d.id]?.frame.origin = copyOrigin(for: d) }
        switch d.kind {
        case .card: (d.column, d.index) = cardTarget(for: d)
        case .column: d.index = columnTarget(for: d)
        }
        guard d != drag else { return }
        withAnimation(Motion.reduced ? nil : Self.partSpring) { drag = d }
    }

    /// Where a dragged card would land: the column under its middle (a collapsed one takes it at
    /// its top), and there the slot whose top is nearest the copy's, so the place shown for it is
    /// the one under it.
    private func cardTarget(for d: BoardDrag) -> (Int, Int) {
        guard let board else { return (d.column, d.index) }
        let copy = CGRect(x: dragPointer.x + scrollX - d.grab.width, y: dragPointer.y - d.grab.height,
                          width: d.origin.width, height: d.origin.height)
        var column = d.column
        var best = CGFloat.infinity
        for (i, c) in board.columns.enumerated() {
            guard let f = columnFrames[c.title.uid] else { continue }
            let x = copy.midX
            let distance = x < f.minX ? f.minX - x : x > f.maxX ? x - f.maxX : 0
            if distance < best { best = distance; column = i }
        }
        let columnID = board.columns[column].title.uid
        if collapsedColumns.contains(columnID) { return (column, 0) }
        // The hidden card holds its place in the column it's over: the cards after it sit lower by
        // its height, so measure them as if it weren't there.
        let shift = (cardFrames[d.id]?.height ?? d.origin.height) + BoardMetrics.cardSpacing
        let others = board.columns[column].cards.filter { $0.item.uid != d.id }
        var closed: [CGRect] = []
        for (i, card) in others.enumerated() {
            guard let f = cardFrames[card.item.uid] else { return (column, d.column == column ? d.index : 0) }
            closed.append(column == d.column && i >= d.index ? f.offsetBy(dx: 0, dy: -shift) : f)
        }
        let top = closed.first?.minY ?? (columnFrames[columnID].map { $0.minY + BoardMetrics.headerHeight + 2 } ?? 0)
        let tops = [top] + closed.map { $0.maxY + BoardMetrics.cardSpacing }
        let index = tops.indices.min { abs(tops[$0] - copy.minY) < abs(tops[$1] - copy.minY) } ?? 0
        return (column, index)
    }

    /// Where a dragged column would land, among the other columns: the slot whose left edge is
    /// nearest the copy's.
    private func columnTarget(for d: BoardDrag) -> Int {
        guard let board else { return d.index }
        let left = dragPointer.x + scrollX - d.grab.width
        let others = board.columns.filter { $0.title.uid != d.id }
        let shift = columnFrames[d.id]?.width ?? d.origin.width
        var closed: [CGRect] = []
        for (i, c) in others.enumerated() {
            guard let f = columnFrames[c.title.uid] else { return d.index }
            closed.append(i >= d.index ? f.offsetBy(dx: -shift, dy: 0) : f)
        }
        let lefts = [closed.first?.minX ?? 0] + closed.map(\.maxX)
        return lefts.indices.min { abs(lefts[$0] - left) < abs(lefts[$1] - left) } ?? d.index
    }

    // MARK: Ending

    /// Release: the page changes now (one undoable edit), the item already in the place shown for
    /// it, and the copy glides into it.
    func endDrag() {
        guard let d = drag, let board, let item = board.item(withID: d.id) else { return }
        stopDragSupport()
        let change: BoardChange?
        switch d.kind {
        case .card: change = board.movingCard(line: item.line, toColumn: d.column, index: d.index)
        case .column:
            let from = board.columns.firstIndex { $0.title.uid == d.id } ?? 0
            change = board.movingColumn(from: from, to: d.index)
        }
        guard let change else {
            // Dropped where it was: the copy just settles.
            settleDrag(d)
            return
        }
        dropping = d.id
        pendingFlights[d.id] = .continuing
        if !apply(change, action: d.kind == .card ? "Move Card" : "Move Column") || dropping != nil {
            // The page didn't take it (it changed under the drag): home again.
            dropping = nil
            settleDrag(d)
        }
    }

    /// Esc: the copy goes back where it came from and nothing changes.
    func cancelDrag() {
        guard let d = drag else { return }
        stopDragSupport()
        dragSpent = NSEvent.pressedMouseButtons & 1 != 0
        settleDrag(d)
    }

    /// The item goes back to its own place in the board (the others closing up around it) and the
    /// copy glides there.
    private func settleDrag(_ d: BoardDrag) {
        withAnimation(Motion.reduced ? nil : Self.partSpring) { drag = nil }
        launch(d.id, kind: d.kind == .card ? .card : .column, from: .continuing, hops: false)
    }

    // MARK: Following the mouse

    /// The gesture that begins a drag belongs to the card or column it lifts, and SwiftUI can end
    /// it without a word when that view moves to another column. So the drag follows the mouse
    /// itself: each move carries the copy, and the release drops it (or, after Esc, lets the next
    /// drag begin).
    func handleDragMouse(_ type: NSEvent.EventType, windowLocation: CGPoint) {
        switch type {
        case .leftMouseDragged:
            guard drag != nil, let a = dragAnchor else { return }
            moveDrag(to: CGPoint(x: a.board.x + windowLocation.x - a.window.x, y: a.board.y - (windowLocation.y - a.window.y)))
        case .leftMouseUp:
            dragSupport.removeMouse()
            dragAnchor = nil
            dragSpent = false
            if drag != nil { endDrag() }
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
        guard drag != nil, contentWidth > visibleWidth else { return }
        let x = dragPointer.x
        var speed: CGFloat = 0
        if x < Self.edgeZone { speed = -(Self.edgeZone - x) / Self.edgeZone }
        if x > visibleWidth - Self.edgeZone { speed = (x - (visibleWidth - Self.edgeZone)) / Self.edgeZone }
        guard speed != 0 else { return }
        let step = max(-1, min(1, speed)) * 14
        let target = max(0, min(contentWidth - visibleWidth, scrollX + step))
        guard abs(target - scrollX) > 0.5 else { return }
        scrollPosition.scrollTo(x: target)
        scrollX = target
        moveDrag(to: dragPointer)
    }

    private func commitEditingIfNeeded() {
        if editingID != nil { host?.window?.makeFirstResponder(host?.textView) }
        endEditing()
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
