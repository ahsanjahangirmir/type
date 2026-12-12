import AppKit
import SwiftUI

/// The floating format bar: where it goes, and what the selection already has.
struct FormatBarState: Equatable {
    /// The selection the bar was shown for.
    var selection: NSRange
    /// The selection's first and last lines, in editor coordinates (top-left origin).
    var top: CGRect
    var bottom: CGRect
    /// Inline formats the whole selection has.
    var active: Set<InlineFormat>
    /// Heading level of the first selected line (0 for body text).
    var heading: Int
}

extension EditorController {
    // MARK: Library search on the page

    /// Highlights the library search's words on the page (empty clears).
    func setSearchHighlight(_ query: String) {
        if query.isEmpty { revealSearchPending = false }
        guard query != searchQuery else { return }
        searchQuery = query
        textView?.searchTerms = LibrarySearch.terms(query)
    }

    /// Goes to the first place `phrase` appears on the page as it reads (else the first of `terms`),
    /// below the page's title line where it can, and flashes it: where Open Quickly found the page.
    func revealText(_ phrase: String, terms: [String]) {
        guard let tv = textView else { return }
        let ns = tv.string as NSString
        // The title heading repeats the page's name; the result's line came from below it.
        var bodyStart = 0
        let start = LibraryStore.frontMatterLength(in: ns)
        if start < ns.length {
            let first = ns.lineRange(for: NSRange(location: start, length: 0))
            if ns.substring(with: first).hasPrefix("#") { bodyStart = NSMaxRange(first) }
        }
        func best(_ ranges: [NSRange]) -> NSRange? { ranges.first { $0.location >= bodyStart } ?? ranges.first }
        guard let range = best(tv.sourceRanges(matchingAny: [phrase])) ?? best(tv.sourceRanges(matchingAny: terms)) else { return }
        reveal(location: range.location, length: range.length)
    }

    /// Scrolls to the first place the search's words appear.
    func revealSearchMatch() {
        guard let tv = textView, let first = tv.searchMatches.first else { return }
        reveal(location: first.location, length: first.length)
    }

    /// The editor is showing another page (or was just built): a search result waiting to be opened goes to its match.
    func documentLoaded() {
        navigation.window?.documentLoaded()
        guard revealSearchPending else { return }
        revealSearchPending = false
        DispatchQueue.main.async { [weak self] in self?.revealSearchMatch() }
    }

    func searchMatchesChanged(_ ranges: [NSRange]) {
        updateMatchMarks()
    }

    /// The rail marks what Find is looking for while its bar is open, otherwise the library search.
    func updateMatchMarks() {
        guard let tv = textView else { return }
        rail.setMatches(findQuery.isEmpty ? tv.searchMatches : tv.sourceRanges(matchingAny: [findQuery]))
    }

