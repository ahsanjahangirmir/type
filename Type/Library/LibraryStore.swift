import Foundation
import AppKit
import Combine

struct Notebook: Identifiable, Hashable {
    let url: URL
    var pageCount: Int
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct PageInfo: Identifiable, Hashable {
    let url: URL
    let modified: Date
    /// Text of the page's first heading, if it has one.
    let heading: String?
    /// Reused by the sidebar for sorting and matching stored pins and tags.
    let name: String
    let path: String

    init(url: URL, modified: Date, heading: String?) {
        self.url = url
        self.modified = modified
        self.heading = heading
        name = url.lastPathComponent
        path = url.standardizedFileURL.path
    }
    var id: URL { url }
    var fileName: String { url.deletingPathExtension().lastPathComponent }
    /// Pages are named by their first heading (like OneNote), falling back to the file name.
    var title: String { heading ?? fileName }
}

/// The notebook library: a root folder whose subfolders are notebooks and
/// whose Markdown files are pages.
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore(rootURL: URL(fileURLWithPath: AppSettings.shared.libraryPath), watch: true)

    nonisolated static let pageExtensions: Set<String> = ["md", "markdown", "txt"]

    @Published private(set) var rootURL: URL
    @Published private(set) var notebooks: [Notebook] = []
    @Published private(set) var pages: [URL: [PageInfo]] = [:] { didSet { pagesVersion += 1 } }
    private(set) var pagesVersion = 0
    private var activation: AnyCancellable?

    private let openPages = NSMapTable<NSURL, PageModel>.strongToWeakObjects()
    private var watcher: DirectoryWatcher?
    private let watch: Bool
    private let fm = FileManager.default
    private let scanner = LibraryScanner()
    private var scanGeneration = 0
    /// Pages renamed this session (old URL → new URL), so the sidebar can keep a renamed page in its place.
    private(set) var renames: [URL: URL] = [:]
    /// How many times the listing was rebuilt (for tests).
    private(set) var scanCount = 0
    /// The pages' colour tags, which follow them when they move (replaceable in tests).
    var tags: PageTags = .shared
    /// Each notebook's page order and pinned pages, which follow them when they move (replaceable in tests).
    var arrangement: PageArrangement = .shared
    /// Moves an item to the Trash and returns where it went there, if known (replaceable in tests
    /// so they don't fill the real Trash).
    var trash: (URL) throws -> URL? = { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    init(rootURL: URL, watch: Bool = false) {
        self.rootURL = rootURL
        self.watch = watch
        prepareRoot()
        refresh()
        startWatching()
        if watch, !AppSettings.isTestHost {
            activation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in self?.externalChange([], mustScan: true) }
        }
    }

    func setRoot(_ url: URL) {
        saveAll()
        rootURL = url
        prepareRoot()
        refresh()
        startWatching()
    }

    private func startWatching() {
        guard watch else { return }
        watcher = DirectoryWatcher(url: rootURL) { [weak self] paths, mustScan in
            Task { @MainActor in self?.externalChange(paths, mustScan: mustScan) }
        }
    }

    /// Reacts to file system events. Our own autosaves are skipped (they would
    /// otherwise rescan the whole library on every pause in typing, and re-sort
    /// the open page to the top of the list while it is being written).
    func externalChange(_ paths: [String], mustScan: Bool = false) {
        guard mustScan || paths.contains(where: { affectsListing($0) && !isOwnWrite($0) }) else { return }
        refreshInBackground()
        for case let page as PageModel in openPages.objectEnumerator()?.allObjects ?? [] {
            if fm.fileExists(atPath: page.url.path) { page.reloadIfChangedOnDisk() }
        }
    }

    /// Keep root and notebook events, even for folders whose names have extensions.
    private func affectsListing(_ path: String) -> Bool {
        let root = rootURL.standardizedFileURL.path
        let file = URL(fileURLWithPath: path).standardizedFileURL.path
        guard file.hasPrefix(root + "/") else { return true }
        let parts = file.dropFirst(root.count + 1).split(separator: "/")
        guard !parts.contains(where: { $0.hasPrefix(".") }) else { return false }
        return parts.count < 2 || (parts.count == 2 && FolderListing.isPage(String(parts[1])))
    }

