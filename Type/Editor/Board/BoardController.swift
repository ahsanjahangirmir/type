import AppKit
import SwiftUI

/// Where the caret goes when a card starts editing.
enum BoardCaret: Equatable {
    case start, end
    /// After this many characters (UTF-16) of the text.
    case offset(Int)
    /// At this point in the card's text (where it was clicked), in the text's own space.
    case point(CGPoint)
}

/// A board's collapsed columns and folded cards, by their text. Kept for each page while Type is
/// open (with the caret and scroll position) and never written to the file.
struct BoardMemory: Equatable {
    var collapsedColumns: Set<String> = []
    var foldedCards: Set<String> = []
    var isEmpty: Bool { collapsedColumns.isEmpty && foldedCards.isEmpty }
}

/// What the board shows and what the person is doing with it: the parsed board, which card is
/// being edited, hover-free view state (collapsed columns, folded details), a drag in flight and
/// the cards flying to their places. Every change to the board goes through the page as one
/// undoable edit (see `BoardBlockView`).
///
/// Everything is keyed by each item's `uid` (see `BoardItem.uid`), which the parsed board carries
/// with it, so a view drawn from one board never mistakes itself for another board's line.
@MainActor
final class BoardController: ObservableObject {
    weak var host: BoardBlockView?

    @Published private(set) var board: Board?
    @Published private(set) var style = BoardStyle(config: nil)
    /// The whole board is selected in the page (a first Backspace after it).
    @Published var isSelected = false
    /// The item being edited, by its uid.
    @Published private(set) var editingID: Int?
    @Published private(set) var editingCaret: BoardCaret = .end
    /// Bumped to move focus into the editing field again.
    @Published private(set) var focusToken = 0
    /// Columns showing only their header (view state, never saved).
    @Published var collapsedColumns: Set<Int> = []
    /// Cards whose details are folded away (view state).
    @Published var foldedCards: Set<Int> = []
    /// A card or column being dragged: what it is and where it would land.
    @Published var drag: BoardDrag?
    /// Cards and columns drawn above the board (dragged, or flying to their places). Each is
    /// hidden where it sits in the board meanwhile, so its place keeps its size.
    @Published var floating: Set<Int> = []
    /// Where the floating copies are drawn (watched only by the layer that draws them).
    let floaters = BoardFloaters()
    /// The board's horizontal scroll, driven by the drag's edge scrolling and by keyboard moves.
    @Published var scrollPosition = ScrollPosition()

    /// A stable id for each line of the block, so cards keep who they are across edits.
    private(set) var lineIDs: [Int] = []
    private var nextID = 1
    private(set) var source = ""
    /// Where each card and column was last laid out (in the board's content space).
    var cardFrames: [Int: CGRect] = [:]
    var columnFrames: [Int: CGRect] = [:]
    private(set) var columnHeights: [Int: CGFloat] = [:]
    /// The board's horizontal scroll offset and visible width.
    var scrollX: CGFloat = 0
    var visibleWidth: CGFloat = 0
    var contentWidth: CGFloat = 0
    /// Where the scroll is heading when a keyboard move scrolls it (flights aim for it).
    var scrollTarget: CGFloat?
    /// The pointer of the drag, in the board's (visible) space.
    var dragPointer: CGPoint = .zero
    /// Esc cancelled the drag while the pointer is still down: ignore the rest of that gesture.
    var dragSpent = false
    /// What a drag installs: the mouse and Esc monitors, the edge-scroll timer and the closed hand.
    let dragSupport = DragSupport()
    /// Follows the mouse while a drag is on (see BoardController+Drag): the pointer moves the lifted
    /// copy, and the release drops it, even when the gesture that began it went with its card's view.
    var dragMouseMonitor: Any? { dragSupport.mouse }
    /// Where the drag's pointer was, in the board and in the window, when it was last known.
    var dragAnchor: (board: CGPoint, window: CGPoint)?
    /// Flights the next change of the board starts (a keyboard move, a drop): by uid, from where.
    var pendingFlights: [Int: Flight.Start] = [:]
    /// Flights in the air, by uid.
    var flights: [Int: Flight] = [:]
    /// How far each column's cards are scrolled.
    var columnScroll: [Int: CGFloat] = [:]
    /// An aim at the flights' places is due once the board has laid itself out.
    var aimScheduled = false
    /// The item a drop is moving: the change it makes ends the drag (see `update`).
    var dropping: Int?
    /// A card shown as hovered (DEBUG launch arguments only).
    @Published var debugHover: Int?
    var debugApplied = false

