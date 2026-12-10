import AppKit
import SwiftUI

/// A card or column drawn above the board: under the pointer while it's dragged, then flying to
/// its place. Meanwhile the real one is hidden in that place (which keeps its size), so a move is
/// one copy gliding from where the item was to where it is now: nothing fades out, nothing fades
/// in, and the item never leaves one column's list and joins another's on screen.
struct BoardFloater: Identifiable, Equatable {
    enum Kind: Equatable { case card, column }
    let id: Int
    var kind: Kind
    /// Where it's drawn, in the board's visible space (its size at rest).
    var frame: CGRect
    /// 1 lifted (a touch larger, with a shadow), 0 at rest.
    var lift: CGFloat
    /// Shrinking away (into a collapsed column, which shows no cards).
    var vanishing = false
}

/// The floating copies. Kept apart from the controller, so the pointer moving a dragged copy (or a
/// flight's frames) redraws only the layer they're in, not the whole board.
@MainActor
final class BoardFloaters: ObservableObject {
    @Published var items: [BoardFloater] = []

    subscript(id: Int) -> BoardFloater? {
        get { items.first { $0.id == id } }
        set {
            if let i = items.firstIndex(where: { $0.id == id }) {
                if let newValue { items[i] = newValue } else { items.remove(at: i) }
            } else if let newValue {
                items.append(newValue)
            }
        }
    }
}

/// A floater on its way to its place.
struct Flight: Equatable {
    /// Where a flight starts: the item's frame (board space) and how lifted it is there.
    struct Start: Equatable {
        var frame: CGRect
        var lift: CGFloat
        /// The item already floats (dragged, or flying from an earlier move): it carries on from there.
        static let continuing = Start(frame: .null, lift: -1)
    }
    var kind: BoardFloater.Kind
    /// Where it was last sent (board space), and which sending that was.
    var target: CGRect?
    var generation = 0
    /// Rises a little on the way (a keyboard move), rather than settling from a lift (a drop).
    var hops = false
}

extension BoardController {
    /// How a floater glides home.
    static let flightSpring = Animation.spring(response: 0.36, dampingFraction: 0.88)
    /// How high a card moved from the keyboard rises on its way.
    static let hopLift: CGFloat = 0.45

    /// The next change of the board carries card or column `id` above the board from where it's
    /// drawn now.
    func prepareFlight(_ id: Int) {
        guard !Motion.reduced, host?.hasAppeared == true else { return }
        if floaters[id] != nil { pendingFlights[id] = .continuing; return }
        guard let frame = cardFrames[id] ?? columnFrames[id], isOnScreen(frame) else { return }
        pendingFlights[id] = Flight.Start(frame: frame.offsetBy(dx: -scrollX, dy: 0), lift: 0)
    }

    /// Before `new` is shown: the flights asked for, or (after an undo, redo or any change made
    /// outside the board) one for each card that changed columns and can be seen.
    func startFlights(from old: Board?, to new: Board) {
        var starts = pendingFlights
        pendingFlights = [:]
        if starts.isEmpty, let old, !Motion.reduced {
            let before = Self.columnOfEachCard(old), after = Self.columnOfEachCard(new)
            for (id, column) in after where before[id] != nil && before[id] != column && floaters[id] == nil {
                guard let frame = cardFrames[id], isOnScreen(frame) else { continue }
                starts[id] = Flight.Start(frame: frame.offsetBy(dx: -scrollX, dy: 0), lift: 0)
            }
        }
        // A copy whose item is gone (deleted by an undo, say) has nowhere to go.
        for f in floaters.items where new.item(withID: f.id) == nil { land(f.id, generation: nil) }
        for (id, start) in starts where new.item(withID: id) != nil {
            launch(id, kind: new.columns.contains { $0.title.uid == id } ? .column : .card, from: start, hops: start != .continuing)
        }
    }

