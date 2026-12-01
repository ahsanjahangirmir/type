import AppKit
import CoreText
import SwiftUI

/// What kind of typeface a family is, for filtering the font picker.
enum FontCategory: String, Codable, CaseIterable, Identifiable {
    case serif, sans, mono, display, script
    var id: String { rawValue }
    var label: String {
        switch self {
        case .serif: "Serif"
        case .sans: "Sans"
        case .mono: "Mono"
        case .display: "Display"
        case .script: "Script"
        }
    }
}

/// One font file in the catalogue.
struct CatalogueFace: Codable, Hashable {
    let path: String
    let postScriptName: String
    /// CSS weight, 100–900.
    let weight: Int
    let italic: Bool
}

/// A font family found in the catalogue folder.
struct CatalogueFamily: Codable, Hashable, Identifiable {
    var id: String { family }
    /// The family name the font files declare (what the editor asks Core Text for).
    let family: String
    /// The name shown in pickers (usually the catalogue folder's name).
    let name: String
    let folder: String
    let category: FontCategory
    /// All capitals, very condensed or decorative: fine for headings, hard to read as body text.
    let isDisplay: Bool
    let faces: [CatalogueFace]

    /// The face closest to `weight` in the given posture (falls back to the other posture).
    func face(weight: Int, italic: Bool) -> CatalogueFace? {
        let posture = faces.filter { $0.italic == italic }
        return (posture.isEmpty ? faces : posture).min { abs($0.weight - weight) < abs($1.weight - weight) }
    }

    static func shorter(_ a: String, _ b: String) -> String { a.count <= b.count ? a : b }

    /// Whether an upright face within 50 of `weight` exists.
    func hasWeight(_ weight: Int) -> Bool {
        faces.contains { !$0.italic && abs($0.weight - weight) <= 50 }
    }
}

/// Finds, classifies and loads the fonts in the user's font catalogue folder.
///
/// The catalogue is only ever read. Fonts are registered for Type's own process
/// (`CTFontManagerScope.process`), so nothing is installed on the Mac, and a family
/// is loaded only when it is first previewed or used.
enum FontCatalogue {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _families: [CatalogueFamily] = []
    nonisolated(unsafe) private static var registered: Set<String> = []
    nonisolated(unsafe) private static var loaded = false

    /// Where the scanned index is cached (in Caches: it can always be rebuilt from the folder),
    /// so the picker and saved fonts work at launch without rescanning.
    static var cacheURL: URL {
        let base = AppSettings.isTestHost
            ? FileManager.default.temporaryDirectory.appendingPathComponent("TypeTestHostFonts", isDirectory: true)
            : FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.ajm.type", isDirectory: true)
        return base.appendingPathComponent("Font Catalogue Index.json")
    }

    /// The catalogue's families, sorted by name.
    static var families: [CatalogueFamily] {
        loadCacheIfNeeded()
        lock.lock(); defer { lock.unlock() }
        return _families
    }

    static func family(named family: String) -> CatalogueFamily? {
        families.first { $0.family == family }
    }

