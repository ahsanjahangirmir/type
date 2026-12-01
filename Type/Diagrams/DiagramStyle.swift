import AppKit

/// How a diagram is drawn: Type's look (the page's font, soft accent-tinted nodes, hairline
/// strokes, curved edges) in one theme's colors. Two equal styles draw identical diagrams, so a
/// style is part of the render cache's key.
struct DiagramStyle: Hashable, Sendable {
    /// Colors as "#RRGGBB", already resolved for Light or Dark.
    var page: String
    var ink: String
    var muted: String
    var accent: String
    var rule: String
    var highlight: String
    var dark: Bool
    /// A CSS font-family list.
    var fontFamily: String
    /// Text size in CSS pixels (points on screen).
    var fontSize: CGFloat
    /// `@font-face` rules for fonts that aren't installed (not part of the key: the family names them).
    var fontCSS: String = ""

    static func == (a: Self, b: Self) -> Bool {
        a.page == b.page && a.ink == b.ink && a.muted == b.muted && a.accent == b.accent && a.rule == b.rule
            && a.highlight == b.highlight && a.dark == b.dark && a.fontFamily == b.fontFamily && a.fontSize == b.fontSize
    }

    func hash(into h: inout Hasher) {
        h.combine(page); h.combine(ink); h.combine(accent); h.combine(dark); h.combine(fontFamily); h.combine(fontSize)
    }

    /// Corner radius of nodes and boxes.
    var radius: CGFloat { (fontSize * 0.6).rounded() }

    // MARK: Colors

    private func c(_ hex: String) -> RGB { RGB(hex) }
    /// `color` laid over the page at `amount` (0 = the page, 1 = the color).
    private func tint(_ hex: String, _ amount: Double) -> String { c(page).mixed(with: c(hex), amount).hex }

    /// The theme's accent turned around the color wheel by `degrees`, for charts and mind maps.
    private func hue(_ degrees: Double, saturation: Double = 1, amount: Double) -> String {
        c(page).mixed(with: c(accent).rotated(by: degrees, saturation: saturation), amount).hex
    }

    /// A soft wash of the accent over the page: the accent made light and clear first, so even a
    /// deep navy or a grey accent gives a visible tint rather than a muddy grey.
    private func wash(_ amount: Double) -> String {
        c(page).mixed(with: c(accent).rotated(by: 0, saturation: 1, brightness: dark ? 0.7 : 0.82), amount).hex
    }

    /// Colors for a chart's slices or a mind map's branches: the accent first, then its neighbours.
    private func series(_ amount: Double) -> [String] {
        [0, 150, 48, 210, 96, 300, 24, 180, 72, 250, 120, 330].map { hue(Double($0), saturation: 0.72, amount: amount) }
    }

