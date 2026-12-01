import AppKit
import SwiftUI

/// Where the caret goes when a card starts editing.
enum BoardCaret: Equatable { case start, end }

/// A board's collapsed columns and folded cards, by their text. Kept for each page while Type is
/// open (with the caret and scroll position) and never written to the file.
struct BoardMemory: Equatable {
    var collapsedColumns: Set<String> = []
    var foldedCards: Set<String> = []
    var isEmpty: Bool { collapsedColumns.isEmpty && foldedCards.isEmpty }
}

/// What the board shows and what the person is doing with it: the parsed board, which card is
/// being edited, hover-free view state (collapsed columns, folded details) and a drag in flight.
/// Every change to the board goes through the page as one undoable edit (see `BoardBlockView`).
@MainActor
final class BoardController: ObservableObject {
    weak var host: BoardBlockView?

    @Published private(set) var board: Board?
    @Published private(set) var style = BoardStyle(config: nil)
    /// The whole board is selected in the page (a first Backspace after it).
    @Published var isSelected = false
    /// The item being edited, by its stable id.
    @Published private(set) var editingID: Int?
    @Published private(set) var editingCaret: BoardCaret = .end
    /// Bumped to move focus into the editing field again.
    @Published private(set) var focusToken = 0
    /// Columns showing only their header (view state, never saved).
    @Published var collapsedColumns: Set<Int> = []
    /// Cards whose details are folded away (view state).
    @Published var foldedCards: Set<Int> = []
    @Published var drag: BoardDrag?
    /// The board's horizontal scroll, driven by the drag's edge scrolling.
    @Published var scrollPosition = ScrollPosition()