    /// Replaces the index (after a scan) and caches it.
    static func setFamilies(_ families: [CatalogueFamily]) {
        lock.lock()
        _families = families
        loaded = true
        lock.unlock()
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(families).write(to: cacheURL, options: .atomic)
        } catch {
            NSLog("Type: couldn't cache the font catalogue index: \(error)")
        }
    }

    private static func loadCacheIfNeeded() {
        lock.lock()
        guard !loaded else { lock.unlock(); return }
        loaded = true
        lock.unlock()
        guard let data = try? Data(contentsOf: cacheURL),
              let cached = try? JSONDecoder().decode([CatalogueFamily].self, from: data) else { return }
        lock.lock()
        _families = cached
        lock.unlock()
    }

    /// Loads a catalogue family into Type so the editor can use it. Returns false when `family`
    /// isn't in the catalogue (an installed font, say) or its files are gone.
    @discardableResult
    static func ensureRegistered(_ family: String) -> Bool {
        lock.lock()
        if registered.contains(family) { lock.unlock(); return true }
        lock.unlock()
        guard let entry = Self.family(named: family) else { return false }
        var any = false
        for face in entry.faces where FileManager.default.fileExists(atPath: face.path) {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: face.path) as CFURL, .process, &error) {
                any = true
            } else if let code = error?.takeRetainedValue(), CFErrorGetCode(code) == CTFontManagerError.alreadyRegistered.rawValue {
                any = true
            }
        }
        if any {
            lock.lock()
            registered.insert(family)
            lock.unlock()
        }
        return any
    }

    /// A font for showing a family's name in the picker, read straight from its file (nothing is registered).
    static func previewFont(_ family: CatalogueFamily, size: CGFloat) -> NSFont? {
        guard let face = family.face(weight: 400, italic: false),
              let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: face.path) as CFURL) as? [CTFontDescriptor])?
                .first(where: { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String) == face.postScriptName })
                ?? (CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: face.path) as CFURL) as? [CTFontDescriptor])?.first
        else { return nil }
        return CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
    }

    // MARK: Scanning

    /// Reads every family in `root` (one folder per family, any depth of .otf/.ttf files inside).
    /// Pure: touches nothing but the files it reads.
    static func scan(root: URL) -> [CatalogueFamily] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        var result: [CatalogueFamily] = []
        for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            result += scanFolder(folder)
        }
        // Two folders can hold the same family (say Dahlia and Dahlia Condensed): keep one entry with every face.
        var merged: [CatalogueFamily] = []
        for family in result {
            if let i = merged.firstIndex(where: { $0.family == family.family }) {
                let known = Set(merged[i].faces.map(\.postScriptName))
                let first = merged[i]
                merged[i] = CatalogueFamily(family: first.family, name: CatalogueFamily.shorter(first.name, family.name), folder: first.folder,
                                            category: first.category, isDisplay: first.isDisplay,
                                            faces: first.faces + family.faces.filter { !known.contains($0.postScriptName) })
            } else {
                merged.append(family)
            }
        }
        return merged.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private struct Found {
        let face: CatalogueFace
        let family: String
        let isVariable: Bool
        let font: CTFont
    }

    private static func scanFolder(_ folder: URL) -> [CatalogueFamily] {
        let fm = FileManager.default
        let files = (fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? [])
            .filter { ["otf", "ttf"].contains($0.pathExtension.lowercased()) }
            // Prefer desktop files, and OpenType over TrueType, when the same face ships twice.
            .sorted { rank($0) < rank($1) }
        var byPostScript: [String: Found] = [:]
        var order: [String] = []
        for file in files {
            guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] else { continue }
            for d in descriptors {
                guard let ps = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String, byPostScript[ps] == nil,
                      let family = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String else { continue }
                let font = CTFontCreateWithFontDescriptor(d, 100, nil)
                let traits = CTFontCopyTraits(font) as? [CFString: Any] ?? [:]
                let weight = cssWeight(traits[kCTFontWeightTrait] as? CGFloat ?? 0)
                let symbolic = CTFontGetSymbolicTraits(font)
                let style = (CTFontDescriptorCopyAttribute(d, kCTFontStyleNameAttribute) as? String ?? "").lowercased()
                let italic = symbolic.contains(.traitItalic) || style.contains("italic") || style.contains("oblique")
                let axes = CTFontCopyVariationAxes(font) as? [Any] ?? []
                byPostScript[ps] = Found(face: CatalogueFace(path: file.path, postScriptName: ps, weight: weight, italic: italic),
                                         family: family, isVariable: !axes.isEmpty, font: font)
                order.append(ps)
            }
        }
        var found = order.compactMap { byPostScript[$0] }
        // A variable font often names itself "Family Variable": when the folder has static faces, those cover it.
        let staticFamilies = Set(found.filter { !$0.isVariable }.map(\.family))
        if !staticFamilies.isEmpty { found.removeAll { $0.isVariable && !staticFamilies.contains($0.family) } }
        let familyNames = found.reduce(into: [String]()) { if !$0.contains($1.family) { $0.append($1.family) } }
        return familyNames.compactMap { family in
            let members = found.filter { $0.family == family }
            // Static faces when there are any: a variable file alongside them would duplicate every weight.
            let statics = members.filter { !$0.isVariable }
            let chosen = statics.isEmpty ? members : statics
            guard let regular = chosen.filter({ !$0.face.italic }).min(by: { abs($0.face.weight - 400) < abs($1.face.weight - 400) }) ?? chosen.first
            else { return nil }
            let name = familyNames.count == 1 ? folder.lastPathComponent : cleanName(family)
            let (category, display) = classify(regular.font, name: name)
            return CatalogueFamily(family: family, name: name, folder: folder.lastPathComponent, category: category,
                                   isDisplay: display, faces: chosen.map(\.face))
        }
    }

    private static func rank(_ url: URL) -> Int {
        let path = url.path.lowercased()
        return (path.contains("/desktop/") ? 0 : 2) + (url.pathExtension.lowercased() == "otf" ? 0 : 1)
    }

    /// "DEMO JAF Bernina Sans" → "JAF Bernina Sans"; "Family VF" → "Family".
    static func cleanName(_ family: String) -> String {
        var name = family
        if name.hasPrefix("DEMO ") { name.removeFirst(5) }
        if name.hasSuffix(" VF") { name.removeLast(3) }
        return name
    }

    /// Core Text weight (-1…1) to CSS weight (100…900).
    static func cssWeight(_ trait: CGFloat) -> Int {
        let table: [(CGFloat, Int)] = [(-0.8, 100), (-0.6, 200), (-0.4, 300), (0, 400), (0.23, 500), (0.3, 600), (0.4, 700), (0.56, 800), (0.62, 900)]
        return table.min { abs($0.0 - trait) < abs($1.0 - trait) }!.1
    }

    /// Sorts a family into serif, sans, mono, display or script by looking at its letters:
    /// equal advances (mono), feet on the capital I (serif), a tapering I (script),
    /// a very narrow n or missing lowercase (display).
    static func classify(_ font: CTFont, name: String) -> (FontCategory, display: Bool) {
        let lower = name.lowercased()
        let symbolic = CTFontGetSymbolicTraits(font)
        let styleClass = (symbolic.rawValue & CTFontSymbolicTraits.traitClassMask.rawValue) >> 28

        var chars: [UniChar] = Array("imnaA".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count)
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advances, glyphs.count)

        let mono = symbolic.contains(.traitMonoSpace) || lower.contains("mono")
            || (glyphs[0] != 0 && glyphs[1] != 0 && abs(advances[0].width - advances[1].width) < 0.5)
        if mono { return (.mono, false) }

        let capHeight = max(1, CTFontGetCapHeight(font))
        var rects = [CGRect](repeating: .zero, count: glyphs.count)
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyphs, &rects, glyphs.count)
        let width = glyphs[2] != 0 ? advances[2].width / capHeight : 1
        // Lowercase as tall as the capitals: an all-caps or small-caps face.
        let lowerToUpper = rects[4].height > 0 ? rects[3].height / rects[4].height : 0
        let narrow = width < 0.62 || (width < 0.67 && lowerToUpper > 0.8)
        let noLowercase = glyphs[3] == 0 || glyphs[3] == glyphs[4] || lowerToUpper >= 0.93
        let keywords = ["display", "titling", "headline", "compressed", "condensed", "poster", "stencil", "caps"]
        let display = narrow || noLowercase || styleClass == 9 || keywords.contains { lower.contains($0) }

        let feet = serifRatio(font)
        if styleClass == 10 || (feet > 0 && feet < 0.6) { return (.script, false) }
        if feet == 0 || feet > 20 { return (.display, true) }
        if display { return (.display, true) }
        if (1...7).contains(styleClass) || feet >= 1.4 { return (.serif, false) }
        return (.sans, false)
    }

    /// Width of the capital I near the baseline divided by its width halfway up:
    /// about 1 for sans, well above 1 for serifs, below 1 for brush scripts, 0 when there is no I.
    private static func serifRatio(_ font: CTFont) -> CGFloat {
        var ch: UniChar = 73
        var glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1), glyph != 0, let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return 0 }
        let box = path.boundingBoxOfPath
        guard box.width > 0, box.height > 0 else { return 0 }
        let size = 200
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let scale = 180 / max(box.width, box.height)
        ctx.translateBy(x: 10 - box.minX * scale, y: 10 - box.minY * scale)
        ctx.scaleBy(x: scale, y: scale)
        ctx.addPath(path)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fillPath()
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        func inkWidth(at fraction: CGFloat) -> CGFloat {
            let row = size - 1 - Int(10 + box.height * scale * fraction)
            var minX = size, maxX = -1
            for x in 0..<size where data[row * size + x] > 128 { minX = min(minX, x); maxX = max(maxX, x) }
            return maxX < 0 ? 0 : CGFloat(maxX - minX + 1)
        }
        let middle = inkWidth(at: 0.5)
        return middle > 0 ? inkWidth(at: 0.025) / middle : 0
    }
}

