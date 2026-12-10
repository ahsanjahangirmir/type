import AppKit
import SwiftUI

/// Outlining from the menus, the outline card, the heading rail and the breadcrumbs: folding,
/// zooming into a section and moving blocks (the work is done by TypeTextView+Outline).
extension EditorController {
    /// Connects the text view's folds and zoom to the editor's chrome.
    func attachOutline(_ tv: TypeTextView) {
        tv.outlining.onZoomChange = { [weak self] in self?.outlineZoomChanged() }
        tv.outlining.onLayoutChange = { [weak self] in self?.rail.placeMarks() }
        tv.outlining.onOutlineEdit = { [weak self] lines in self?.outlineFollows(lines) }
        tv.outlining.pageTitle = { [weak self] in self?.title }
    }

    /// The outline's own edit moved lines (a section carries its subheadings along): the outline card, the
    /// rail and the current heading take each heading where its line went now. The page is read again
    /// as after any edit, which then agrees.
    func outlineFollows(_ lines: EditLineMap) {
        let moved = outline.compactMap { item in lines(item.location).map { OutlineItem(id: $0, level: item.level, title: item.title) } }
            .sorted { $0.location < $1.location }
        guard moved != outline else { return }
        outline = moved
        // The rail places its marks once the folds are laid out after the edit (`onLayoutChange`).
        rail.setHeadings(moved)
        updateCurrentHeading()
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
        let trail = Self.zoomTrail(in: tv)
        if trail != zoomTrail {
            withAnimation(Motion.animation(.smooth(duration: 0.32))) { zoomTrail = trail }
        }
        scheduleAnalysis(tv.string)
        rail.placeMarks()
    }

    /// The breadcrumbs follow edits to the headings and items they name.
    func refreshZoomTrail() {
        guard let tv = textView, tv.zoomedRange != nil || !zoomTrail.isEmpty else { return }
        let trail = Self.zoomTrail(in: tv)
        if trail != zoomTrail { zoomTrail = trail }
    }

    /// The headings from the outermost section down to the one zoomed into; for a list item zoomed
    /// into, the headings around it and then the items it is nested in, down to the item. A title
    /// heading that names the page and holds all of it is the page's own crumb (see `zoomChain`).
    static func zoomTrail(in tv: TypeTextView) -> [OutlineItem] {
        let map = tv.blockMap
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
        return tv.zoomChain().compactMap { location in
            if let section = map.section(at: location) { return crumb(section) }
            return map.itemIndex(at: location).map { crumb(item: $0) }
        }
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