    /// A stable id for each line of the block, so cards keep who they are across edits.
    private(set) var lineIDs: [Int] = []
    private var nextID = 1
    private(set) var source = ""
    /// Where each card and column was last drawn (in the board's content space).
    var cardFrames: [Int: CGRect] = [:]
    var columnFrames: [Int: CGRect] = [:]
    private var columnHeights: [Int: CGFloat] = [:]
    /// The board's horizontal scroll offset and visible width.
    var scrollX: CGFloat = 0
    var visibleWidth: CGFloat = 0
    var contentWidth: CGFloat = 0
    /// The open gap a drag would land in (content space).
    var gapFrame: CGRect?
    /// The card or column just dropped: it appears in place, without growing in.
    @Published var justDropped: Int?
    /// Esc cancelled the drag while the pointer is still down: ignore the rest of that gesture.
    var dragSpent = false
    /// What a drag installs: the mouse and Esc monitors, the edge-scroll timer and the closed hand.
    let dragSupport = DragSupport()
    /// Follows the mouse while a drag is on (see BoardController+Drag): the pointer moves the lifted
    /// copy, and the release drops it, even when the gesture that began it went with its card's view.
    var dragMouseMonitor: Any? { dragSupport.mouse }
    /// Where the drag's pointer was, in the board and in the window, when it was last known.
    var dragAnchor: (board: CGPoint, window: CGPoint)?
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
        let parsed = Board(source: source)
        let animate = host?.hasAppeared == true
        if animate {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { board = parsed }
        } else {
            board = parsed
        }
        // Drop view state for lines that went away.
        let ids = Set(lineIDs)
        collapsedColumns.formIntersection(ids)
        foldedCards.formIntersection(ids)
        if let editingID, !ids.contains(editingID) { self.editingID = nil }
    }

    func id(ofLine line: Int) -> Int { lineIDs.indices.contains(line) ? lineIDs[line] : -line - 1 }

    // MARK: Memory

    /// The columns collapsed and the cards folded, by their text, so a page shows them that way again.
    var memory: BoardMemory {
        guard let board else { return BoardMemory() }
        var m = BoardMemory()
        for column in board.columns {
            if collapsedColumns.contains(id(ofLine: column.title.line)) { m.collapsedColumns.insert(column.title.text) }
            for card in column.cards where foldedCards.contains(id(ofLine: card.item.line)) { m.foldedCards.insert(card.item.text) }
        }
        return m
    }

    /// Collapses the columns and folds the cards `memory` names (by their text).
    func restore(_ memory: BoardMemory) {
        guard let board, !memory.isEmpty else { return }
        for column in board.columns {
            if memory.collapsedColumns.contains(column.title.text) { collapsedColumns.insert(id(ofLine: column.title.line)) }
            for card in column.cards where memory.foldedCards.contains(card.item.text) { foldedCards.insert(id(ofLine: card.item.line)) }
        }
    }
    func line(ofID id: Int) -> Int? { lineIDs.firstIndex(of: id) }

    // MARK: Committing

    /// Applies `change` to the page as one undoable edit, then focuses its line when asked.
    /// `base` is the board text the change was worked out from, when that was a moment ago (a drop
    /// that settles first, a question asked first): if the page moved on since, nothing changes.
    @discardableResult
    func apply(_ change: BoardChange?, action: String, focus: Bool = false, caret: BoardCaret = .end, from base: String? = nil) -> Bool {
        guard let change, let host else { return false }
        let new = change.source
        guard host.commit(old: base ?? source, new: new, action: action) else {
            // The page changed under the board (an undo, say): show what it holds now.
            host.textView?.boardRunsStale = true
            host.textView?.layoutBoardViews()
            return false
        }
        // The page redraws the board from its new text; make sure it has before focusing.
        if source != new { update(source: new, config: style.config) }
        if focus, let line = change.focus { beginEditing(line: line, caret: caret) }
        return true
    }

    // MARK: Editing

    func beginEditing(line: Int, caret: BoardCaret = .end) {
        guard board?.item(atLine: line) != nil else { return }
        editingCaret = caret
        editingID = id(ofLine: line)
        focusToken += 1
    }

    func isEditing(_ item: BoardItem) -> Bool { editingID == id(ofLine: item.line) }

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

    /// The field lost focus without a command (a click elsewhere): keep its text and stop.
    func fieldDidEnd(text: String, line: Int) {
        commitText(text, forLine: line)
        if editingID == id(ofLine: line) { editingID = nil }
    }

    // MARK: Keys in the field
    //
    // Each takes the field's current text and the line it edits; true when it handled the key.

    func returnKey(text: String, line: Int) {
        commitText(text, forLine: line)
        guard let board, let item = board.item(atLine: line) else { return }
        if item.depth == 0, let c = board.column(holding: line) {
            collapsedColumns.remove(id(ofLine: c.column.title.line))
            apply(board.insertingCard(inColumn: c.index, at: 0), action: "New Card", focus: true)
        } else {
            apply(board.insertingSibling(after: line), action: "New Card", focus: true)
        }
    }

    /// Backspace with the field empty: the card goes and the one above takes the caret.
    func deleteEmpty(line: Int) -> Bool {
        guard let board, let item = board.item(atLine: line), item.depth >= 1, item.text.isEmpty,
              item.end == item.textEnd else { return false }
        let change = board.deleting(line: line)
        let fallback = board.column(holding: line)?.column.title.line
        if !apply(change, action: "Delete Card") { return false }
        if let focus = change.focus ?? fallback { beginEditing(line: focus, caret: .end) }
        return true
    }

    func tab(text: String, line: Int, out: Bool) {
        commitText(text, forLine: line)
        guard let board else { return }
        let change = out ? board.outdenting(line: line) : board.indenting(line: line)
        guard change != nil else { NSSound.beep(); return }
        if !out, let parent = board.siblings(of: line).last(where: { $0.line < line }) {
            foldedCards.remove(id(ofLine: parent.line))
        }
        apply(change, action: out ? "Outdent" : "Indent", focus: true)
    }

    /// ↑/↓ past the field's first/last line: the card above or below in the column.
    func step(text: String, line: Int, by step: Int) {
        guard let board, let c = board.column(holding: line) else { return }
        let order = visibleItems(in: c.column)
        guard let i = order.firstIndex(where: { $0.line == line }) else { return }
        let j = i + step
        guard order.indices.contains(j) else { return }
        let target = order[j].line
        let targetID = id(ofLine: target)
        commitText(text, forLine: line)
        if let l = self.line(ofID: targetID) { beginEditing(line: l, caret: step < 0 ? .end : .start) }
    }

    /// ←/→ at the field's start/end: the nearest card in the column beside it.
    func sideways(text: String, line: Int, by step: Int) {
        guard let board, let c = board.column(holding: line) else { return }
        var ci = c.index + step
        while board.columns.indices.contains(ci), collapsedColumns.contains(id(ofLine: board.columns[ci].title.line)) { ci += step }
        guard board.columns.indices.contains(ci) else { return }
        let column = board.columns[ci]
        let here = cardFrames[id(ofLine: line)]?.midY ?? 0
        let target = column.cards.min { a, b in
            abs((cardFrames[id(ofLine: a.item.line)]?.midY ?? .infinity) - here) < abs((cardFrames[id(ofLine: b.item.line)]?.midY ?? .infinity) - here)
        }?.item.line ?? column.title.line
        let targetID = id(ofLine: target)
        commitText(text, forLine: line)
        if let l = self.line(ofID: targetID) { beginEditing(line: l, caret: step < 0 ? .end : .start) }
    }

    /// ⌥⌘↑/↓ moves the card within its column; ⌥⌘←/→ moves it to the column beside it.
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
            collapsedColumns.remove(id(ofLine: board.columns[to].title.line))
            // It lands at the top of the next column, where the eye goes.
            change = board.movingCard(line: cardLine, toColumn: to, index: 0)
        }
        guard change != nil else { NSSound.beep(); return }
        apply(change, action: "Move Card", focus: true)
    }

    /// Esc: stop editing and go back to the page just after the board.
    func escape(text: String, line: Int) {
        commitText(text, forLine: line)
        editingID = nil
        host?.returnToText()
    }

    /// The column's title, then each card and its shown details, top to bottom.
    private func visibleItems(in column: BoardColumn) -> [BoardItem] {
        var out = [column.title]
        guard !collapsedColumns.contains(id(ofLine: column.title.line)) else { return out }
        for card in column.cards {
            out.append(card.item)
            if !foldedCards.contains(id(ofLine: card.item.line)) { out += card.details }
        }
        return out
    }

    // MARK: Mouse actions

    func toggle(_ item: BoardItem) {
        guard let board else { return }
        apply(board.togglingCheckbox(line: item.line), action: item.checked == true ? "Uncheck" : "Check")
    }

    func addCard(toColumn column: Int) {
        guard let board, board.columns.indices.contains(column) else { return }
        collapsedColumns.remove(id(ofLine: board.columns[column].title.line))
        apply(board.insertingCard(inColumn: column, at: board.columns[column].cards.count), action: "New Card", focus: true)
    }

    func addColumn() {
        guard let board else { return }
        apply(board.addingColumn(), action: "New Column", focus: true)
        // Bring the new column into view.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            withAnimation(.smooth(duration: 0.35)) { self.scrollPosition.scrollTo(edge: .trailing) }
        }
    }

    func renameColumn(_ column: Int) {
        guard let board, board.columns.indices.contains(column) else { return }
        beginEditing(line: board.columns[column].title.line, caret: .end)
    }

    func moveColumn(_ column: Int, by step: Int) {
        guard let board else { return }
        apply(board.movingColumn(from: column, to: column + step), action: "Move Column")
    }

    func toggleCollapsed(_ column: BoardColumn) {
        let id = id(ofLine: column.title.line)
        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
            if collapsedColumns.contains(id) { collapsedColumns.remove(id) } else { collapsedColumns.insert(id) }
        }
    }

    func toggleFolded(_ card: BoardCard) {
        let id = id(ofLine: card.item.line)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
            if foldedCards.contains(id) { foldedCards.remove(id) } else { foldedCards.insert(id) }
        }
    }

    /// Deletes a column with its cards, asking first when it has any. The only column takes the board with it.
    func deleteColumn(_ column: Int) {
        guard let board, board.columns.indices.contains(column) else { return }
        let c = board.columns[column]
        let base = source
        if !c.cards.isEmpty {
            let alert = NSAlert()
            let name = c.title.text.isEmpty ? "this column" : "“\(c.title.text)”"
            alert.messageText = "Delete \(name) and its \(c.cards.count) card\(c.cards.count == 1 ? "" : "s")?"
            alert.informativeText = "You can undo this."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = true
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        if board.columns.count == 1 {
            // Only the board that was asked about (the page may have changed during the question).
            if source == base { host?.deleteWholeBoard() } else { NSSound.beep() }
            return
        }
        apply(board.deleting(line: c.title.line), action: "Delete Column", from: base)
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
        let ids = board.columns.map { id(ofLine: $0.title.line) }
        let tallest = ids.compactMap { collapsedColumns.contains($0) ? BoardMetrics.collapsedHeight : columnHeights[$0] }.max() ?? 0
        host?.contentHeightChanged(tallest)
    }
}

/// A card or column being dragged: what it is, where it was grabbed, and where it would land.
struct BoardDrag: Equatable {
    enum Kind: Equatable { case card, column }
    var kind: Kind
    /// The id of the dragged item's line.
    var id: Int
    /// Its frame when the drag began (content space) and the pointer's offset inside it.
    var origin: CGRect
    var grab: CGSize
    /// The pointer, in the board's (visible) space.
    var pointer: CGPoint
    /// Where it lands: the column and the index among the other cards (or among the other columns).
    var column: Int
    var index: Int
    /// Released (or cancelled): the lifted copy is settling into its place.
    var settling = false
    /// Where the lifted copy is drawn while settling (board space).
    var settleFrame: CGRect?
}