    // MARK: Source

    func update(source: String, config: EditorConfig?) {
        let newStyle = BoardStyle(config: config)
        if newStyle != style { style = newStyle }
        guard source != self.source else { return }
        let oldLines = self.source.isEmpty ? [] : self.source.components(separatedBy: "\n")
        let newLines = source.components(separatedBy: "\n")
        let origins = BoardLineMap.origins(old: oldLines, new: newLines)
        lineIDs = origins.map { origin in
            if let origin, lineIDs.indices.contains(origin) { return lineIDs[origin] }
            defer { nextID += 1 }
            return nextID
        }
        self.source = source
        let parsed = Board(source: source)?.identified(by: lineIDs)
        let old = board
        let animate = host?.hasAppeared == true
        // Cards that change columns fly there (asked for by a move, or found here after an undo).
        if animate, let parsed { startFlights(from: old, to: parsed) }
        // A drop's item is already where the board now puts it: the drag ends with the change, in
        // the same transaction, so nothing between them is ever drawn.
        let dropped = dropping != nil
        dropping = nil
        if animate {
            withAnimation(Self.boardSpring) {
                board = parsed
                if dropped { drag = nil }
            }
        } else {
            board = parsed
            if dropped { drag = nil }
        }
        // Drop view state for lines that went away.
        let ids = Set(lineIDs)
        collapsedColumns.formIntersection(ids)
        foldedCards.formIntersection(ids)
        if let editingID, !ids.contains(editingID) { self.editingID = nil }
        if let d = drag, !ids.contains(d.id) {
            drag = nil
            dragSupport.stop()
        } else if let d = drag, let parsed {
            // The page changed under a drag (an undo from the menu): keep its landing place real.
            var fixed = d
            fixed.column = min(d.column, parsed.columns.count - 1)
            if d.kind == .column { fixed.index = min(d.index, parsed.columns.count - 1) }
            if fixed != d { drag = fixed }
        }
    }

    /// How the board moves when its text changes.
    static let boardSpring = Animation.spring(response: 0.34, dampingFraction: 0.86)

    func id(ofLine line: Int) -> Int { lineIDs.indices.contains(line) ? lineIDs[line] : -line - 1 }
    func line(ofID id: Int) -> Int? { lineIDs.firstIndex(of: id) }

    // MARK: Memory

    /// The columns collapsed and the cards folded, by their text, so a page shows them that way again.
    var memory: BoardMemory {
        guard let board else { return BoardMemory() }
        var m = BoardMemory()
        for column in board.columns {
            if collapsedColumns.contains(column.title.uid) { m.collapsedColumns.insert(column.title.text) }
            for card in column.cards where foldedCards.contains(card.item.uid) { m.foldedCards.insert(card.item.text) }
        }
        return m
    }

    /// Collapses the columns and folds the cards `memory` names (by their text).
    func restore(_ memory: BoardMemory) {
        guard let board, !memory.isEmpty else { return }
        for column in board.columns {
            if memory.collapsedColumns.contains(column.title.text) { collapsedColumns.insert(column.title.uid) }
            for card in column.cards where memory.foldedCards.contains(card.item.text) { foldedCards.insert(card.item.uid) }
        }
    }

    // MARK: Committing

    /// Applies `change` to the page as one undoable edit, then focuses its line when asked.
    /// `base` is the board text the change was worked out from, when that was a moment ago (a
    /// question asked first): if the page moved on since, nothing changes.
    @discardableResult
    func apply(_ change: BoardChange?, action: String, focus: Bool = false, caret: BoardCaret = .end, from base: String? = nil) -> Bool {
        guard let change, let host else { pendingFlights = [:]; return false }
        let new = change.source
        guard host.commit(old: base ?? source, new: new, action: action) else {
            pendingFlights = [:]
            // The page changed under the board (an undo, say): show what it holds now.
            host.textView?.boardRunsStale = true
            host.textView?.layoutBoardViews()
            return false
        }
        // The page redraws the board from its new text; make sure it has before focusing.
        if source != new { update(source: new, config: style.config) }
        pendingFlights = [:]
        if focus, let line = change.focus { beginEditing(line: line, caret: caret) }
        return true
    }

    // MARK: Editing

