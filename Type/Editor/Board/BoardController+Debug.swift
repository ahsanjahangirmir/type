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
        let defaults = LaunchArguments()
        func item(_ key: String) -> Int? {
            guard let text = defaults.string(forKey: key) else { return nil }
            return board.items.first { $0.text.hasPrefix(text) }?.uid
        }
        if let id = item("TypeBoardCollapse") { collapsedColumns.insert(id) }
        if let id = item("TypeBoardHover") { debugHover = id }
        if defaults.bool(forKey: "TypeBoardSelected"), let tv = host?.textView, let host {
            tv.setSelectedRange(host.sourceRange)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            if let id = item("TypeBoardEdit") { self.beginEditing(id: id) }
            if let id = item("TypeBoardDrag"), let frame = self.cardFrames[id] {
                let by = (defaults.string(forKey: "TypeBoardDragBy") ?? "250,40").split(separator: ",").compactMap { Double($0) }
                let start = CGPoint(x: frame.midX - self.scrollX, y: frame.minY + 14)
                self.beginCardDrag(id: id, at: start)
                self.moveDrag(to: CGPoint(x: start.x + (by.first ?? 250), y: start.y + (by.last ?? 40)))
            }
        }
    }
}
#endif