    /// Whether an event at `path` is the echo of a page saving itself: the
    /// atomic write's temporary file, or the page file with the date we wrote.
    private func isOwnWrite(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if url.lastPathComponent.contains(".sb-"), !fm.fileExists(atPath: path) { return true }
        guard let page = openPages.object(forKey: url as NSURL), let saved = page.lastSavedModification else { return false }
        return PageModel.modificationDate(url) == saved
    }

    /// Creates the library folder (with a welcome notebook) on first use.
    private func prepareRoot() {
        guard !fm.fileExists(atPath: rootURL.path) else { return }
        try? fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let nb = rootURL.appendingPathComponent("Getting Started", isDirectory: true)
        try? fm.createDirectory(at: nb, withIntermediateDirectories: true)
        try? Data(Self.welcomeText.utf8).write(to: nb.appendingPathComponent("Welcome.md"))
    }

    // MARK: Listing

    func refresh() {
        scanGeneration += 1
        rescanRequested = false
        apply(scanner.scan(root: rootURL))
    }

    private(set) var scanning = false
    private var rescanRequested = false
    private(set) var backgroundScanCount = 0

    /// Update known page paths only. Compare against the original listing even when
    /// the old path of a rename is processed before its destination.
    func refresh(changed urls: [URL]) {
        var updated = pages
        var counts: [URL: Int] = [:]
        for url in Set(urls.map(\.standardizedFileURL)) {
            let notebook = url.deletingLastPathComponent().standardizedFileURL
            guard var list = updated[notebook], let original = pages[notebook] else { refresh(); return }
            let index = list.firstIndex { $0.url == url }
            let name = url.lastPathComponent
            let exact = index.map { list[$0].name.utf8.elementsEqual(name.utf8) } ?? false
            if !exact, original.contains(where: {
                $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                refresh()
                return
            }
            if FolderListing.isPage(name), let modified = FolderListing.date(of: url.path, visibleOnly: true) {
                if let index, list[index].modified == modified { continue }
                let row = PageInfo(url: url, modified: modified, heading: FolderListing.heading(of: url))
                if let index { list[index] = row }
                else { list.insert(row, at: list.firstIndex { $0.name > name } ?? list.count) }
            } else if let index {
                list.remove(at: index)
            } else { continue }
            updated[notebook] = list
            counts[notebook] = list.count
        }
        guard !counts.isEmpty else { return }
        // An older background snapshot must never overwrite a local change.
        if scanning { refreshInBackground() }
        let revised = notebooks.map { Notebook(url: $0.url, pageCount: counts[$0.url] ?? $0.pageCount) }
        if revised != notebooks { notebooks = revised }
        pages = updated
    }

    /// Rebuilds the listing off the main thread (headings are read from disk).
    private func refreshInBackground() {
        scanGeneration += 1
        guard !scanning else {
            rescanRequested = true
            return
        }
        scanning = true
        backgroundScanCount += 1
        let generation = scanGeneration, root = rootURL, scanner = scanner
        Task.detached(priority: .utility) {
            let result = scanner.scan(root: root)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.scanning = false
                if self.rescanRequested {
                    self.rescanRequested = false
                    self.refreshInBackground()
                } else if generation == self.scanGeneration {
                    self.apply(result)
                }
            }
        }
    }

    private func apply(_ result: LibraryScanner.Result) {
        scanCount += 1
        if result.notebooks != notebooks { notebooks = result.notebooks }
        if result.pages != pages { pages = result.pages }
    }

    func pages(in notebook: URL?, sort: PageSort) -> [PageInfo] {
        guard let notebook, let list = pages[notebook.standardizedFileURL] else { return [] }
        switch sort {
        case .modified: return list.sorted { $0.modified > $1.modified }
        case .name: return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .manual: return PageArrangement.manuallyOrdered(list, by: arrangement.order(for: notebook))
        }
    }

    nonisolated private static let headingLine = try! NSRegularExpression(pattern: #"^#{1,6}[ \t]+(.*\S)[ \t#]*$"#, options: [.anchorsMatchLines])

    /// UTF-16 length of the YAML front matter at the top of `text` (through its
    /// closing `---` line), or 0 if there is none.
    nonisolated static func frontMatterLength(in text: NSString) -> Int {
        guard text.hasPrefix("---") else { return 0 }
        var location = 0
        var first = true
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            let content = text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            if first {
                guard content == "---" else { return 0 }
                first = false
            } else if content == "---" || content == "..." {
                return NSMaxRange(line)
            }
            location = NSMaxRange(line)
        }
        return 0
    }