    func beginEditing(line: Int, caret: BoardCaret = .end) {
        guard let item = board?.item(atLine: line) else { return }
        beginEditing(id: item.uid, caret: caret)
    }

    func beginEditing(id: Int, caret: BoardCaret = .end) {
        guard board?.item(withID: id) != nil else { return }
        editingCaret = caret
        editingID = id
        focusToken += 1
        if let column = board?.columns.first(where: { c in c.title.uid == id || c.cards.contains { card in card.item.uid == id || card.details.contains { $0.uid == id } } }),
           column.title.uid != id {
            // A card in a collapsed column or under a fold opens so the caret can be seen.
            collapsedColumns.remove(column.title.uid)
            if let card = column.cards.first(where: { $0.details.contains { $0.uid == id } }) { foldedCards.remove(card.item.uid) }
        }
        revealEditing()
    }

    func isEditing(_ item: BoardItem) -> Bool { editingID == item.uid }

    /// Writes the field's text into the page (only when it changed) and keeps or ends editing.
    @discardableResult
    func commitText(_ text: String, forLine line: Int) -> Int {
        let clean = text.replacingOccurrences(of: "\n", with: " ")
        guard let board, let item = board.item(atLine: line), clean != item.text else { return line }
        apply(board.settingText(clean, ofLine: line), action: "Edit Card")
        return line
    }

    func endEditing() {
        editingID = nil
    }