/// The catalogue for SwiftUI: publishes the families and rescans the folder in the background.
@MainActor
final class FontLibrary: ObservableObject {
    static let shared = FontLibrary()

    @Published private(set) var families: [CatalogueFamily] = FontCatalogue.families
    @Published private(set) var isScanning = false
    /// False when the catalogue folder can't be found.
    @Published private(set) var folderFound = true

    private var scanTask: Task<Void, Never>?

    /// Rescans the catalogue folder (off the main thread) and refreshes the index.
    func refresh(path: String = AppSettings.shared.fontCataloguePath) {
        let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        var isDir: ObjCBool = false
        folderFound = FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) && isDir.boolValue
        guard folderFound else { return }
        scanTask?.cancel()
        isScanning = true
        scanTask = Task.detached(priority: .utility) {
            let scanned = FontCatalogue.scan(root: root)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                let before = Set(FontCatalogue.families)
                FontCatalogue.setFamilies(scanned)
                self.families = scanned
                self.isScanning = false
                // Fonts in use that come from the catalogue: restyle so a font that was missing appears.
                let settings = AppSettings.shared
                let inUse = [settings.fontToken(.body), settings.headingFontFamily, settings.codeFontFamily]
                if before != Set(scanned), inUse.contains(where: { FontCatalogue.family(named: $0) != nil }) {
                    settings.fontCatalogueVersion += 1
                }
            }
        }
    }
}

