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
    /// The code as typed when the editor was put away with its page (it starts from this when it reopens).
    var draft: String?
    var isNew: Bool { if case .insert = target { true } else { false } }
}

extension EditorController {
    /// Opens the editor for a new diagram at `location` (the slash command).
    func newDiagram(at location: Int, code: String = "") {
        hideFormatBar()
        diagramDraft = nil
        withAnimation(.snappy(duration: 0.28)) { diagramEditor = DiagramEditorState(code: code, target: .insert(location)) }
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

    /// Done: inserts the new diagram, or replaces the edited one's code (one undo step). When the
    /// edited fence is gone from the page, it beeps and the editor stays open, so the code isn't lost.
    @discardableResult
    func finishDiagram(code: String) -> Bool {
        guard let state = diagramEditor else { return false }
        guard let tv = textView else { closeDiagramEditor(); return false }
        let trimmed = code.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        switch state.target {
        case .insert(let location):
            if !trimmed.trimmingCharacters(in: .whitespaces).isEmpty { tv.insertDiagram(trimmed, at: location) }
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