    /// The field lost focus without a command (a click elsewhere): keep its text (nil when it no
    /// longer holds the line's). Editing stops unless the focus went to another field for the same
    /// item (one drawn in its new place).
    func fieldDidEnd(text: String?, line: Int, id: Int) {
        if let text { commitText(text, forLine: line) }
        // Decided once the click (or whatever took the focus) is done with.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.editingID == id, !self.fieldHasFocus(id: id) else { return }
            self.editingID = nil
        }
    }

    /// A click on the board's background, away from every card: editing ends as Esc ends it.
    func backgroundClicked() {
        guard editingID != nil else { return }
        if let field = host?.window?.firstResponder as? BoardFieldTextView {
            field.window?.makeFirstResponder(host?.textView)
        }
        editingID = nil
        host?.returnToText()
    }

    /// A link in a card was clicked: ⌘-click follows it (as in the page); a plain click edits the
    /// card, like a click anywhere else on it.
    func linkClicked(_ url: URL, in id: Int) -> OpenURLAction.Result {
        if NSEvent.modifierFlags.contains(.command) { return .systemAction }
        if editingID != id { beginEditing(id: id, caret: .end) }
        return .handled
    }

    /// The column (its title's uid) holding the item `id`: the title itself, a card or a detail.
    func columnID(holding id: Int) -> Int? {
        board?.columns.first { c in
            c.title.uid == id || c.cards.contains { $0.item.uid == id || $0.details.contains { $0.uid == id } }
        }?.title.uid
    }

    /// The card (or column title) an item is drawn in, by uid: a title or a card itself, a detail
    /// its card.
    func placeID(of id: Int) -> Int? {
        for column in board?.columns ?? [] {
            if column.title.uid == id { return id }
            if let card = column.cards.first(where: { $0.item.uid == id || $0.details.contains { $0.uid == id } }) {
                return card.item.uid
            }
        }
        return nil
    }

    /// The column (its title's uid) an item is drawn in now: for a dragged card, the one it would
    /// land in. A view of the item drawn in any other column is on its way out.
    func shownColumnID(of id: Int) -> Int? {
        if let d = drag, d.kind == .card, d.id == id, let board, board.columns.indices.contains(d.column) {
            return board.columns[d.column].title.uid
        }
        return columnID(holding: id)
    }

    /// Whether a field editing `id` has the keyboard.
    func fieldHasFocus(id: Int) -> Bool {
        guard let field = host?.window?.firstResponder as? BoardFieldTextView else { return false }
        return MainActor.assumeIsolated { field.field?.parent.id == id }
    }

    // MARK: Keys in the field
    //
    // Each takes the field's current text and the line it edits.

    /// Return: at the end of a card, a new card below it; in the middle, the card splits there;
    /// at its start, a new card above. In an empty last card it ends the column: the card goes
    /// and the caret leaves the board, as Return on an empty list item ends the list.
    func returnKey(text: String, line: Int, caret: Int? = nil) {
        guard let board, let item = board.item(atLine: line) else { return }
        let clean = text.replacingOccurrences(of: "\n", with: " ")
        let ns = clean as NSString
        let at = min(caret ?? ns.length, ns.length)
        if item.depth == 0, let c = board.column(holding: line) {
            commitText(clean, forLine: line)
            guard let board = self.board else { return }
            collapsedColumns.remove(c.column.title.uid)
            apply(board.insertingCard(inColumn: c.index, at: 0), action: "New Card", focus: true)
            return
        }
        if clean.isEmpty, item.depth == 1, item.end == item.textEnd, let c = board.card(holding: line),
           c.index == board.columns[c.column].cards.count - 1 {
            let change = board.deleting(line: line)
            if apply(change, action: "Delete Card") {
                editingID = nil
                host?.continueBelow()
            }
            return
        }
        if clean.isEmpty, item.depth >= 2, item.end == item.textEnd, let change = board.outdenting(line: line) {
            // An empty detail steps out a level, as an empty nested list item does.
            apply(change, action: "Outdent", focus: true, caret: .start)
            return
        }
        if at == 0, !clean.isEmpty {
            // At the start: an empty card above; the caret stays at the start of this one.
            commitText(clean, forLine: line)
            guard let board = self.board, let item = board.item(atLine: line) else { return }
            let id = item.uid
            let change = board.insertingSibling(before: line)
            if apply(change, action: "New Card"), let l = self.line(ofID: id) { beginEditing(line: l, caret: .start) }
            return
        }
        let head = String(ns.substring(to: at).reversed().drop { $0 == " " }.reversed()), tail = ns.substring(from: at)
        commitText(at < ns.length ? head : clean, forLine: line)
        guard let board = self.board else { return }
        apply(board.insertingSibling(after: line, text: tail.trimmingLeadingSpaces), action: tail.isEmpty ? "New Card" : "Split Card",
              focus: true, caret: .start)
    }

    /// Backspace with the field empty: the card goes and the one above takes the caret (the
    /// column's title, for its first card).
    func deleteEmpty(line: Int) -> Bool {
        guard let board, let item = board.item(atLine: line), item.depth >= 1, item.text.isEmpty,
              item.end == item.textEnd else { return false }
        let change = board.deleting(line: line)
        let fallback = board.column(holding: line)?.column.title.line
        if !apply(change, action: "Delete Card") { return false }
        if let focus = change.focus ?? fallback { beginEditing(line: focus, caret: .end) }
        return true
    }

    /// Backspace at the start of a card's text: it joins the card above (as a split is undone).
    func joinWithPrevious(text: String, line: Int) -> Bool {
        commitText(text, forLine: line)
        guard let board, let join = board.mergingIntoPrevious(line: line) else { return false }
        return apply(join.change, action: "Join Cards", focus: true, caret: .offset(join.caret))
    }

    /// Delete at the end of a card's text: the card below joins it.
    func joinWithNext(text: String, line: Int) -> Bool {
        commitText(text, forLine: line)
        guard let board, let next = board.siblings(of: line).first(where: { $0.line > line }),
              let join = board.mergingIntoPrevious(line: next.line) else { return false }
        return apply(join.change, action: "Join Cards", focus: true, caret: .offset(join.caret))
    }

    func tab(text: String, line: Int, out: Bool) {
        commitText(text, forLine: line)
        guard let board else { return }
        let change = out ? board.outdenting(line: line) : board.indenting(line: line)
        guard change != nil else { NSSound.beep(); return }
        if !out, let parent = board.siblings(of: line).last(where: { $0.line < line }) {
            foldedCards.remove(parent.uid)
        }
        apply(change, action: out ? "Outdent" : "Indent", focus: true)
    }

    /// ↑/↓ past the field's first/last line: the card above or below in the column, the caret
    /// keeping its place across (`x`, in the text). Past the column's title or its last card, the
    /// caret leaves the board for the text above or below it.
    func step(text: String, line: Int, by step: Int, x: CGFloat? = nil) {
        guard let board, let c = board.column(holding: line) else { return }
        let order = visibleItems(in: c.column)
        guard let i = order.firstIndex(where: { $0.line == line }) else { return }
        let j = i + step
        commitText(text, forLine: line)
        guard order.indices.contains(j) else {
            if step > 0, host?.endsPage == true {
                // Nothing below the board to go to: the caret goes to the end, as at the end of a page.
                beginEditing(id: order[i].uid, caret: .end)
                return
            }
            editingID = nil
            host?.leave(upward: step < 0)
            return
        }
        if let x {
            beginEditing(id: order[j].uid, caret: .point(CGPoint(x: x, y: step < 0 ? .greatestFiniteMagnitude : 0)))
        } else {
            beginEditing(id: order[j].uid, caret: step < 0 ? .end : .start)
        }
    }

    /// ←/→ at the field's start/end: the nearest card in the column beside it.
    func sideways(text: String, line: Int, by step: Int) {
        guard let board, let c = board.column(holding: line) else { return }
        var ci = c.index + step
        while board.columns.indices.contains(ci), collapsedColumns.contains(board.columns[ci].title.uid) { ci += step }
        guard board.columns.indices.contains(ci) else { return }
        let column = board.columns[ci]
        let here = board.item(atLine: line).flatMap { cardFrames[$0.uid]?.midY } ?? 0
        let target = column.cards.min { a, b in
            abs((cardFrames[a.item.uid]?.midY ?? .infinity) - here) < abs((cardFrames[b.item.uid]?.midY ?? .infinity) - here)
        }?.item.uid ?? column.title.uid
        commitText(text, forLine: line)
        beginEditing(id: target, caret: step < 0 ? .end : .start)
    }

    /// ⌥⌘↑/↓ moves the card within its column; ⌥⌘←/→ moves it to the top of the column beside it.
    /// The card glides there above the others (see BoardController+Flight).
    func moveCard(text: String, line: Int, dx: Int, dy: Int) {
        commitText(text, forLine: line)
        guard let board, let card = board.card(holding: line) else { NSSound.beep(); return }
        let cardLine = card.card.item.line
        let change: BoardChange?
        if dy != 0 {
            change = board.movingSibling(line: cardLine, by: dy)
        } else {
            let to = card.column + dx
            guard board.columns.indices.contains(to) else { NSSound.beep(); return }
            collapsedColumns.remove(board.columns[to].title.uid)
            // It lands at the top of the next column, where the eye goes.
            change = board.movingCard(line: cardLine, toColumn: to, index: 0)
        }
        guard change != nil else { NSSound.beep(); return }
        let uid = card.card.item.uid
        // Editing stays with the moved card (or the detail being edited in it).
        let editing = editingID ?? uid
        prepareFlight(uid)
        if apply(change, action: "Move Card") { beginEditing(id: editing, caret: editingCaret == .start ? .start : .end) }
    }

    /// Esc: stop editing and go back to the page just after the board.
    func escape(text: String, line: Int) {
        commitText(text, forLine: line)
        editingID = nil
        host?.returnToText()
    }

    /// Undo or Redo from a card whose own typing has nothing left to undo: the page's, with the
    /// caret following what changed (a card brought back, a split joined again).
    func pageUndo(redo: Bool) {
        guard let undo = host?.textView?.undoManager, redo ? undo.canRedo : undo.canUndo else { NSSound.beep(); return }
        let before = board
        let editing = editingID
        if redo { undo.redo() } else { undo.undo() }
        // The page redraws its boards after the change; follow it.
        host?.textView?.boardRunsStale = true
        host?.textView?.layoutBoardViews()
        guard let after = board else { return }
        // A card it brought back (or a column), else the item being edited, else the nearest
        // one left above it.
        let oldIDs = Set(before?.items.map(\.uid) ?? [])
        if let fresh = after.items.first(where: { !oldIDs.contains($0.uid) }) {
            beginEditing(id: fresh.uid, caret: .end)
        } else if let editing, after.item(withID: editing) != nil {
            beginEditing(id: editing, caret: .end)
        } else if let editing, let before, let gone = before.item(withID: editing),
                  let above = after.items.last(where: { $0.line < gone.line && $0.depth >= 0 }) {
            beginEditing(id: above.uid, caret: .end)
        } else {
            editingID = nil
            host?.returnToText()
        }
    }

    /// The column's title, then each card and its shown details, top to bottom.
    private func visibleItems(in column: BoardColumn) -> [BoardItem] {
        var out = [column.title]
        guard !collapsedColumns.contains(column.title.uid) else { return out }
        for card in column.cards {
            out.append(card.item)
            if !foldedCards.contains(card.item.uid) { out += card.details }
        }
        return out
    }

    // MARK: Mouse actions (by uid: the view asking may have been drawn from an older board)

    func toggle(id: Int) {
        guard let board, let item = board.item(withID: id) else { return }
        apply(board.togglingCheckbox(line: item.line), action: item.checked == true ? "Uncheck" : "Check")
    }

    func addCard(toColumn columnID: Int) {
        guard let board, let column = board.columns.firstIndex(where: { $0.title.uid == columnID }) else { return }
        collapsedColumns.remove(columnID)
        apply(board.insertingCard(inColumn: column, at: board.columns[column].cards.count), action: "New Card", focus: true)
    }

    func addColumn() {
        guard let board else { return }
        apply(board.addingColumn(), action: "New Column", focus: true)
    }

    func renameColumn(_ columnID: Int) {
        beginEditing(id: columnID, caret: .end)
    }

    func moveColumn(_ columnID: Int, by step: Int) {
        guard let board, let column = board.columns.firstIndex(where: { $0.title.uid == columnID }) else { return }
        let change = board.movingColumn(from: column, to: column + step)
        guard change != nil else { NSSound.beep(); return }
        // It glides there above the column it trades places with.
        prepareFlight(columnID)
        apply(change, action: "Move Column")
    }

    func toggleCollapsed(_ columnID: Int) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            if collapsedColumns.contains(columnID) { collapsedColumns.remove(columnID) } else { collapsedColumns.insert(columnID) }
        }
        // A card being edited in a column that folds away stops being edited.
        if collapsedColumns.contains(columnID), let editingID, let board,
           let column = board.columns.first(where: { $0.title.uid == columnID }),
           column.cards.contains(where: { $0.item.uid == editingID || $0.details.contains { $0.uid == editingID } }) {
            // The caret goes back to the page rather than nowhere.
            host?.window?.makeFirstResponder(host?.textView)
            self.editingID = nil
            host?.returnToText()
        }
    }

    func toggleFolded(_ cardID: Int) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
            if foldedCards.contains(cardID) { foldedCards.remove(cardID) } else { foldedCards.insert(cardID) }
        }
        if foldedCards.contains(cardID), let editingID, let card = board?.columns.flatMap(\.cards).first(where: { $0.item.uid == cardID }),
           card.details.contains(where: { $0.uid == editingID }) {
            beginEditing(id: cardID, caret: .end)
        }
    }

    /// Deletes a column with its cards, asking first when it has any (on the page's window, as a sheet,
    /// so other windows carry on). The only column takes the board with it.
    func deleteColumn(_ columnID: Int) {
        guard let board, let column = board.columns.firstIndex(where: { $0.title.uid == columnID }) else { return }
        let c = board.columns[column]
        let base = source
        guard !c.cards.isEmpty else { return removeColumn(columnID, asked: base) }
        let alert = NSAlert()
        let name = c.title.text.isEmpty ? "this column" : "“\(c.title.text)”"
        alert.messageText = "Delete \(name) and its \(c.cards.count) card\(c.cards.count == 1 ? "" : "s")?"
        alert.informativeText = "You can undo this."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard let window = host?.window else {
            if alert.runModal() == .alertFirstButtonReturn { removeColumn(columnID, asked: base) }
            return
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self?.removeColumn(columnID, asked: base) }
        }
    }

    /// Deletes the column, when the board is still the one that was asked about.
    private func removeColumn(_ columnID: Int, asked base: String) {
        guard let board, source == base, let column = board.columns.firstIndex(where: { $0.title.uid == columnID }) else {
            return NSSound.beep()
        }
        let c = board.columns[column]
        if board.columns.count == 1 { host?.deleteWholeBoard(); return }
        let wasEditing = editingID.map { id in c.title.uid == id || c.cards.contains { $0.item.uid == id || $0.details.contains { $0.uid == id } } } ?? false
        if wasEditing {
            host?.window?.makeFirstResponder(host?.textView)
            self.editingID = nil
        }
        if apply(board.deleting(line: c.title.line), action: "Delete Column", from: base), wasEditing { host?.returnToText() }
    }

    /// Deletes a card (and its details) from its context menu.
    /// Deletes a card (and its details) from its context menu. When it was being edited, the card
    /// above takes the caret (the column's title, for a first card), as after Backspace.
    func deleteCard(_ cardID: Int) {
        guard let board, let item = board.item(withID: cardID) else { return }
        let wasEditing = editingID == cardID || board.card(holding: item.line)?.card.details.contains(where: { $0.uid == editingID }) == true
        if wasEditing {
            host?.window?.makeFirstResponder(host?.textView)
            editingID = nil
        }
        let change = board.deleting(line: item.line)
        guard apply(change, action: "Delete Card"), wasEditing, let focus = change.focus else { return }
        beginEditing(line: focus, caret: .end)
    }

    // MARK: Keeping the caret in view

    /// Scrolls the board so the item being edited is in view (sideways; a column scrolls itself).
    func revealEditing() {
        guard let editingID, let columnID = columnID(holding: editingID) else { return }
        DispatchQueue.main.async { [weak self] in self?.reveal(column: columnID) }
    }

    /// Scrolls sideways (animated) so the column is fully in view, clear of the faded edges.
    func reveal(column id: Int) {
        guard let f = columnFrames[id], visibleWidth > 0, contentWidth > visibleWidth else { return }
        let margin: CGFloat = 40
        var target = scrollTarget ?? scrollX
        if f.minX - margin < target { target = f.minX - margin }
        if f.maxX + margin > target + visibleWidth { target = f.maxX + margin - visibleWidth }
        target = max(0, min(contentWidth - visibleWidth, target))
        guard abs(target - (scrollTarget ?? scrollX)) > 0.5 else { return }
        scrollTarget = target
        withAnimation(Self.boardSpring) { scrollPosition.scrollTo(x: target) }
        aimFlights()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            if self?.scrollTarget == target { self?.scrollTarget = nil }
        }
    }

    // MARK: Measuring

    func columnContentHeight(_ height: CGFloat, column id: Int) {
        guard columnHeights[id] != height else { return }
        columnHeights[id] = height
        reportHeight()
    }

    /// Whether the column at `x` (board space) has more content than the board shows.
    func columnScrolls(atX x: CGFloat, boardHeight: CGFloat) -> Bool {
        let content = x + scrollX
        guard let (id, _) = columnFrames.first(where: { $0.value.minX <= content && content < $0.value.maxX }),
              !collapsedColumns.contains(id), let h = columnHeights[id] else { return false }
        return h > boardHeight - BoardMetrics.headerHeight + 1
    }

    /// The tallest shown column's content, for the room the page keeps.
    func reportHeight() {
        guard let board else { return }
        let ids = board.columns.map(\.title.uid)
        let tallest = ids.compactMap { collapsedColumns.contains($0) ? BoardMetrics.collapsedHeight : columnHeights[$0] }.max() ?? 0
        host?.contentHeightChanged(tallest)
    }
}