    /// Mermaid's theme variables (the "base" theme, recoloured).
    var themeVariables: [String: Any] {
        let node = wash(dark ? 0.2 : 0.13)
        let border = c(page).mixed(with: c(ink).mixed(with: c(accent), 0.5), dark ? 0.34 : 0.26).hex
        let line = tint(ink, dark ? 0.52 : 0.46)
        let panel = wash(dark ? 0.07 : 0.05)
        let panelBorder = wash(dark ? 0.22 : 0.22)
        let soft = tint(muted, dark ? 0.16 : 0.1)
        let note = tint(highlight, dark ? 0.5 : 0.42)
        let strong = tint(accent, dark ? 0.5 : 0.42)
        var v: [String: Any] = [
            "darkMode": dark,
            "background": page,
            "fontFamily": fontFamily,
            "fontSize": "\(Int(fontSize))px",
            "primaryColor": node, "primaryTextColor": ink, "primaryBorderColor": border,
            "secondaryColor": soft, "secondaryTextColor": ink, "secondaryBorderColor": border,
            "tertiaryColor": panel, "tertiaryTextColor": ink, "tertiaryBorderColor": panelBorder,
            "mainBkg": node, "secondBkg": soft, "nodeBorder": border, "nodeTextColor": ink,
            "lineColor": line, "textColor": ink, "titleColor": ink,
            "clusterBkg": panel, "clusterBorder": panelBorder,
            "edgeLabelBackground": page,
            "noteBkgColor": note, "noteTextColor": ink, "noteBorderColor": tint(highlight, dark ? 0.7 : 0.8),
            // Sequence diagrams
            "actorBkg": node, "actorBorder": border, "actorTextColor": ink, "actorLineColor": tint(ink, dark ? 0.3 : 0.22),
            "signalColor": line, "signalTextColor": ink, "labelBoxBkgColor": node, "labelBoxBorderColor": border,
            "labelTextColor": ink, "loopTextColor": muted, "activationBkgColor": tint(accent, dark ? 0.26 : 0.16),
            "activationBorderColor": border, "sequenceNumberColor": page,
            // State and class diagrams
            "labelColor": ink, "altBackground": panel, "compositeBackground": panel, "compositeTitleBackground": node,
            "compositeBorder": panelBorder, "innerEndBackground": line, "specialStateColor": line, "stateBkg": node,
            "classText": ink,
            // Gantt
            "sectionBkgColor": tint(accent, dark ? 0.06 : 0.04), "altSectionBkgColor": page, "sectionBkgColor2": tint(accent, dark ? 0.1 : 0.07),
            "taskBkgColor": tint(accent, dark ? 0.3 : 0.2), "taskBorderColor": tint(accent, dark ? 0.55 : 0.45),
            "taskTextColor": ink, "taskTextOutsideColor": ink, "taskTextLightColor": ink, "taskTextDarkColor": ink, "taskTextClickableColor": accent,
            "activeTaskBkgColor": strong, "activeTaskBorderColor": accent,
            "doneTaskBkgColor": tint(muted, dark ? 0.22 : 0.16), "doneTaskBorderColor": tint(muted, dark ? 0.4 : 0.34),
            "critBkgColor": hue(150, saturation: 0.8, amount: dark ? 0.38 : 0.26), "critBorderColor": hue(150, saturation: 0.8, amount: 0.6),
            "gridColor": tint(ink, dark ? 0.14 : 0.1), "todayLineColor": accent, "excludeBkgColor": tint(ink, 0.04),
            // Pie
            "pieStrokeColor": page, "pieStrokeWidth": "2px", "pieOuterStrokeColor": tint(ink, 0.12), "pieOuterStrokeWidth": "1px",
            "pieTitleTextColor": ink, "pieSectionTextColor": ink, "pieLegendTextColor": ink, "pieOpacity": "1",
            "pieTitleTextSize": "\(Int(fontSize * 1.1))px", "pieSectionTextSize": "\(Int(fontSize * 0.86))px", "pieLegendTextSize": "\(Int(fontSize * 0.9))px",
            // Journeys, requirement and ER diagrams
            "fillType0": node, "fillType1": soft,
            "attributeBackgroundColorOdd": page, "attributeBackgroundColorEven": tint(accent, 0.04),
            "relationColor": line, "relationLabelColor": ink, "relationLabelBackground": page,
            "requirementBackground": node, "requirementBorderColor": border, "requirementTextColor": ink,
        ]
        for (n, color) in series(dark ? 0.46 : 0.34).enumerated() { v["pie\(n + 1)"] = color }
        // Mind maps and timelines colour each branch from the scale: soft, distinct, readable.
        for (n, color) in series(dark ? 0.24 : 0.16).enumerated() {
            v["cScale\(n)"] = color
            v["cScaleLabel\(n)"] = ink
            v["cScalePeer\(n)"] = c(color).mixed(with: c(ink), dark ? 0.2 : 0.12).hex
            v["cScaleInv\(n)"] = page
        }
        v["git0"] = accent
        return v
    }

    /// Strokes, weights and details Mermaid's theme variables don't reach.
    var themeCSS: String {
        let hair = dark ? 1.1 : 1
        return """
        .node rect, .node polygon, .node circle, .node ellipse, .node path, .node .label-container { stroke-width: \(hair)px; }
        .cluster rect { stroke-width: \(hair)px; }
        .flowchart-link, .edgePath .path, .transition, .relation, .messageLine0, .messageLine1, path.relation { stroke-width: 1.35px; }
        .messageLine1 { stroke-dasharray: 3 3; }
        .edgeLabel, .edgeLabel p, .edgeLabel span { background: \(page); color: \(muted); }
        .edgeLabel rect, .labelBkg { fill: \(page); opacity: 1; }
        .edgeLabel text, .edgeLabel tspan { fill: \(muted); }
        .cluster-label text, .cluster-label tspan, .cluster text { fill: \(muted); font-weight: 600; letter-spacing: 0.02em; }
        .actor { stroke-width: \(hair)px; }
        .actor-line { stroke-width: 1px; stroke-dasharray: 2 4; }
        .note { stroke-width: \(hair)px; }
        .loopLine { stroke-width: 1px; stroke-dasharray: 2 3; stroke: \(tint(ink, 0.3)); }
        .labelBox { stroke-width: \(hair)px; }
        .loopText, .loopText > tspan { fill: \(muted); }
        .sequenceNumber { fill: \(page); }
        circle.sequenceNumber, .sequenceNumber circle { fill: \(accent); stroke: none; }
        .pieCircle { stroke-width: 2px; }
        .pieTitleText { font-weight: 600; }
        .mindmap-node .node-bkg, .mindmap-node rect, .mindmap-node path { stroke-width: 0; }
        .mindmap-edges path, .edge { stroke-width: 1.6px; }
        .section-root rect, .section-root path, .section-root circle { fill: \(tint(accent, dark ? 0.42 : 0.3)); }
        .section-root text { fill: \(ink); font-weight: 600; }
        .timeline-node path, .timeline-node rect { stroke-width: 0; }
        .grid .tick line { stroke-width: 1px; opacity: 0.7; }
        .grid path { stroke-width: 0; }
        .titleText { font-weight: 600; fill: \(ink); }
        .sectionTitle { fill: \(muted); }
        .task { stroke-width: 1px; }
        .today { stroke-width: 1.5px; }
        .statediagram-state rect.basic, .statediagram-state rect.divider { stroke-width: \(hair)px; }
        .classGroup rect, .classGroup line { stroke-width: \(hair)px; }
        text.actor > tspan, .label text, text { font-family: \(fontFamily); }
        """
    }