    /// Text of the first ATX heading outside code fences and front matter, without inline markup.
    nonisolated static func firstHeading(in text: String) -> String? {
        var inFence = false
        var body = Substring(text)
        if text.hasPrefix("---") {
            let skip = frontMatterLength(in: text as NSString)
            if skip > 0 { body = Substring((text as NSString).substring(from: skip)) }
        }
        // Stop at the first heading without splitting the rest of a long page.
        for _ in 0..<400 {
            guard !body.isEmpty else { break }
            let end = body.firstIndex(of: "\n") ?? body.endIndex
            let line = body[..<end]
            body = body[end...].dropFirst()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle(); continue }
            guard !inFence, trimmed.hasPrefix("#") else { continue }
            let str = String(line)
            guard let m = headingLine.firstMatch(in: str, range: NSRange(location: 0, length: (str as NSString).length)) else { continue }
            var title = DocumentAnalysis.stripInline((str as NSString).substring(with: m.range(at: 1)))
            while title.hasSuffix("#") { title.removeLast() }
            title = title.trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { return title }
        }
        return nil
    }

    /// `data` without a trailing, cut-off UTF-8 sequence.
    nonisolated static func validUTF8Prefix(_ data: Data) -> Data {
        var back = 0
        while back < 3, back < data.count {
            let b = data[data.endIndex - 1 - back]
            if b & 0xC0 == 0x80 { back += 1; continue }
            let needed = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
            return needed > back + 1 ? data.dropLast(back + 1) : data
        }
        return data
    }

    /// The first heading in the start of a file (reading more if front matter pushes it down).
    nonisolated static func heading(of url: URL, chunk: Int = 4096) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var size = chunk
        while true {
            try? handle.seek(toOffset: 0)
            let data = (try? handle.read(upToCount: size)) ?? Data()
            let text = String(decoding: validUTF8Prefix(data), as: UTF8.self)
            let unfinishedFrontMatter = data.count == size && text.hasPrefix("---") && frontMatterLength(in: text as NSString) == 0
            if unfinishedFrontMatter, size < 128 * chunk { size *= 4; continue }
            return firstHeading(in: text)
        }
    }

    // MARK: Open pages

    var openModelsByURL: [URL: PageModel] {
        Dictionary(openModels.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The page's model when it is already loaded (its text may be newer than the file).
    func openModel(for url: URL) -> PageModel? {
        openPages.object(forKey: url.standardizedFileURL as NSURL)
    }

    func page(for url: URL) -> PageModel {
        var standard = url.standardizedFileURL
        // A window may still refer to a previous spelling. Only redirect it
        // when both paths actually identify the same file on this volume.
        if renames[standard] != nil,
           let rows = pages[standard.deletingLastPathComponent().standardizedFileURL],
           let row = rows.first(where: { $0.name.caseInsensitiveCompare(standard.lastPathComponent) == .orderedSame }),
           row.url != standard, let oldID = Self.fileIdentity(of: standard),
           oldID.isEqual(Self.fileIdentity(of: row.url)) {
            standard = row.url
        }
        let key = standard as NSURL
        if let existing = openPages.object(forKey: key) { return existing }
        let model = PageModel(url: standard)
        openPages.setObject(model, forKey: key)
        return model
    }

    func saveAll() {
        for case let page as PageModel in openPages.objectEnumerator()?.allObjects ?? [] { page.saveNow() }
    }

    private func reassignOpenPages(from old: URL, to new: URL) {
        let oldPath = old.standardizedFileURL.path
        for case let page as PageModel in openPages.objectEnumerator()?.allObjects ?? [] {
            let path = page.url.path
            guard path == oldPath || path.hasPrefix(oldPath + "/") else { continue }
            let moved = URL(fileURLWithPath: new.standardizedFileURL.path + path.dropFirst(oldPath.count))
            openPages.removeObject(forKey: page.url as NSURL)
            page.didMove(to: moved)
            openPages.setObject(page, forKey: moved as NSURL)
        }
        WindowNavigation.relocateAll(from: old, to: new)
    }

    // MARK: Notebooks

    @discardableResult
    func createNotebook(named name: String = "Untitled Notebook") throws -> URL {
        let url = uniqueURL(in: rootURL, base: Self.sanitize(name, fallback: "Untitled Notebook"), ext: nil)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        arrangement.forgetNotebook(url)  // a new notebook starts unarranged, whatever was once at its path
        refresh()
        return url.standardizedFileURL
    }

    @discardableResult
    func renameNotebook(_ url: URL, to name: String) throws -> URL {
        let base = Self.sanitize(name, fallback: url.lastPathComponent)
        guard base != url.lastPathComponent else { return url }
        saveAll()
        let dest = uniqueURL(in: rootURL, base: base, ext: nil, excluding: url)
        try fm.moveItem(at: url, to: dest)
        GoalStore.moveGoals(from: url, to: dest)
        tags.move(from: url, to: dest)
        arrangement.notebookRenamed(from: url, to: dest)
        reassignOpenPages(from: url, to: dest)
        refresh()
        return dest.standardizedFileURL
    }

    func deleteNotebook(_ url: URL) throws {
        let doomed = openModels.filter { $0.url.path.hasPrefix(url.standardizedFileURL.path + "/") }
        // Its pages' tags go to the Trash with them (a page made later at the same path starts untagged).
        if let trashed = try trash(url) { tags.move(from: url, to: trashed) } else { tags.forget(url) }
        arrangement.forgetNotebook(url)
        forget(doomed)
        WindowNavigation.forgetViewState(for: url)
        refresh()
    }

    // MARK: Pages

    @discardableResult
    func createPage(in notebook: URL, title: String = "Untitled", text: String = "# ") throws -> URL {
        let url = uniqueURL(in: notebook, base: Self.sanitize(title, fallback: "Untitled"), ext: "md")
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        tags.forget(url)  // a new page starts untagged, whatever was once at its path
        WindowNavigation.forgetViewState(for: url)
        arrangement.pageCreated(url)
        refresh(changed: [url])
        return url.standardizedFileURL
    }

    @discardableResult
    func renamePage(_ url: URL, to title: String) throws -> URL {
        let base = Self.sanitize(title, fallback: url.deletingPathExtension().lastPathComponent)
        let current = url.deletingPathExtension().lastPathComponent
        if base == current {
            if !base.utf8.elementsEqual(current.utf8) { refresh() }
            return url
        }
        page(for: url).saveNow()
        let dest = uniqueURL(in: url.deletingLastPathComponent(), base: base, ext: url.pathExtension.isEmpty ? "md" : url.pathExtension, excluding: url)
        guard dest.standardizedFileURL.path != url.standardizedFileURL.path else { return url }
        try fm.moveItem(at: url, to: dest)
        GoalStore.moveGoals(from: url, to: dest)
        tags.move(from: url, to: dest)
        arrangement.pageRenamed(from: url, to: dest)
        reassignOpenPages(from: url, to: dest)
        renames[url.standardizedFileURL] = dest.standardizedFileURL
        refresh(changed: [url, dest])
        return dest.standardizedFileURL
    }

    /// Moves a page to another notebook, bringing along the images it references.
    @discardableResult
    func movePage(_ url: URL, to notebook: URL) throws -> URL {
        guard url.deletingLastPathComponent().standardizedFileURL != notebook.standardizedFileURL else { return url }
        page(for: url).saveNow()
        let dest = uniqueURL(in: notebook, base: url.deletingPathExtension().lastPathComponent, ext: url.pathExtension.isEmpty ? "md" : url.pathExtension)
        let rewritten = copyReferencedAssets(of: url, to: notebook)
        try fm.moveItem(at: url, to: dest)
        GoalStore.moveGoals(from: url, to: dest)
        tags.move(from: url, to: dest)
        arrangement.pageMoved(from: url, to: dest)
        reassignOpenPages(from: url, to: dest)
        if let rewritten {
            try? Data(rewritten.utf8).write(to: dest, options: .atomic)
            openPages.object(forKey: dest.standardizedFileURL as NSURL)?.load()
        }
        refresh(changed: [url, dest])
        return dest.standardizedFileURL
    }

    @discardableResult
    func duplicatePage(_ url: URL) throws -> URL {
        page(for: url).saveNow()
        let dest = uniqueURL(in: url.deletingLastPathComponent(), base: url.deletingPathExtension().lastPathComponent + " copy", ext: url.pathExtension.isEmpty ? "md" : url.pathExtension)
        try fm.copyItem(at: url, to: dest)
        tags.copy(from: url, to: dest)
        WindowNavigation.forgetViewState(for: dest)
        arrangement.pageCopied(from: url, to: dest)
        refresh(changed: [url, dest])
        return dest.standardizedFileURL
    }

    /// Moves a page to the Trash, with its latest edits saved first; returns where it went there.
    @discardableResult
    func deletePage(_ url: URL) throws -> URL? {
        let doomed = openPages.object(forKey: url.standardizedFileURL as NSURL).map { [$0] } ?? []
        for model in doomed { model.saveNow() }
        let trashed = try trash(url)
        // The tags wait with the page in the Trash, for Undo to bring back; a page made later at the
        // same path starts untagged.
        if let trashed { tags.move(from: url, to: trashed) } else { tags.forget(url) }
        arrangement.pageTrashed(url, to: trashed)
        forget(doomed)
        WindowNavigation.forgetViewState(for: url)
        refresh(changed: [url])
        return trashed
    }

    /// A file's identity on disk, to tell it apart from another file later given the same name.
    static func fileIdentity(of url: URL) -> NSObject? {
        let fresh = URL(fileURLWithPath: url.path)  // a new URL, so no cached value is read
        return (try? fresh.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }

    /// Puts a page back from the Trash where it was. If a page has taken that name since, it comes
    /// back beside it under a free name: nothing is ever replaced. With `identity`, only that very
    /// file comes back (not another one since put in the Trash under its name).
    @discardableResult
    func restorePage(from trashed: URL, to original: URL, identity: NSObject? = nil) throws -> URL {
        if let identity, Self.fileIdentity(of: trashed)?.isEqual(identity) != true {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: trashed.path])
        }
        let dir = original.deletingLastPathComponent()
        var dest = original
        if fm.fileExists(atPath: dest.path) {
            dest = uniqueURL(in: dir, base: original.deletingPathExtension().lastPathComponent, ext: original.pathExtension.isEmpty ? "md" : original.pathExtension)
        }
        try fm.moveItem(at: trashed, to: dest)
        tags.move(from: trashed, to: dest)
        arrangement.pageRestored(from: trashed, to: dest)
        refresh(changed: [dest])
        return dest.standardizedFileURL
    }

    /// Retires models of trashed pages, so a new page created at the same path gets a fresh one.
    private func forget(_ models: [PageModel]) {
        for model in models {
            model.markDeleted()
            openPages.removeObject(forKey: model.url as NSURL)
        }
    }

    private var openModels: [PageModel] {
        (openPages.objectEnumerator()?.allObjects ?? []).compactMap { $0 as? PageModel }
    }

    private static let assetRef = try! NSRegularExpression(pattern: #"\]\((\.assets/[^)\s]+)"#)

    /// Copies the images a page references into the destination notebook. A
    /// same-named image that differs from ours is kept alongside under a new name;
    /// returns the page's Markdown with those references updated, or nil if none changed.
    private func copyReferencedAssets(of page: URL, to notebook: URL) -> String? {
        guard let text = try? String(contentsOf: page, encoding: .utf8) else { return nil }
        let ns = text as NSString
        let srcDir = page.deletingLastPathComponent()
        var renamed: [String: String] = [:]
        var edits: [(NSRange, String)] = []
        for m in Self.assetRef.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let rel = ns.substring(with: m.range(at: 1))
            if let target = renamed[rel] { edits.append((m.range(at: 1), target)); continue }
            let decoded = rel.removingPercentEncoding ?? rel
            let src = srcDir.appendingPathComponent(decoded)
            guard fm.fileExists(atPath: src.path) else { continue }
            var dst = notebook.appendingPathComponent(decoded)
            var n = 2
            while fm.fileExists(atPath: dst.path), !fm.contentsEqual(atPath: src.path, andPath: dst.path) {
                let base = ((decoded as NSString).deletingPathExtension) + " \(n)"
                let name = (decoded as NSString).pathExtension.isEmpty ? base : base + "." + (decoded as NSString).pathExtension
                dst = notebook.appendingPathComponent(name)
                n += 1
            }
            if !fm.fileExists(atPath: dst.path) {
                try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.copyItem(at: src, to: dst)
            }
            let newRel = String(dst.standardizedFileURL.path.dropFirst(notebook.standardizedFileURL.path.count + 1))
            guard newRel != decoded else { continue }
            let encoded = newRel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? newRel
            renamed[rel] = encoded
            edits.append((m.range(at: 1), encoded))
        }
        guard !edits.isEmpty else { return nil }
        var out = ns
        for (range, replacement) in edits.sorted(by: { $0.0.location > $1.0.location }) {
            out = out.replacingCharacters(in: range, with: replacement) as NSString
        }
        return out as String
    }

    // MARK: Names

    static func sanitize(_ name: String, fallback: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        while s.hasPrefix(".") { s.removeFirst() }
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? fallback : String(s.prefix(200))
    }

    private func uniqueURL(in dir: URL, base: String, ext: String?, excluding: URL? = nil) -> URL {
        func make(_ name: String) -> URL {
            let u = dir.appendingPathComponent(name, isDirectory: ext == nil)
            return ext.map { u.appendingPathExtension($0) } ?? u
        }
        var url = make(base)
        var n = 2
        while fm.fileExists(atPath: url.path), url.standardizedFileURL.path.lowercased() != excluding?.standardizedFileURL.path.lowercased() {
            url = make("\(base) \(n)")
            n += 1
        }
        return url
    }

    static let welcomeText = """
    # Welcome to Type

    Type is a calm place to write. Your notebooks live in the sidebar, and each notebook holds pages like this one.

    ## Notebooks & pages

    - Create a notebook with ⇧⌘N and a page with ⌘N
    - A page is named after its first heading; drag a page onto another notebook to move it
    - Everything is saved automatically as plain Markdown files in your library folder

    ## Writing

    - Type `/` on an empty line for the insert menu
    - Paste a screenshot with ⌘V, then drag its corner to resize it
    - Press ⇧⌘F for **focus mode** and ⌃⌘T for *typewriter scrolling*
    - [ ] Try turning on **Hide Markdown syntax** in Settings ▸ Typography
    - [ ] Pick a typing sound in Settings ▸ Sound

    > Show the outline of this page with the button at the top right.
    """
}