/// A column as the board shows it: during a drag, with the dragged card where it would land (or
/// the dragged column moved there).
struct BoardShownColumn {
    let column: BoardColumn
    /// Its place in the board (not on screen, while another column is dragged past it).
    let index: Int
    let cards: [BoardCard]
}

extension BoardController {
    /// The columns as drawn: the board, with a dragged item in the place it would land.
    func shownColumns(_ board: Board) -> [BoardShownColumn] {
        let d = drag
        let dragged = d?.kind == .card ? board.columns.lazy.flatMap(\.cards).first { $0.item.uid == d?.id } : nil
        var shown = board.columns.enumerated().map { i, c -> BoardShownColumn in
            guard let d, let dragged else { return BoardShownColumn(column: c, index: i, cards: c.cards) }
            var cards = c.cards.filter { $0.item.uid != d.id }
            if d.column == i { cards.insert(dragged, at: min(d.index, cards.count)) }
            return BoardShownColumn(column: c, index: i, cards: cards)
        }
        if let d, d.kind == .column, let from = shown.firstIndex(where: { $0.column.title.uid == d.id }) {
            let column = shown.remove(at: from)
            shown.insert(column, at: min(d.index, shown.count))
        }
        return shown
    }
}

/// A card or column being dragged: what it is, where it was grabbed, and where it would land.
struct BoardDrag: Equatable {
    enum Kind: Equatable { case card, column }
    var kind: Kind
    /// The uid of the dragged item.
    var id: Int
    /// Its frame when the drag began (content space) and the pointer's offset inside it.
    var origin: CGRect
    var grab: CGSize
    /// Where it lands: the column and the index among the other cards (or among the other columns).
    var column: Int
    var index: Int
}

private extension String {
    var trimmingLeadingSpaces: String { String(drop { $0 == " " }) }
}
