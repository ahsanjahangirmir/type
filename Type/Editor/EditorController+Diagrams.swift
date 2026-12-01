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
    var isNew: Bool { if case .insert = target { true } else { false } }
}

extension EditorController {
    /// Opens the editor for a new diagram at `location` (the slash command).
    func newDiagram(at location: Int, code: String = "") {
        hideFormatBar()
        withAnimation(.snappy(duration: 0.28)) { diagramEditor = DiagramEditorState(code: code, target: .insert(location)) }
    }

    /// Opens the editor on the diagram fenced at `block`.
    func editDiagram(block: NSRange) {
        guard let tv = textView, let current = tv.codeBlock(containing: block.location), current.location == block.location,
              let code = MarkdownStyler.mermaidCode(in: current, of: tv.string as NSString) else { return }
        hideFormatBar()
        cancelSlash()
        withAnimation(.snappy(duration: 0.28)) { diagramEditor = DiagramEditorState(code: code, target: .edit(current)) }
    }

    /// Done: inserts the new diagram, or replaces the edited one's code (one undo step).
    func finishDiagram(code: String) {
        guard let state = diagramEditor else { return }
        closeDiagramEditor()
        guard let tv = textView else { return }
        let trimmed = code.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        switch state.target {
        case .insert(let location):
            guard !trimmed.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            tv.insertDiagram(trimmed, at: location)
        case .edit(let block):
            guard trimmed != state.code else { return }
            tv.replaceDiagramCode(block: block, with: trimmed)
        }
    }

    func cancelDiagram() { closeDiagramEditor() }

    private func closeDiagramEditor() {
        withAnimation(.snappy(duration: 0.22)) { diagramEditor = nil }
        if let tv = textView { tv.window?.makeFirstResponder(tv) }
    }
}
