import AppKit
import WebKit

/// A diagram drawn by Mermaid: its SVG (for HTML and PDF export) and the same picture as PDF
/// data (drawn in the editor, so it stays sharp at any size).
final class RenderedDiagram: @unchecked Sendable {
    let svg: String
    let pdf: Data
    /// The diagram's natural size, in points.
    let size: CGSize
    /// The PDF as an image (vector).
    let image: NSImage

    init(svg: String, pdf: Data, size: CGSize) {
        self.svg = svg
        self.pdf = pdf
        self.size = size
        let image = NSImage(data: pdf) ?? NSImage(size: size)
        image.size = size
        self.image = image
    }

    /// A bitmap of the diagram at `scale` times its size, as PNG (for Word and RTF).
    func png(scale: CGFloat = 3, background: NSColor? = nil) -> Data? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        if let background {
            background.setFill()
            NSRect(origin: .zero, size: size).fill()
        }
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

/// Why a diagram couldn't be drawn: the first line of Mermaid's message, and the line of code it names.
struct DiagramError: Error, Equatable, Sendable {
    var message: String
    /// 1-based line of the diagram's code, when Mermaid names one.
    var line: Int?

    /// The message's first meaningful line, calm and short.
    var summary: String {
        let lines = message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // "Parse error on line 2: … Expecting 'A', 'B', … got 'EOF'": say what was found, not the long list of what wasn't.
        if lines.first?.lowercased().hasPrefix("parse error") == true || message.contains("Expecting ") {
            let where_ = line.map { "Line \($0)" } ?? "The diagram"
            if let got = message.range(of: #"got '([^']+)'"#, options: .regularExpression) {
                let token = message[got].dropFirst(5).dropLast()
                if token == "EOF" || token == "NEWLINE" { return "\(where_) looks unfinished." }
                return "\(where_): didn’t expect “\(Self.readable(String(token)))” here."
            }
            return "\(where_) can’t be read."
        }
        if let first = lines.first, first.lowercased().contains("no diagram type detected") || first.lowercased().contains("unknowndiagram") {
            return "Start with a diagram type, such as “flowchart LR” or “sequenceDiagram”."
        }
        return Self.tidy(lines.first ?? "This diagram can’t be drawn.")
    }

    /// Mermaid's token names, in words.
    private static func readable(_ token: String) -> String {
        let names = ["SQE": "]", "PE": ")", "PS": "(", "SQS": "[", "DIAMOND_STOP": "}", "DIAMOND_START": "{", "PIPE": "|",
                     "MINUS": "-", "ARROW_POINT": "-->", "LINK": "link", "SEMI": ";", "COLON": ":", "NODE_STRING": "text"]
        return names[token] ?? token.lowercased()
    }

    private static func tidy(_ s: String) -> String {
        var s = s
        if s.count > 140 { s = String(s.prefix(139)) + "…" }
        return s
    }
}

/// What a render gives: a diagram, or why there isn't one.
enum DiagramResult: Sendable {
    case diagram(RenderedDiagram)
    case failure(DiagramError)

    var diagram: RenderedDiagram? { if case .diagram(let d) = self { d } else { nil } }
    var error: DiagramError? { if case .failure(let e) = self { e } else { nil } }
}

/// Draws Mermaid diagrams offline, one at a time, in a hidden web view that loads the copy of
/// Mermaid inside the app. Nothing is fetched from the network: every http(s) load is blocked, the
/// page reads no files, and Mermaid runs at its strict security level (no scripts or links in
/// diagrams). Results are kept by code and style.
@MainActor
final class DiagramRenderer: NSObject, WKNavigationDelegate {
    static let shared = DiagramRenderer()

    private struct Key: Hashable {
        let code: String
        let style: DiagramStyle
    }

    private var webView: WKWebView?
    private var window: NSWindow?
    private var loading: Task<Bool, Never>?
    private var loadContinuation: CheckedContinuation<Bool, Never>?
    private var cache: [Key: DiagramResult] = [:]
    private var order: [Key] = []
    private var inflight: [Key: Task<DiagramResult, Never>] = [:]
    private var tail: Task<Void, Never>?
    private var counter = 0
    /// The last size each diagram's code was drawn at (any style), so the page can keep room for it.
    private var lastSizes: [String: CGSize] = [:]
    private static let cacheLimit = 80

    /// A result already drawn for `code` in `style`, if any.
    func cached(_ code: String, style: DiagramStyle) -> DiagramResult? {
        cache[Key(code: Self.normalized(code), style: style)]
    }

    /// The size `code` was last drawn at, in any style.
    func lastSize(of code: String) -> CGSize? { lastSizes[Self.normalized(code)] }

    /// Draws `code` in `style`. Renders run one after another; asking again for one in progress waits for it.
    func render(_ code: String, style: DiagramStyle) async -> DiagramResult {
        let key = Key(code: Self.normalized(code), style: style)
        if let hit = cache[key] { return hit }
        if let running = inflight[key] { return await running.value }
        let previous = tail
        let task = Task { @MainActor [weak self] () -> DiagramResult in
            await previous?.value
            guard let self else { return .failure(DiagramError(message: "The diagram renderer went away.")) }
            return await self.perform(key)
        }
        inflight[key] = task
        tail = Task { _ = await task.value }
        let result = await task.value
        inflight[key] = nil
        store(result, for: key)
        return result
    }

