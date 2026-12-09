import SwiftUI

/// The Outline menu: folding sections and list items, zooming into a section, and moving blocks.
struct OutlineCommands: Commands {
    @FocusedObject private var editor: EditorController?

    var body: some Commands {
        CommandMenu("Outline") {
            Group {
            Group {
                Button("Fold") { editor?.foldAtCaret() }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Unfold") { editor?.unfoldAtCaret() }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Fold All") { editor?.foldAll() }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option, .shift])
                Button("Unfold All") { editor?.unfoldAll() }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option, .shift])
            }
            Divider()
            Group {
                Button("Zoom Into Item or Section") { editor?.zoomIntoSectionAtCaret() }
                    .keyboardShortcut(.return, modifiers: [.command, .option])
                Button("Show Whole Page") { editor?.zoomOut() }
                    .disabled(editor?.isZoomed != true)
            }
            Divider()
            Group {
                Button("Move Block Up") { editor?.moveBlocks(.up) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Move Block Down") { editor?.moveBlocks(.down) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            }
            }
            .disabled(editor == nil)
        }
    }
}
