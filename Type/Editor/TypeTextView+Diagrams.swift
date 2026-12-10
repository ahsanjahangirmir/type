import AppKit

/// Mermaid diagrams on the page: a ```mermaid fence is drawn by a `DiagramBlockView` over its first
/// line (which keeps the diagram's room) while the rest of the fence takes no room (collapsed lines).
/// The text itself is never changed by drawing; only edits the writer makes change it.
///
/// A diagram behaves like an image: a click selects it (the whole fence), Backspace after it
/// selects it and a second Backspace deletes it, Return with it selected opens a line below.
extension TypeTextView {
    /// The room kept for a diagram not drawn yet, and for one that can't be drawn.
    static let diagramPlaceholderHeight: CGFloat = 168
    static let diagramErrorHeight: CGFloat = 132

    /// The style diagrams are drawn in on this page now (theme, Light or Dark, body font).
    var diagramStyle: DiagramStyle {
        DiagramStyle.page(config ?? AppSettings.shared.editorConfig, appearance: effectiveAppearance)
    }

    /// The size `code` takes on the page: its drawing fitted to the room it has (the column, less the
    /// `inset` that nests it under a list item), or the room kept for it until it is drawn (its last
    /// drawn size, so a theme change moves nothing).
    func diagramDisplaySize(for code: String, inset: CGFloat = 0) -> CGSize {
        if let animating = diagramSizeAnimations[Self.diagramSizeKey(code, inset: inset)] { return animating }
        return diagramTargetSize(for: code, inset: inset)
    }

    /// The width a diagram nested `inset` in from the column's leading edge has.
    func diagramRoom(inset: CGFloat) -> CGFloat { max(80, columnWidth - inset) }

    /// What a size animation is kept under: the code, and how far in the diagram sits (the same code
    /// nested and at the top level has two sizes).
    private static func diagramSizeKey(_ code: String, inset: CGFloat) -> String {
        let key = DiagramRenderer.normalized(code)
        return inset == 0 ? key : "\(inset)\u{0}" + key
    }

    private func diagramTargetSize(for code: String, inset: CGFloat) -> CGSize {
        let renderer = DiagramRenderer.shared
        let column = diagramRoom(inset: inset)
        switch renderer.cached(code, style: diagramStyle) {
        case .diagram(let d)?: return DiagramStyle.fitted(d.size, width: column)
        case .failure?: return CGSize(width: column, height: Self.diagramErrorHeight)
        case nil: break
        }
        if let last = renderer.lastSize(of: code) { return DiagramStyle.fitted(last, width: column) }
        return CGSize(width: column, height: Self.diagramPlaceholderHeight)
    }

    // MARK: Views

    /// Places a view over every diagram (called with the image layout).
    func layoutDiagramViews(rescan: Bool) {
        guard let storage = textStorage, let lm = layoutManager else { return }
        if rescan {
            diagramRuns = attributeRuns(.typeDiagram, in: NSRange(location: 0, length: storage.length)).compactMap { range, value in
                guard let spec = value as? DiagramSpec else { return nil }
                // The spec holds where the fence was when it was styled; an edit above it since (one
                // that didn't restyle it) moved it along with its opening line, which starts the run.
                guard range.location != spec.block.location else { return (range, spec) }
                let block = NSRange(location: range.location, length: spec.block.length)
                guard NSMaxRange(block) <= storage.length else { return nil }
                return (range, spec.moved(to: block))
            }
            // The code under a diagram keeps no spelling marks (they would draw as stray dots).
            for (_, spec) in diagramRuns { refreshSpellingMarks(in: spec.block, recheckShown: false) }
        }
        let runs = diagramRuns
        while diagramViews.count < runs.count {
            let v = DiagramBlockView(frame: .zero)
            v.textView = self
            addSubview(v, positioned: .below, relativeTo: caretOverlay)
            diagramViews.append(v)
        }
        while diagramViews.count > runs.count { diagramViews.removeLast().removeFromSuperview() }
        guard !runs.isEmpty else { return }
        let style = diagramStyle
        let sel = selectedRange()
        for (i, (range, spec)) in runs.enumerated() {
            let view = diagramViews[i]
            guard NSMaxRange(range) <= storage.length else { continue }
            view.configure(spec: spec, style: style)
            let g = lm.glyphIndexForCharacter(at: range.location)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let size = diagramDisplaySize(for: spec.code, inset: spec.inset)
            // Centred in its room: the column, or nested under a list item from the item's text to the
            // column's far edge (from the column's near edge to the item's text, right to left).
            let room = diagramRoom(inset: spec.inset)
            let x = textContainerOrigin.x + frag.minX + (spec.rightToLeft ? 0 : spec.inset) + (room - size.width) / 2
            let frame = NSRect(x: x.rounded(), y: (textContainerOrigin.y + frag.minY + DiagramSpec.padding).rounded(),
                               width: size.width, height: size.height)
            if view.frame != frame { view.frame = frame }
            let collapsed = isCollapsed(range.location)
            if view.isHidden != collapsed { view.isHidden = collapsed }
            view.isSelected = sel.length > 0 && NSIntersectionRange(sel, spec.block).length > 0
        }
    }