    /// The Mermaid configuration for this style.
    var configuration: [String: Any] {
        let spacing = fontSize * 2.5
        let charts: [String: Any] = ["useMaxWidth": false]
        return [
            "startOnLoad": false,
            "securityLevel": "strict",
            "suppressErrorRendering": true,
            "theme": "base",
            "look": "classic",
            "htmlLabels": false,
            "fontFamily": fontFamily,
            "themeVariables": themeVariables,
            "themeCSS": themeCSS,
            "flowchart": ["curve": "basis", "htmlLabels": false, "useMaxWidth": false, "padding": fontSize,
                          "nodeSpacing": spacing, "rankSpacing": spacing * 1.1, "diagramPadding": 8],
            "sequence": ["useMaxWidth": false, "mirrorActors": false, "actorMargin": spacing * 1.4, "boxMargin": 10,
                         "messageMargin": spacing * 0.8, "noteMargin": 12, "diagramMarginX": 8, "diagramMarginY": 8,
                         "actorFontFamily": fontFamily, "noteFontFamily": fontFamily, "messageFontFamily": fontFamily,
                         "actorFontSize": fontSize, "noteFontSize": fontSize * 0.9, "messageFontSize": fontSize * 0.92],
            "class": ["useMaxWidth": false, "htmlLabels": false, "diagramPadding": 8],
            "state": ["useMaxWidth": false, "diagramPadding": 8],
            "er": ["useMaxWidth": false, "diagramPadding": 8],
            "gantt": ["useMaxWidth": false, "barHeight": (fontSize * 1.45).rounded(), "barGap": 6, "topPadding": fontSize * 3,
                      "leftPadding": fontSize * 6, "gridLineStartPadding": fontSize * 2, "fontSize": fontSize * 0.86,
                      "sectionFontSize": fontSize * 0.86, "numberSectionStyles": 2],
            "pie": ["useMaxWidth": false, "textPosition": 0.7],
            "mindmap": ["useMaxWidth": false, "padding": fontSize * 0.9],
            "timeline": ["useMaxWidth": false, "padding": 8],
            "journey": charts, "gitGraph": charts, "quadrantChart": charts, "xyChart": charts,
            "requirement": charts, "sankey": charts, "block": charts, "architecture": charts,
        ]
    }
}

/// A plain sRGB color for the style's arithmetic.
struct RGB {
    var r, g, b: Double

    init(r: Double, g: Double, b: Double) { (self.r, self.g, self.b) = (r, g, b) }

    init(_ hex: String) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s.prefix(6), radix: 16) ?? 0
        r = Double(v >> 16 & 0xFF) / 255; g = Double(v >> 8 & 0xFF) / 255; b = Double(v & 0xFF) / 255
    }

    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? color
        r = Double(c.redComponent); g = Double(c.greenComponent); b = Double(c.blueComponent)
        let a = Double(c.alphaComponent)
        if a < 1 { r *= a; g *= a; b *= a }
    }

    var hex: String {
        func byte(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    func mixed(with o: RGB, _ t: Double) -> RGB {
        RGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t)
    }

    /// The same color turned `degrees` around the hue wheel, its saturation scaled.
    func rotated(by degrees: Double, saturation factor: Double, brightness floor: Double = 0.55) -> RGB {
        let ns = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        // Grey accents (Graphite) still give charts distinct, quiet hues.
        let sat = max(Double(s), 0.38) * factor
        let hue = (Double(h) + degrees / 360).truncatingRemainder(dividingBy: 1)
        let out = NSColor(hue: hue, saturation: sat, brightness: max(Double(v), floor), alpha: 1).usingColorSpace(.sRGB)!
        return RGB(r: Double(out.redComponent), g: Double(out.greenComponent), b: Double(out.blueComponent))
    }
}
