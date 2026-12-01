import AppKit

/// What the diagram editor is working on: a new diagram for a place on the page, or the code
/// of a diagram already there.
struct DiagramEditorState: Identifiable, Equatable {
    enum Target: Equatable {
        /// A new diagram, inserted at this location.
        case insert(Int)
        /// The fence at this range: Done replaces only its code.
        case edit(NSRange)
    }

    let id = UUID()
    var code: String
    var target: Target
    /// The whole fence as it was when the editor opened (an edit only): Done replaces the code only
    /// while the page still holds this fence, wherever it has moved to.
    var source = ""
    /// The page as it was when the editor opened (a new diagram only): Done finds the place again
    /// in the page as it is now.
    var page = ""
    /// The code as typed when the editor was put away with its page (it starts from this when it reopens).
    var draft: String?
    var isNew: Bool { if case .insert = target { true } else { false } }
}

extension EditorController {
    /// Opens the editor for a new diagram at `location` (the slash command).
    func newDiagram(at location: Int, code: String = "") {
        hideFormatBar()
        diagramDraft = nil
        let page = textView?.string ?? ""
        withAnimation(.snappy(duration: 0.28)) { diagramEditor = DiagramEditorState(code: code, target: .insert(location), page: page) }
    }

    /// Opens the editor on the diagram fenced at `block`.
    func editDiagram(block: NSRange) {
        guard let tv = textView, let current = tv.codeBlock(containing: block.location), current.location == block.location,
              let code = MarkdownStyler.mermaidCode(in: current, of: tv.string as NSString) else { return }
        hideFormatBar()
        cancelSlash()
        diagramDraft = nil
        let source = (tv.string as NSString).substring(with: current)
        withAnimation(.snappy(duration: 0.28)) { diagramEditor = DiagramEditorState(code: code, target: .edit(current), source: source) }
    }

    /// Done: inserts the new diagram, or replaces the edited one's code (one undo step). When its
    /// place is gone from the page (the fence edited, or an edit right where the new one goes), it
    /// beeps and the editor stays open, so the code isn't lost.
    @discardableResult
    func finishDiagram(code: String) -> Bool {
        guard let state = diagramEditor else { return false }
        guard let tv = textView else { closeDiagramEditor(); return false }
        let trimmed = code.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        switch state.target {
        case .insert(let location):
            guard !trimmed.trimmingCharacters(in: .whitespaces).isEmpty else { break }
            guard let place = Self.location(location, from: state.page as NSString, to: tv.string as NSString) else {
                NSSound.beep()
                return false
            }
            tv.insertDiagram(trimmed, at: place)
        case .edit(let block):
            if trimmed != state.code, !tv.replaceDiagramCode(block: block, source: state.source, with: trimmed) {
                NSSound.beep()
                return false
            }
        }
        closeDiagramEditor()
        return true
    }

    func cancelDiagram() { closeDiagramEditor() }

    /// Where `location` in `old` is in `new`, when what changed between them lies wholly before or
    /// after it; nil when the change reaches across it.
    static func location(_ location: Int, from old: NSString, to new: NSString) -> Int? {
        guard location <= old.length else { return nil }
        if old.isEqual(to: new as String) { return location }
        let shorter = min(old.length, new.length)
        var head = 0
        while head < shorter, old.character(at: head) == new.character(at: head) { head += 1 }
        if location <= head { return location }
        var tail = 0
        while tail < shorter - head, old.character(at: old.length - 1 - tail) == new.character(at: new.length - 1 - tail) { tail += 1 }
        if location >= old.length - tail { return location + new.length - old.length }
        return nil
    }

    // MARK: Another page

    /// The open editor with its code as typed, to keep with the page the window is leaving.
    var diagramEditorToPark: DiagramEditorState? {
        diagramEditor.map { state in
            var parked = state
            parked.draft = diagramDraft ?? state.draft
            return parked
        }
    }

    /// The window shows another page: the editor closes at once, writing nothing (its work was
    /// kept with its page), so Done can never land on the page that comes in.
    func parkDiagramEditor() {
        diagramDraft = nil
        diagramEditor = nil
    }

    /// Back on a page left with the editor open: it opens again with the code as it was.
    func reopenDiagramEditor(_ state: DiagramEditorState) {
        diagramDraft = state.draft
        diagramEditor = state
    }

    private func closeDiagramEditor() {
        diagramDraft = nil
        withAnimation(.snappy(duration: 0.22)) { diagramEditor = nil }
        if let tv = textView { tv.window?.makeFirstResponder(tv) }
    }
}