    /// A diagram finished drawing: if it needs a different room than was kept, the room grows
    /// or shrinks to it smoothly.
    func diagramDidRender(_ code: String) {
        let normalized = DiagramRenderer.normalized(code)
        var insets = Set<CGFloat>()
        // Each room the code is drawn in (nested under items, or not) once.
        for (_, spec) in diagramRuns where DiagramRenderer.normalized(spec.code) == normalized && insets.insert(spec.inset).inserted {
            let key = Self.diagramSizeKey(code, inset: spec.inset)
            let from = diagramSizeAnimations[key] ?? spec.displaySize
            let to = diagramTargetSize(for: code, inset: spec.inset)
            guard abs(from.height - to.height) >= 1 || abs(from.width - to.width) >= 1 else { continue }
            animateDiagramSize(key, from: from, to: to)
        }
    }

    /// Steps the kept room from `from` to `to` (changing only the first line's paragraph style),
    /// so the text below glides instead of jumping. With Reduce Motion it moves at once.
    private func animateDiagramSize(_ key: String, from: CGSize, to: CGSize) {
        let duration: CFTimeInterval = Motion.reduced || window == nil ? 0 : 0.24
        let start = CACurrentMediaTime()
        diagramSizeAnimations[key] = from
        func step() {
            let t = duration == 0 ? 1 : min(1, (CACurrentMediaTime() - start) / duration)
            let e = 1 - pow(1 - t, 3)
            let size = CGSize(width: from.width + (to.width - from.width) * e, height: (from.height + (to.height - from.height) * e).rounded())
            if t >= 1 { diagramSizeAnimations[key] = nil } else { diagramSizeAnimations[key] = size }
            applyDiagramHeight(key, height: t >= 1 ? to.height : size.height)
            if t < 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
                    guard self != nil else { return }
                    step()
                }
            }
        }
        step()
    }

    /// Sets the room kept on the first line of every diagram with this code.
    private func applyDiagramHeight(_ key: String, height: CGFloat) {
        guard let storage = textStorage else { return }
        let ns = storage.string as NSString
        storage.beginEditing()
        for (range, spec) in diagramRuns where Self.diagramSizeKey(spec.code, inset: spec.inset) == key && NSMaxRange(range) <= ns.length {
            let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
            let current = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
            let p = (current?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            p.minimumLineHeight = (height + 2 * DiagramSpec.padding).rounded()
            p.maximumLineHeight = p.minimumLineHeight
            storage.addAttribute(.paragraphStyle, value: p, range: line)
        }
        storage.endEditing()
        scheduleImageLayout(textChanged: false)
    }

    // MARK: Selection & editing

    /// The diagram whose fence holds `location`, if one is drawn there.
    func diagram(at location: Int) -> DiagramSpec? {
        diagramRuns.first { location >= $0.1.block.location && location <= NSMaxRange($0.1.block) }?.1
    }

    func selectDiagram(_ view: DiagramBlockView) {
        guard let spec = view.spec else { return }
        window?.makeFirstResponder(self)
        setSelectedRange(spec.block)
    }

    /// The selected diagram, when the selection is exactly one (or inside one).
    private var selectedDiagram: DiagramSpec? {
        let sel = selectedRange()
        guard sel.length > 0, let d = diagram(at: sel.location), NSMaxRange(sel) <= NSMaxRange(d.block) else { return nil }
        return d
    }

    /// Backspace or Delete with a diagram selected removes its fence, lines and all.
    func deleteSelectedDiagram() -> Bool {
        guard let d = selectedDiagram else { return false }
        deleteDiagram(block: d.block)
        return true
    }

    /// Backspace at the start of the line after a diagram selects it.
    func backspaceAfterDiagram(at loc: Int) -> Bool {
        let ns = string as NSString
        guard loc > 0, loc <= ns.length, ns.character(at: loc - 1) == 10, let d = diagram(at: loc - 1), NSMaxRange(d.block) == loc - 1 else { return false }
        let current = contentLineRange(at: loc)
        if current.length == 0, NSMaxRange(current) < ns.length {
            // An empty line below a diagram: remove the empty line, keep the diagram.
            replace(NSRange(location: loc, length: 1), with: "", caret: loc)
            return true
        }
        setSelectedRange(d.block)
        return true
    }

    /// Forward Delete at the end of the line before a diagram selects it.
    func deleteForwardBeforeDiagram(at loc: Int) -> Bool {
        let ns = string as NSString
        guard loc < ns.length, ns.character(at: loc) == 10, let d = diagram(at: loc + 1), d.block.location == loc + 1 else { return false }
        setSelectedRange(d.block)
        return true
    }

    /// Return with a diagram selected opens a new line below it.
    func newlineAfterSelectedDiagram() -> Bool {
        guard let d = selectedDiagram else { return false }
        let end = NSMaxRange(d.block)
        replace(NSRange(location: end, length: 0), with: "\n", caret: end + 1)
        return true
    }

    /// Typing with a diagram selected puts the text on its own line below it.
    func typeAfterSelectedDiagram(_ typed: String) -> Bool {
        guard let d = selectedDiagram else { return false }
        let end = NSMaxRange(d.block)
        replace(NSRange(location: end, length: 0), with: "\n" + typed, caret: end + 1 + (typed as NSString).length)
        return true
    }

    func deleteDiagram(block: NSRange) {
        guard NSMaxRange(block) <= (string as NSString).length else { return }
        if diagramShowingCode == block.location { diagramShowingCode = nil }
        deleteLine(containing: block)
    }

    func editDiagram(block: NSRange) {
        onEditDiagram?(block)
    }

    /// Replaces the code inside the fence at `block` (fences untouched), as one undo step. With
    /// `source` (the fence as it was), only while the page still holds that fence: at `block`, or
    /// where an edit elsewhere moved it. False when it is gone.
    @discardableResult
    func replaceDiagramCode(block: NSRange, source: String? = nil, with code: String) -> Bool {
        let ns = string as NSString
        var start = block.location
        if let source, !(NSMaxRange(block) <= ns.length && ns.substring(with: block) == source) {
            guard let moved = nearestOccurrence(of: source, to: block.location) else { return false }
            start = moved.location
        }
        guard start < ns.length, let current = codeBlock(containing: start), current.location == start else { return false }
        if let source, ns.substring(with: current) != source { return false }
        let open = contentLineRange(at: current.location)
        let lastLine = contentLineRange(at: max(current.location, NSMaxRange(current) - 1))
        guard lastLine.location > open.location else { return false }
        let body = NSRange(location: NSMaxRange(open) + 1, length: max(0, lastLine.location - NSMaxRange(open) - 1))
        let text = code.isEmpty ? "" : MarkdownStyler.nestedDiagramCode(code, fence: open, of: ns) + "\n"
        let newBlock = NSRange(location: current.location, length: current.length - body.length + (text as NSString).length)
        replace(body, with: text, caret: nil, select: newBlock)
        return true
    }

    /// Where `text` occurs in the page closest to `location`, if anywhere.
    private func nearestOccurrence(of text: String, to location: Int) -> NSRange? {
        let ns = string as NSString
        guard !text.isEmpty else { return nil }
        var best: NSRange?
        var from = 0
        while from < ns.length {
            let r = ns.range(of: text, options: .literal, range: NSRange(location: from, length: ns.length - from))
            guard r.location != NSNotFound else { break }
            if best == nil || abs(r.location - location) < abs(best!.location - location) { best = r }
            from = r.location + 1
        }
        return best
    }

    /// Inserts a new diagram fence on its own lines at `location`, with the caret on the line below.
    func insertDiagram(_ code: String, at location: Int) {
        let ns = string as NSString
        let loc = min(max(0, location), ns.length)
        var text = "```mermaid\n" + code + "\n```"
        // Not in a table (after it), nor in a list item's line (under the item, nested).
        let at = NSRange(location: loc, length: 0)
        if insertBlockAfterTable(text, caret: nil, for: at) || insertBlockUnderItem(text, caret: nil, replacing: at) { return }
        // Something drawn before it on the line: the diagram starts on the next one. Where the line's
        // indentation is hidden (in a zoomed item, under an item) it is indented with it.
        if loc > 0, !startsDrawnLine(loc) { text = "\n" + text }
        text = indentedTemplate(text, at: loc, caret: 0).text
        var hasBreak = loc < ns.length && ns.character(at: loc) == 10
        // A zoomed item's last line ends the page as far as the diagram goes: a line under it to write on.
        if hasBreak, let z = listZoomStyle(), NSLocationInRange(loc, z.range), loc + 1 == NSMaxRange(z.range), NSMaxRange(z.range) < ns.length {
            hasBreak = false
        }
        if !hasBreak { text += "\n" }
        replace(NSRange(location: loc, length: 0), with: text, caret: loc + (text as NSString).length + (hasBreak ? 1 : 0))
    }

    /// Show Code: draws this one diagram as its code block (or back), until the caret leaves it.
    func toggleDiagramCode(block: NSRange) {
        if diagramShowingCode == block.location {
            diagramShowingCode = nil
            onDiagramRestyle?()
            return
        }
        diagramShowingCode = block.location
        onDiagramRestyle?()
        window?.makeFirstResponder(self)
        // Into the code (past the hidden opening fence), so leaving it is a caret move away.
        let open = contentLineRange(at: block.location)
        let start = min(NSMaxRange(open) + 1, (string as NSString).length)
        setSelectedRange(NSRange(location: start, length: 0))
        scrollRangeToVisible(block)
    }

    /// Once the caret leaves a diagram shown as code, it is drawn again.
    func diagramSelectionChanged() {
        let sel = selectedRange()
        for v in diagramViews {
            guard let block = v.spec?.block else { continue }
            v.isSelected = sel.length > 0 && NSIntersectionRange(sel, block).length > 0
        }
        guard let shown = diagramShowingCode else { return }
        let block = codeBlock(containing: shown)
        if let block, block.location == shown, sel.location >= block.location, NSMaxRange(sel) <= NSMaxRange(block) { return }
        diagramShowingCode = nil
        DispatchQueue.main.async { [weak self] in self?.onDiagramRestyle?() }
    }

    /// Plain text pasted as literal text, except whole ```mermaid fences, which stay Markdown so a
    /// pasted diagram is drawn (the code is the point of pasting it).
    func literalKeepingDiagrams(_ text: String, replacing range: NSRange) -> String {
        let ns = text as NSString
        let fences = MarkdownStyler.scanBlocks(ns).code.filter { MarkdownStyler.mermaidCode(in: $0, of: ns) != nil }
        guard !fences.isEmpty else { return literalText(text, replacing: range) }
        let doc = string as NSString
        let next: unichar? = NSMaxRange(range) < doc.length ? doc.character(at: NSMaxRange(range)) : nil
        var out = "", last = 0
        for (n, fence) in fences.enumerated() {
            let before = ns.substring(with: NSRange(location: last, length: fence.location - last))
            out += n == 0 ? literalText(before, replacing: range) : MarkdownEscapes.escape(before, linePrefix: "")
            // The fence starts its own line.
            let atLineStart = out.isEmpty ? range.location == 0 || doc.character(at: range.location - 1) == 10 : out.hasSuffix("\n")
            if !atLineStart { out += "\n" }
            out += ns.substring(with: fence)
            last = NSMaxRange(fence)
        }
        let rest = ns.substring(from: last)
        out += rest.isEmpty ? "" : MarkdownEscapes.escape(rest, linePrefix: "", next: next)
        return out
    }

    /// Theme or font changed: every diagram draws again in the new style (crossfading).
    func refreshDiagrams() {
        scheduleImageLayout(textChanged: false)
    }

    #if DEBUG
    /// Shows the first diagram's hover chrome (screenshots; no pointer involved).
    func previewDiagramHover() { diagramViews.first?.showHoverForPreview() }
    #endif
}
