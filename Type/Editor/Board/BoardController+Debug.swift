#if DEBUG
import AppKit

/// Launch arguments that show a board's states for screenshots (never in release builds):
/// `-TypeBoardHover <card text>`, `-TypeBoardEdit <card text>`, `-TypeBoardCollapse <column title>`,
/// `-TypeBoardDrag <card text>` (frozen mid-drag, moved by `-TypeBoardDragBy "dx,dy"`) and
/// `-TypeBoardSelected YES`.
extension BoardController {
    func applyDebugPreview() {
        guard !debugApplied, let board else { return }
        debugApplied = true
        let defaults = UserDefaults.standard
        func line(_ key: String) -> Int? {
            guard let text = defaults.string(forKey: key) else { return nil }
            return board.items.first { $0.text.hasPrefix(text) }?.line
        }
        if let l = line("TypeBoardCollapse") { collapsedColumns.insert(id(ofLine: l)) }
        if let l = line("TypeBoardHover") { debugHover = id(ofLine: l) }
        if defaults.bool(forKey: "TypeBoardSelected"), let tv = host?.textView, let host {
            tv.setSelectedRange(host.sourceRange)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, let board = self.board else { return }
            if let l = line("TypeBoardEdit") { self.beginEditing(line: l) }
            if let l = line("TypeBoardDrag"), let place = board.card(holding: l),
               let frame = self.cardFrames[self.id(ofLine: l)] {
                let by = (defaults.string(forKey: "TypeBoardDragBy") ?? "250,40").split(separator: ",").compactMap { Double($0) }
                let start = CGPoint(x: frame.midX - self.scrollX, y: frame.minY + 14)
                self.beginCardDrag(place.card, at: start)
                self.moveDrag(to: CGPoint(x: start.x + (by.first ?? 250), y: start.y + (by.last ?? 40)))
            }
        }
    }
}
#endif