/// Reads the library's folders and pages. Safe to call from any thread; headings
/// are cached by modification date so a rescan mostly just stats files.
final class LibraryScanner: @unchecked Sendable {
    struct Result {
        var notebooks: [Notebook]
        var pages: [URL: [PageInfo]]
    }

    private var rows: [URL: [String: PageInfo]] = [:]
    private let lock = NSLock()

    func scan(root: URL) -> Result {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles])) ?? []
        let previous = lock.withLock { rows }
        var pages: [URL: [PageInfo]] = [:]
        var notebooks: [Notebook] = []
        var seen: [URL: [String: PageInfo]] = [:]
        for dir in dirs {
            let values = try? dir.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            guard values?.isDirectory == true, values?.isPackage != true else { continue }
            let notebook = dir.standardizedFileURL
            let known = previous[notebook] ?? [:]
            var list: [PageInfo] = []
            var current: [String: PageInfo] = [:]
            let path = notebook.path
            let names = (try? fm.contentsOfDirectory(atPath: path)) ?? []
            for name in names.filter(FolderListing.isPage).sorted() {
                guard let date = FolderListing.date(of: path + "/" + name, visibleOnly: true) else { continue }
                let row: PageInfo
                // Swift strings compare equal across normalization forms. URLs can differ.
                if let old = known[name], old.modified == date, old.name.utf8.elementsEqual(name.utf8) {
                    row = old
                } else {
                    let url = notebook.appendingPathComponent(name, isDirectory: false).standardizedFileURL
                    row = PageInfo(url: url, modified: date, heading: FolderListing.heading(of: url))
                }
                current[name] = row
                list.append(row)
            }
            seen[notebook] = current
            pages[notebook] = list
            notebooks.append(Notebook(url: notebook, pageCount: list.count))
        }
        notebooks.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        lock.withLock { rows = seen }
        return Result(notebooks: notebooks, pages: pages)
    }
}

enum FolderListing {
    static func isPage(_ name: String) -> Bool {
        !name.hasPrefix(".") && LibraryStore.pageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func date(of path: String, visibleOnly: Bool = false) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0, !visibleOnly || info.st_flags & UInt32(UF_HIDDEN) == 0 else { return nil }
        let time = info.st_mtimespec
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }

    /// A complete, plain ASCII first line needs no Markdown parsing. Delegate
    /// markup, Unicode, malformed bytes and partial lines to the original reader.
    static func heading(of url: URL) -> String? {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = read(fd, &bytes, bytes.count)
        if count > 3, bytes[0] == 35, bytes[1] == 32,
           let end = bytes[..<count].firstIndex(of: 10) {
            let title = bytes[2..<end]
            if title.allSatisfy({ plain.contains($0) }) {
                let text = String(decoding: title, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { return text }
            }
        }
        return LibraryStore.heading(of: url)
    }

    private static let plain = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,:;()-".utf8)
}
