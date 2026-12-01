import AppKit

/// What Type puts on the pasteboard as Markdown: a fragment that reads the same
/// wherever it is pasted. Formatting cut by the selection is closed around the
/// copied text (part of a bold word copies as bold), text from inside a code
/// block copies as literal text, and link labels stay links.
extension TypeTextView {
    func portableMarkdown(for range: NSRange) -> String {
        let ns = string as NSString
        guard range.length > 0, NSMaxRange(range) <= ns.length else { return "" }
        let code = MarkdownStyler.scanBlocks(ns).code
        var out = ""
        var loc = range.location
        while loc < NSMaxRange(range) {
            let line = contentLineRange(at: loc)
            let segment = NSIntersectionRange(range, line)
            if segment.length > 0 {
                let raw = ns.substring(with: segment)
                if let block = code.first(where: { NSLocationInRange(line.location, $0) }) {
                    // Whole code blocks copy as they are; lines from inside one copy as plain text.
                    let whole = range.location <= block.location && NSMaxRange(range) >= NSMaxRange(block)
                    out += whole ? raw : MarkdownEscapes.escape(raw, linePrefix: segment.location == line.location ? "" : "x")
                } else if isFormattableLine(line) {
                    out += formattedMarkdown(of: segment, in: line)
                } else {
                    out += raw
                }
            }
            if NSMaxRange(line) < NSMaxRange(range) { out += "\n" }
            loc = NSMaxRange(line) + 1
        }
        return out
    }

    /// `segment` of `line` with every span it cuts closed around the copied part.
    private func formattedMarkdown(of segment: NSRange, in line: NSRange) -> String {
        let ns = string as NSString
        let text = ns.substring(with: line) as NSString
        var start = segment.location - line.location
        let end = NSMaxRange(segment) - line.location
        var out = ""
        let textStart = blockPrefixEnd(of: line) - line.location
        if start <= 0, textStart > 0 {
            out = text.substring(to: min(textStart, end))
            start = min(textStart, end)
        }
        let structure = InlineStructure(text as String)
        let copied = NSRange(location: start, length: end - start)
        guard structure.cuts(copied) else {
            return out + text.substring(with: copied)
        }
        // Rebuild the copied part from its characters and the formats each one has.
        out += InlineStructure.markdown(for: structure.runs(in: copied))
        return out
    }
}

/// The inline structure of one line: its spans and links, and the characters
/// that are their syntax. Used to rebuild part of a line as well-formed Markdown.
struct InlineStructure {
    struct Run: Equatable {
        var formats: Set<InlineFormat>
        var link: String?
        var text: String
    }

    let text: NSString
    let spans: [InlineSpan]
    /// Links (not images): the whole match, its label and its URL.
    let links: [(range: NSRange, label: NSRange, url: String)]
    /// Marker and link-syntax characters.
    let syntax: IndexSet

    init(_ line: String) {
        text = line as NSString
        spans = InlineFormatter.spans(in: line)
        links = InlineFormatter.links(in: line)
            .filter { $0.range(at: 1).length == 0 }
            .map { ($0.range, $0.range(at: 2), (line as NSString).substring(with: $0.range(at: 3))) }
        var syntax = IndexSet()
        for s in spans {
            syntax.insert(integersIn: s.open.location..<NSMaxRange(s.open))
            syntax.insert(integersIn: s.close.location..<NSMaxRange(s.close))
        }
        for l in links {
            syntax.insert(integersIn: l.range.location..<l.label.location)
            syntax.insert(integersIn: NSMaxRange(l.label)..<NSMaxRange(l.range))
        }
        self.syntax = syntax
    }

    /// Whether `range` takes part of a span or link (not all of it, not none of it).
    func cuts(_ range: NSRange) -> Bool {
        func cut(_ r: NSRange) -> Bool {
            NSIntersectionRange(r, range).length > 0 && !(r.location >= range.location && NSMaxRange(r) <= NSMaxRange(range))
        }
        return spans.contains { cut($0.range) } || links.contains { cut($0.range) }
    }

    /// Whether `range` holds or touches any span or link syntax.
    func touchesSyntax(_ range: NSRange) -> Bool {
        spans.contains { NSIntersectionRange($0.range, range).length > 0 } || links.contains { NSIntersectionRange($0.range, range).length > 0 }
    }

    /// The smallest range holding `range` and every span or link it cuts (so it can be rebuilt whole).
    func closure(of range: NSRange) -> NSRange {
        var r = range
        var grew = true
        while grew {
            grew = false
            for other in spans.map(\.range) + links.map(\.range) where NSIntersectionRange(other, r).length > 0 && NSUnionRange(other, r) != r {
                r = NSUnionRange(other, r)
                grew = true
            }
        }
        return r
    }

    /// The characters of `range` (syntax left out) as runs sharing formats and link.
    func runs(in range: NSRange) -> [Run] {
        var runs: [Run] = []
        for i in range.location..<NSMaxRange(range) where !syntax.contains(i) {
            append(text.substring(with: NSRange(location: i, length: 1)), formats: formats(at: i), link: link(at: i), to: &runs)
        }
        return runs
    }

    func formats(at i: Int) -> Set<InlineFormat> {
        spans.filter { NSLocationInRange(i, $0.content) }.reduce(into: Set<InlineFormat>()) { $0.formUnion($1.formats) }
    }

    func link(at i: Int) -> String? {
        links.first { NSLocationInRange(i, $0.label) }?.url
    }

    func append(_ c: String, formats: Set<InlineFormat>, link: String?, to runs: inout [Run]) {
        if let last = runs.last, last.formats == formats, last.link == link { runs[runs.count - 1].text += c } else { runs.append(Run(formats: formats, link: link, text: c)) }
    }

    /// Markdown for `runs`: each wrapped in its formats' markers and its link. Markers hug
    /// the text (whitespace at a run's edges goes outside them); a link's label keeps it.
    static func markdown(for runs: [Run]) -> String {
        var out = ""
        var i = 0
        while i < runs.count {
            guard let url = runs[i].link else {
                out += wrapped(runs[i])
                i += 1
                continue
            }
            // Consecutive runs with the same link share one label.
            var label = ""
            while i < runs.count, runs[i].link == url {
                label += wrapped(runs[i])
                i += 1
            }
            let lead = String(label.prefix { $0 == " " || $0 == "\t" })
            let trail = String(label.dropFirst(lead.count).reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
            let body = String(label.dropFirst(lead.count).dropLast(trail.count))
            out += body.isEmpty ? label : lead + "[" + body + "](" + url + ")" + trail
        }
        return out
    }

    private static func wrapped(_ run: Run) -> String {
        let body = run.text.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty, !run.formats.isEmpty else { return run.text }
        let lead = String(run.text.prefix { $0 == " " || $0 == "\t" })
        let trail = String(run.text.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
        let (open, close) = InlineFormatter.wrap(body, in: run.formats, before: nil, after: nil)
        return lead + open + body + close + trail
    }
}