    private func store(_ result: DiagramResult, for key: Key) {
        if cache[key] == nil { order.append(key) }
        cache[key] = result
        if let d = result.diagram { lastSizes[key.code] = d.size }
        while order.count > Self.cacheLimit { cache[order.removeFirst()] = nil }
    }

    /// Code as Mermaid reads it: Windows line endings and trailing blank lines make no difference.
    static func normalized(_ code: String) -> String {
        code.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Rendering

    private func perform(_ key: Key) async -> DiagramResult {
        guard !key.code.isEmpty else { return .failure(DiagramError(message: "This diagram is empty.")) }
        guard await ready(), let webView else {
            return .failure(DiagramError(message: "Diagrams can’t be drawn right now."))
        }
        counter += 1
        let id = "type-diagram-\(counter)"
        let config = key.style.configuration
        do {
            _ = try await webView.callAsyncJavaScript("typeSetFonts(css)", arguments: ["css": key.style.fontCSS], contentWorld: .page)
            let raw = try await webView.callAsyncJavaScript("return await typeRender(code, config, id, radius)",
                                                            arguments: ["code": key.code, "config": config, "id": id, "radius": key.style.radius],
                                                            contentWorld: .page)
            guard let out = raw as? [String: Any] else { return .failure(DiagramError(message: "Nothing was drawn.")) }
            if let message = out["error"] as? String {
                return .failure(DiagramError(message: message, line: (out["line"] as? NSNumber)?.intValue))
            }
            guard let svg = out["svg"] as? String, let w = (out["width"] as? NSNumber)?.doubleValue,
                  let h = (out["height"] as? NSNumber)?.doubleValue, w > 0, h > 0 else {
                return .failure(DiagramError(message: "Nothing was drawn."))
            }
            let size = CGSize(width: w, height: h)
            // Room enough that nothing is clipped, then the diagram's own rectangle as PDF.
            let needed = NSSize(width: max(800, w + 40), height: max(600, h + 40))
            if webView.frame.width < needed.width || webView.frame.height < needed.height {
                webView.setFrameSize(NSSize(width: max(needed.width, webView.frame.width), height: max(needed.height, webView.frame.height)))
                window?.setContentSize(webView.frame.size)
            }
            let pdfConfig = WKPDFConfiguration()
            pdfConfig.rect = CGRect(origin: .zero, size: size)
            pdfConfig.allowTransparentBackground = true
            let pdf = try await webView.pdf(configuration: pdfConfig)
            return .diagram(RenderedDiagram(svg: svg, pdf: pdf, size: size))
        } catch {
            return .failure(DiagramError(message: error.localizedDescription))
        }
    }

    // MARK: The web view

    /// Loads the page (once). False when Mermaid isn't in the app.
    private func ready() async -> Bool {
        if let loading { return await loading.value }
        let task = Task { @MainActor in await self.load() }
        loading = task
        let ok = await task.value
        if !ok { loading = nil }
        return ok
    }

    private func load() async -> Bool {
        guard let jsURL = Self.resource("mermaid.min", "js"), let htmlURL = Self.resource("diagram", "html"),
              let js = try? String(contentsOf: jsURL, encoding: .utf8), let html = try? String(contentsOf: htmlURL, encoding: .utf8) else { return false }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.suppressesIncrementalRendering = true
        let content = WKUserContentController()
        content.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // The page's content policy already blocks the network; without these rules too, nothing renders.
        guard let rules = await Self.blockNetworkRules() else { return false }
        content.add(rules)
        config.userContentController = content
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let view = WKWebView(frame: frame, configuration: config)
        view.navigationDelegate = self
        view.setValue(false, forKey: "drawsBackground")
        // Off screen and never shown: WebKit lays pages out properly only in a window.
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        self.window = window
        self.webView = view
        return await withCheckedContinuation { continuation in
            loadContinuation = continuation
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: ext)
            ?? Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Mermaid")
            ?? Bundle(for: DiagramRenderer.self).url(forResource: name, withExtension: ext)
    }

    /// A content rule that blocks every web address, so a diagram can never reach the network.
    static func blockNetworkRules() async -> WKContentRuleList? {
        let json = "[" + ["^https?://", "^wss?://", "^ftp://"].map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"# }.joined(separator: ",") + "]"
        return try? await WKContentRuleListStore.default()?.compileContentRuleList(forIdentifier: "TypeDiagramsOffline", encodedContentRuleList: json)
    }

    private func finishLoading(_ ok: Bool) {
        loadContinuation?.resume(returning: ok)
        loadContinuation = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Only the page itself, loaded from a string; never a link, a redirect or a frame.
        guard let url = action.request.url, url.scheme == "about" else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishLoading(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishLoading(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishLoading(false) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Start afresh on the next render.
        loading = nil
        self.webView = nil
        window?.close()
        window = nil
    }
}
