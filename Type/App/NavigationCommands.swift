import SwiftUI

/// The Go menu (Back ⌘[, Forward ⌘], Open Quickly… ⇧⌘O) and Edit ▸ Copy Link to Heading.
struct NavigationCommands: Commands {
    @FocusedObject private var navigation: WindowNavigation?
    @FocusedObject private var library: LibraryWindowState?
    @FocusedObject private var editor: EditorController?

    var body: some Commands {
        CommandMenu("Go") {
            Button("Back") { navigation?.goBack() }
                .keyboardShortcut("[")
                .disabled(navigation?.canGoBack != true)
            Button("Forward") { navigation?.goForward() }
                .keyboardShortcut("]")
                .disabled(navigation?.canGoForward != true)
            Divider()
            Button("Open Quickly…") { navigation?.toggleQuickly() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(navigation == nil)
        }

        CommandGroup(after: .pasteboard) {
            Button("Copy Link to Heading") { copyLink() }
                .disabled(library?.model == nil || editor == nil)
        }
    }

    /// `[[Page#Heading]]` for the section the caret is in, `[[Page]]` elsewhere.
    private func copyLink() {
        guard let model = library?.model, let editor else { return }
        let directory = PageDirectory.shared
        directory.rebuild()
        let page = directory.page(for: model.url)
        // `Notebook/` only when the title alone would find another page.
        let ambiguous = page.map { directory.resolver.isAmbiguous($0.title) } ?? false
        let link = editor.linkToCurrentSection(pageTitle: model.title, notebook: ambiguous ? page?.notebookName : nil)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }
}