    /// The page was restyled (its text changed): Find's marks follow it.
    func textRestyled() {
        guard !findQuery.isEmpty else { return }
        findMarksTask?.cancel()
        findMarksTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.updateMatchMarks()
        }
    }

    // MARK: Find bar

    func findBarChanged(visible: Bool) {
        if let observer = findFieldObserver { NotificationCenter.default.removeObserver(observer) }
        findFieldObserver = nil
        guard visible else { setFindQuery(""); return }
        // The bar's field is in place once the bar is shown.
        DispatchQueue.main.async { [weak self] in
            guard let self, let scroll = self.textView?.enclosingScrollView as? EditorScrollView, scroll.isFindBarVisible,
                  let field = scroll.findField else { return }
            self.findFieldObserver = NotificationCenter.default.addObserver(forName: NSControl.textDidChangeNotification, object: field, queue: .main) { [weak self, weak field] _ in
                MainActor.assumeIsolated { self?.setFindQuery(field?.stringValue ?? "") }
            }
            self.setFindQuery(field.stringValue)
        }
    }

    private func setFindQuery(_ query: String) {
        guard query != findQuery else { return }
        findQuery = query
        updateMatchMarks()
    }

    // MARK: Format bar

    /// The selection changed: the bar steps aside and comes back once the selection settles.
    func selectionChanged() {
        guard !formatBarActing else { return }
        guard let tv = textView, tv.selectedRange().length > 0 else { hideFormatBar(); return }
        if let bar = formatBar, bar.selection != tv.selectedRange() { hideFormatBar() }
        scheduleFormatBar()
    }

    func scheduleFormatBar(after delay: Duration = .milliseconds(220)) {
        formatBarTask?.cancel()
        formatBarTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            // A selection being dragged out isn't finished until the button comes up.
            while NSEvent.pressedMouseButtons & 1 != 0 {
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .milliseconds(80))
            }
            guard !Task.isCancelled, let self else { return }
            self.formatBarTask = nil
            self.showFormatBar()
        }
    }

    /// Shows the bar over the selection when it can be formatted and part of it is on screen.
    func showFormatBar() {
        guard let tv = textView, let scroll = tv.enclosingScrollView, let window = tv.window,
              window.firstResponder === tv, slash == nil, linkPopover?.isShown != true, !tv.hasMarkedText() else {
            hideFormatBar()
            return
        }
        let selection = tv.selectedRange()
        let ns = tv.string as NSString
        guard selection.length > 0, NSMaxRange(selection) <= ns.length, tv.canFormatSelection else { hideFormatBar(); return }
        var end = NSMaxRange(selection)
        if end - 1 > selection.location, ns.character(at: end - 1) == 10 { end -= 1 }
        let top = rectInEditor(tv.firstLineRect(for: selection), tv: tv, scroll: scroll)
        let bottom = rectInEditor(tv.firstLineRect(for: NSRange(location: end - 1, length: 1)), tv: tv, scroll: scroll)
        let visible = CGRect(x: 0, y: scroll.contentInsets.top, width: scroll.bounds.width, height: scroll.bounds.height - scroll.contentInsets.top)
        guard visible.intersects(top) || visible.intersects(bottom) else { hideFormatBar(); return }
        let state = FormatBarState(selection: selection, top: top, bottom: bottom,
                                   active: Set(InlineFormat.allCases.filter { tv.formatCoverage($0).all }),
                                   heading: Self.headingLevel(of: ns, at: selection.location))
        if formatBar == nil {
            withAnimation(.snappy(duration: 0.18)) { formatBar = state }
        } else if formatBar != state {
            formatBar = state
        }
    }

    func hideFormatBar() {
        formatBarTask?.cancel()
        formatBarTask = nil
        if formatBar != nil { withAnimation(.easeOut(duration: 0.12)) { formatBar = nil } }
    }

    /// Runs a bar button on the selection the bar was shown for, then moves the bar to follow the text.
    func formatBarAction(_ action: () -> Void) {
        guard let tv = textView else { return }
        if let bar = formatBar, tv.selectedRange() != bar.selection, NSMaxRange(bar.selection) <= (tv.string as NSString).length {
            tv.setSelectedRange(bar.selection)
        }
        tv.window?.makeFirstResponder(tv)
        formatBarActing = true
        action()
        formatBarActing = false
        // The text may have moved (a heading grows, markers appear): place the bar once it is laid out.
        DispatchQueue.main.async { [weak self] in self?.showFormatBar() }
    }

    /// The page scrolled: the bar steps aside and comes back where the selection is once it stops.
    func editorScrolled() {
        guard formatBar != nil || formatBarTask != nil else { return }
        if formatBar != nil { withAnimation(.easeOut(duration: 0.1)) { formatBar = nil } }
        scheduleFormatBar(after: .milliseconds(300))
    }

    /// The heading level of the line holding `location` (0 when it isn't a heading).
    static func headingLevel(of text: NSString, at location: Int) -> Int {
        guard text.length > 0 else { return 0 }
        let line = text.substring(with: text.lineRange(for: NSRange(location: min(location, text.length - 1), length: 0)))
        let hashes = line.prefix { $0 == "#" }.count
        return (1...6).contains(hashes) && line.dropFirst(hashes).first == " " ? hashes : 0
    }
}