    /// Puts `id` in the air: its copy appears where it was (or carries on), the item hides in its
    /// place, and the copy is sent home once that place is known.
    func launch(_ id: Int, kind: BoardFloater.Kind, from start: Flight.Start, hops: Bool) {
        // Carrying on needs a copy in the air; with none (motion reduced as it went up) the item
        // is simply shown in its place.
        guard start != .continuing || floaters[id] != nil else {
            flights[id] = nil
            floating.remove(id)
            return
        }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if floaters[id] == nil, start != .continuing {
                floaters[id] = BoardFloater(id: id, kind: kind, frame: start.frame, lift: start.lift)
            }
            floating.insert(id)
        }
        var flight = flights[id] ?? Flight(kind: kind)
        flight.target = nil
        flight.hops = flight.hops || hops
        flights[id] = flight
        // Once the board has laid the item out in its new place (the next pass).
        DispatchQueue.main.async { [weak self] in self?.aimFlights() }
    }

    /// Sends each flying copy to where its item now is (again, when that place moves: the board
    /// scrolled, the column above it changed).
    func aimFlights() {
        for f in floaters.items where flights[f.id] != nil && drag?.id != f.id {
            guard var flight = flights[f.id] else { continue }
            guard !Motion.reduced, let (target, vanishing) = restingFrame(of: f) else { land(f.id, generation: nil); continue }
            if let old = flight.target, abs(old.minX - target.minX) < 0.5, abs(old.minY - target.minY) < 0.5,
               abs(old.width - target.width) < 0.5 { continue }
            let firstAim = flight.target == nil
            flight.target = target
            flight.generation += 1
            let generation = flight.generation
            let hop = flight.hops && firstAim
            flights[f.id] = flight
            let id = f.id
            if hop {
                withAnimation(.easeOut(duration: 0.12)) { floaters[id]?.lift = Self.hopLift }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard let self, self.flights[id]?.generation == generation else { return }
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { self.floaters[id]?.lift = 0 }
                }
            }
            withAnimation(Self.flightSpring, completionCriteria: .logicallyComplete) {
                floaters[id]?.frame = target
                floaters[id]?.vanishing = vanishing
                if !hop { floaters[id]?.lift = 0 }
            } completion: { [weak self] in
                self?.land(id, generation: generation)
            }
            // In case the animation never reports (nothing is drawing, say).
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.land(id, generation: generation) }
        }
    }

    /// The copy is home: it goes, and the item shows in its place, in the same frame.
    func land(_ id: Int, generation: Int?) {
        if let generation {
            guard let flight = flights[id], flight.generation == generation else { return }
        }
        guard drag?.id != id else { return }
        flights[id] = nil
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            floaters[id] = nil
            floating.remove(id)
        }
    }

    /// Lands every flight now (the page is closing, motion was turned off).
    func landAll() {
        for f in floaters.items where drag?.id != f.id { land(f.id, generation: nil) }
    }

    /// Where a floater's item comes to rest (board space), counting a scroll under way, and
    /// whether it goes into a collapsed column (where it shrinks away into the column's strip).
    func restingFrame(of f: BoardFloater) -> (CGRect, Bool)? {
        guard let board else { return nil }
        let dx = -(scrollTarget ?? scrollX)
        if f.kind == .card,
           let column = shownColumns(board).first(where: { $0.cards.contains { $0.item.uid == f.id } })?.column.title.uid,
           collapsedColumns.contains(column) {
            guard let strip = settledFrame(of: column, kind: .column) else { return nil }
            let size = f.frame.size
            return (CGRect(x: strip.midX - size.width / 2, y: strip.minY + BoardMetrics.headerHeight - size.height / 2,
                           width: size.width, height: size.height).offsetBy(dx: dx, dy: 0), true)
        }
        return settledFrame(of: f.id, kind: f.kind).map { ($0.offsetBy(dx: dx, dy: 0), false) }
    }

    /// Where a card or column will sit once the board has settled (content space), worked out
    /// from the board rather than read from its views: a view moving within its column (or a column
    /// within the row) reports each step of its animation, not where it's going.
    func settledFrame(of id: Int, kind: BoardFloater.Kind) -> CGRect? {
        guard let board else { return nil }
        var x: CGFloat = 0
        for shown in shownColumns(board) {
            let columnID = shown.column.title.uid
            let width = collapsedColumns.contains(columnID) ? BoardMetrics.collapsedWidth : BoardMetrics.columnWidth
            if kind == .column, columnID == id {
                return CGRect(x: x, y: 0, width: width, height: columnFrames[id]?.height ?? host?.bounds.height ?? 0)
            }
            if kind == .card, let k = shown.cards.firstIndex(where: { $0.item.uid == id }) {
                var y = BoardMetrics.headerHeight + Self.cardsTop - (columnScroll[columnID] ?? 0)
                for card in shown.cards[..<k] {
                    guard let h = cardFrames[card.item.uid]?.height else { return nil }
                    y += h + BoardMetrics.cardSpacing
                }
                guard let h = cardFrames[id]?.height else { return nil }
                return CGRect(x: x + BoardMetrics.columnInset, y: y, width: width - 2 * BoardMetrics.columnInset, height: h)
            }
            x += width
        }
        return nil
    }

    /// The room above a column's first card, under its header.
    static let cardsTop: CGFloat = 2

    /// The board laid out a card or column again: a flight to it follows it there.
    func itemFrameChanged(_ id: Int) {
        guard flights[id] != nil, !aimScheduled else { return }
        aimScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.aimScheduled = false
            self?.aimFlights()
        }
    }

    /// Whether a frame (content space) is at least partly in the board's view.
    func isOnScreen(_ frame: CGRect) -> Bool {
        let x = frame.offsetBy(dx: -scrollX, dy: 0)
        return x.maxX > 0 && x.minX < max(visibleWidth, 1) && frame.maxY > BoardMetrics.headerHeight
            && frame.minY < (host?.bounds.height ?? .infinity)
    }

    /// Each card's column, by uid.
    static func columnOfEachCard(_ board: Board) -> [Int: Int] {
        var out: [Int: Int] = [:]
        for column in board.columns { for card in column.cards { out[card.item.uid] = column.title.uid } }
        return out
    }
}