// MARK: - Resolving fonts

/// Weight of body text.
enum BodyWeight: String, CaseIterable, Identifiable {
    case light, regular, medium
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var css: Int { switch self { case .light: 300; case .regular: 400; case .medium: 500 } }
    var system: NSFont.Weight { switch self { case .light: .light; case .regular: .regular; case .medium: .medium } }
    /// `NSFontManager` weight (0–15, 5 is regular).
    var manager: Int { switch self { case .light: 3; case .regular: 5; case .medium: 6 } }
}

/// Turns the font names stored in settings into fonts.
///
/// A font is named by a token: a family name (installed or from the catalogue), or
/// `system:serif`, `system:sans`, `system:rounded` or `system:mono` for the built-in faces.
enum FontResolver {
    static let systemPrefix = "system:"

    static func token(for choice: FontChoice, family: String) -> String {
        choice == .custom ? family : systemPrefix + choice.rawValue
    }

    /// The font for `token`, or nil when the family can't be found.
    static func font(_ token: String, weight: BodyWeight = .regular, size: CGFloat) -> NSFont? {
        if token.hasPrefix(systemPrefix), let choice = FontChoice(rawValue: String(token.dropFirst(systemPrefix.count))) {
            return systemFont(choice, weight: weight, size: size)
        }
        guard !token.isEmpty else { return nil }
        FontCatalogue.ensureRegistered(token)
        return NSFontManager.shared.font(withFamily: token, traits: [], weight: weight.manager, size: size)
    }

    static func systemFont(_ choice: FontChoice, weight: BodyWeight = .regular, size: CGFloat) -> NSFont {
        let system = NSFont.systemFont(ofSize: size, weight: weight.system)
        switch choice {
        case .serif:
            return system.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        case .rounded:
            return system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        case .sans, .custom:
            return system
        case .mono:
            return .monospacedSystemFont(ofSize: size, weight: weight.system)
        }
    }

    /// `font` with the bold and italic traits added. A light or medium system face keeps its weight
    /// when only given the bold trait (bold text would look like the text around it), so then the
    /// face is made again at the bold weight.
    static func adding(bold: Bool, italic: Bool, to font: NSFont) -> NSFont {
        let current = font.fontDescriptor.symbolicTraits
        var traits = current
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        guard traits != current else { return font }
        let result = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
        guard bold, !result.fontDescriptor.symbolicTraits.contains(.bold), weight(of: result) <= weight(of: font) + 0.01 else { return result }
        var heavier: NSFont
        let name = font.fontName
        if name.hasPrefix(".") {
            let size = font.pointSize
            let system = NSFont.systemFont(ofSize: size, weight: .bold)
            if name.contains("Monospaced") {
                heavier = .monospacedSystemFont(ofSize: size, weight: .bold)
            } else if name.contains("NewYork") {
                heavier = system.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? system
            } else if name.contains("Rounded") {
                heavier = system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? system
            } else {
                heavier = system
            }
        } else {
            heavier = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        }
        guard weight(of: heavier) > weight(of: font) + 0.01 else { return result }
        if italic || current.contains(.italic), let slanted = NSFont(descriptor: heavier.fontDescriptor.withSymbolicTraits(heavier.fontDescriptor.symbolicTraits.union(.italic)), size: heavier.pointSize) {
            heavier = slanted
        }
        return heavier
    }

    /// A face's weight, from -1 (thinnest) to 1 (heaviest); 0 is regular.
    static func weight(of font: NSFont) -> CGFloat {
        let traits = CTFontCopyTraits(font as CTFont) as NSDictionary
        return (traits[kCTFontWeightTrait] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }

    /// Bold (or italic) version of `font`, keeping its family; the font itself when the family has none.
    static func convert(_ font: NSFont, bold: Bool, italic: Bool) -> NSFont {
        var result = font
        if bold { result = NSFontManager.shared.convert(result, toHaveTrait: .boldFontMask) }
        if italic { result = NSFontManager.shared.convert(result, toHaveTrait: .italicFontMask) }
        return result
    }

    /// The name shown for a token in pickers.
    static func displayName(_ token: String) -> String {
        if token.hasPrefix(systemPrefix), let choice = FontChoice(rawValue: String(token.dropFirst(systemPrefix.count))) {
            return switch choice {
            case .serif: "New York"
            case .sans: "SF Pro"
            case .rounded: "SF Pro Rounded"
            case .mono: "SF Mono"
            case .custom: "Custom"
            }
        }
        return FontCatalogue.family(named: token)?.name ?? token
    }
}
