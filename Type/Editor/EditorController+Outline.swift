import AppKit
import SwiftUI

/// Outlining from the menus, the outline card, the heading rail and the breadcrumbs: folding,
/// zooming into a section and moving blocks (the work is done by TypeTextView+Outline).
extension EditorController {
    /// Connects the text view's folds and zoom to the editor's chrome.
    func attachOutline(_ tv: TypeTextView) {
        tv.outlining.onZoomChange = { [weak self] in self?.outlineZoomChanged() }
        tv.outlining.onLayoutChange = { [weak self] in self?.rail.placeMarks() }
    }

    /// Counts and headings for `text`; while zoomed, only the section's.
    nonisolated static func analyze(_ text: String, zoom: NSRange?) -> (DocumentStats, [OutlineItem]) {
        let all = DocumentAnalysis.analyze(text)
        let ns = text as NSString
        guard let zoom, NSMaxRange(zoom) <= ns.length else { return all }
        let stats = DocumentAnalysis.analyze(ns.substring(with: zoom)).0
        return (stats, all.1.filter { NSLocationInRange($0.location, zoom) })
    }

    // MARK: Zoom

    /// The zoom changed: the breadcrumbs, outline, rail and counts follow it.
    func outlineZoomChanged() {
        guard let tv = textView else { return }
        tv.outlining.pageTitle = title
        let trail = Self.zoomTrail(in: tv)
        if trail != zoomTrail {
            withAnimation(Motion.animation(.smooth(duration: 0.32))) { zoomTrail = trail }
        }
        scheduleAnalysis(tv.string)
        rail.placeMarks()
    }

    /// The headings from the outermost section down to the one zoomed into; for a list item zoomed
    /// into, the headings around it and then the items it is nested in, down to the item.
    static func zoomTrail(in tv: TypeTextView) -> [OutlineItem] {
        guard let zoom = tv.zoomedRange else { return [] }
        let map = tv.blockMap
        let page = tv.outlining.pageTitle ?? ""
        func crumb(_ s: BlockMap.Section) -> OutlineItem {
            let line = map.text.substring(with: s.heading)
            let title = DocumentAnalysis.stripInline(String(line.drop { $0 == "#" })).trimmingCharacters(in: .whitespacesAndNewlines)
            return OutlineItem(id: s.heading.location, level: s.level, title: title)
        }
        func crumb(item i: Int) -> OutlineItem {
            let line = map.text.substring(with: map.items[i].line) as NSString
            let marker = MDPattern.list.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length))?.range.length ?? 0
            let title = DocumentAnalysis.stripInline(line.substring(from: marker)).trimmingCharacters(in: .whitespacesAndNewlines)
            return OutlineItem(id: map.items[i].line.location, level: 7, title: title)
        }
        let trail: [OutlineItem]
        if let section = map.section(at: zoom.location) {
            trail = (map.ancestors(of: section) + [section]).map(crumb)
        } else if let item = map.itemIndex(at: zoom.location) {
            var sections: [BlockMap.Section] = []
            if let s = map.section(containing: zoom.location) { sections = map.ancestors(of: s) + [s] }
            var chain: [Int] = []
            var next: Int? = item
            while let i = next { chain.insert(i, at: 0); next = map.items[i].parent }
            trail = sections.map(crumb) + chain.map { crumb(item: $0) }
        } else {
            return []
        }
        // A page whose title heading is its name: the page's crumb already says it.
        if trail.count > 1, trail[0].title.caseInsensitiveCompare(page) == .orderedSame { return Array(trail.dropFirst()) }
        return trail
    }

    /// Zooms into the section whose heading starts at `location`.
    func zoom(into location: Int) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        tv.zoom(into: location)
    }

    /// A breadcrumb: out to that section, or (nil) the whole page.
    func zoom(to item: OutlineItem?) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        if let item { tv.zoom(into: item.location) } else { tv.zoomOut() }
    }

    func zoomIntoSectionAtCaret() { if textView?.zoomIntoSectionAtCaret() != true { NSSound.beep() } }

    func zoomOut() { textView?.zoomOut() }

    var isZoomed: Bool { !zoomTrail.isEmpty }

    // MARK: Folding

    func foldAtCaret() { textView?.foldAtCaret() }
    func unfoldAtCaret() { textView?.unfoldAtCaret() }
    func foldAll() { textView?.foldAll() }
    func unfoldAll() { textView?.unfoldAll() }

    func isFolded(_ item: OutlineItem) -> Bool { textView?.isFolded(item.location) ?? false }

    /// Whether the heading has anything under it to fold.
    func canFold(_ item: OutlineItem) -> Bool {
        guard let tv = textView else { return false }
        return tv.blockMap.foldRange(at: item.location) != nil && !tv.foldHidesZoom(item.location)
    }

    func fold(_ item: OutlineItem) { textView?.fold(item.location) }
    func unfold(_ item: OutlineItem) { textView?.unfold(item.location) }

    // MARK: Moving blocks

    func moveBlocks(_ direction: BlockMover.Direction) {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
        tv.moveBlocks(direction)
    }
}

#if DEBUG
extension EditorController {
    /// Debug builds only: launch arguments that put outlining into a state to look at, with no clicks
    /// or keys. `-TypeFold "a;b"` folds the headings or list items whose lines contain each text,
    /// `-TypeZoom <text>` zooms into that heading, `-TypeFoldHover <text>` shows the chevron beside it,
    /// `-TypeMoveWash <text>` moves that block down (for the wash).
    func applyOutlineDebugPreview() {
        let defaults = LaunchArguments()
        guard let tv = textView else { return }
        let ns = tv.string as NSString
        func lineStart(_ text: String) -> Int? {
            let r = ns.range(of: text)
            return r.location == NSNotFound ? nil : ns.lineRange(for: NSRange(location: r.location, length: 0)).location
        }
        if let folds = defaults.string(forKey: "TypeFold") {
            for text in folds.split(separator: ";") { if let at = lineStart(String(text)) { tv.fold(at, animated: false) } }
        }
        if let text = defaults.string(forKey: "TypeZoom"), let at = lineStart(text) { tv.zoom(into: at, animated: false) }
        if let text = defaults.string(forKey: "TypeFoldHover"), let at = lineStart(text) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { tv.setFoldHover(at) }
        }
        if let text = defaults.string(forKey: "TypeMoveWash"), let at = lineStart(text) {
            tv.setSelectedRange(NSRange(location: at, length: 0))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { tv.moveBlocks(.down) }
        }
    }
}
#endif
