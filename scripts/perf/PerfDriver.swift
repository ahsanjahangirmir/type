import AppKit
import QuartzCore
import SwiftUI
import os

// PERF ONLY — lives outside the shipped app in scripts/perf/ and is injected only into
// temporary scratch builds under /tmp/type-perf-build/.
//
// Driven via `-libraryPath <scratch> -TypePerfScript script.json -TypePerfOut out.json`.
// Enforces all safety invariants fail-closed before touching files or windows:
//   - Bundle ID must start with "com.ajm.type.perf."
//   - Window opacity (-TypePerfAlpha) must be in 0.0...0.05 (default 0.02)
//   - -libraryPath must be passed explicitly and must never resolve under ~/Documents
//   - Window is non-activating, ignoresMouseEvents = true, and never becomes the system key window.

/// Tracks every stretch the main run loop is awake (with thread CPU time) and every point
/// a Core Animation transaction could commit.
final class RunLoopMeter {
    struct Span { var start, end, cpu: Double }
    struct Tick { var now, stamp: Double }
    nonisolated(unsafe) static let shared = RunLoopMeter()

    private(set) var spans: [Span] = []
    private(set) var commits: [Double] = []
    private(set) var ticks: [Tick] = []
    private var awake = CACurrentMediaTime()
    private var awakeCPU = RunLoopMeter.threadCPU()
    var onSleep: (() -> Void)?

    static func threadCPU() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
    static func processCPU() -> Double {
        var r = rusage(); getrusage(RUSAGE_SELF, &r)
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
    }

    func install() {
        spans.reserveCapacity(200_000); commits.reserveCapacity(200_000); ticks.reserveCapacity(100_000)
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { [unowned self] _, _ in
            awake = CACurrentMediaTime(); awakeCPU = Self.threadCPU()
        }
        // Core Animation commits in observers of both: before sleeping, and as a pass of the loop ends.
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue, true, CFIndex.max) { [unowned self] _, activity in
            let now = CACurrentMediaTime()
            commits.append(now)
            guard activity == .beforeWaiting else { return }
            let cpu = Self.threadCPU()
            spans.append(Span(start: awake, end: now, cpu: cpu - awakeCPU))
            awake = now; awakeCPU = cpu
            onSleep?()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), wake, .commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), sleep, .commonModes)
    }

    func tick(_ link: CADisplayLink) { ticks.append(Tick(now: CACurrentMediaTime(), stamp: link.timestamp)) }

    /// The last time the main thread was awake for more than `ms` at a stretch.
    func lastBusy(over ms: Double) -> Double { spans.last { $0.end - $0.start > ms / 1000 }?.end ?? 0 }

    /// Main-thread numbers between two times. Times in ms.
    func report(from: Double, to: Double, period: Double) -> [String: Double] {
        var busy = 0.0, cpu = 0.0, longest = 0.0, settle = from, over8 = 0.0, over100 = 0.0
        for s in spans.reversed() {
            if s.end <= from { break }
            guard s.start < to else { continue }
            let start = max(s.start, from), d = min(s.end, to) - start
            guard d > 0.0005 else { continue }   // the display link's own ticks are far shorter
            busy += d; cpu += s.cpu * (s.end > s.start ? d / (s.end - s.start) : 1); longest = max(longest, d)
            if d > 0.0083 { over8 += 1 }
            if d > 0.1 { over100 += 1 }
            if d > 0.004 { settle = max(settle, s.end) }
        }
        var dropped = 0.0, frames = 0.0, hitch = 0.0, worst = 0.0
        var previous: Tick?
        for t in ticks.reversed() {
            if let next = previous, next.now > from {
                let gap = next.stamp - t.stamp
                if t.now < to {
                    let missed = max(0, (gap / period).rounded() - 1)
                    dropped += missed; frames += 1; hitch += missed * period; worst = max(worst, gap)
                }
            }
            if t.now <= from { break }
            previous = t
        }
        return ["busy": busy * 1000, "cpu": cpu * 1000, "longest": longest * 1000, "settle": (settle - from) * 1000,
                "over8": over8, "over100": over100, "frames": frames, "dropped": dropped, "hitch": hitch * 1000, "worstGap": worst * 1000]
    }

    /// Time spent measuring, not to be counted as the app's.
    private var excluded: [(start: Double, end: Double)] = []
    func exclude(_ start: Double, _ end: Double) { excluded.append((start, end)) }

    func measuring(from: Double, to: Double) -> Double {
        excluded.reversed().prefix { $0.end > from }.filter { $0.start < to }.reduce(0) { $0 + $1.end - $1.start }
    }

    func busy(from: Double, to: Double) -> Double {
        var total = 0.0
        for s in spans.reversed() {
            if s.end <= from { break }
            if s.start < to { total += min(s.end, to) - max(s.start, from) }
        }
        for e in excluded.reversed() {
            if e.end <= from { break }
            if e.start < to { total -= min(e.end, to) - max(e.start, from) }
        }
        return max(0, total)
    }

    func firstCommit(after t: Double) -> Double? {
        var found: Double?
        for c in commits.reversed() { if c < t { break }; found = c }
        return found
    }
}

@MainActor
final class PerfDriver: NSObject {
    static let shared = PerfDriver()

    private static let perfBundlePrefix = "com.ajm.type.perf."
    private static let maxAllowedAlpha: Double = 0.05
    private static let defaultAlpha: Double = 0.02

    private let meter = RunLoopMeter.shared
    private weak var state: LibraryWindowState?
    private weak var controller: EditorController?
    private var window: NSWindow!
    private var link: CADisplayLink?
    private var onTick: (() -> Void)?
    private var activity: NSObjectProtocol?
    private var period = 1.0 / 120
    private var validatedAlpha: Double = PerfDriver.defaultAlpha
    private var validatedLibraryPath: String = ""
    private var validatedScriptPath: String = ""
    private var validatedOutPath: String = ""
    private var validatedTrashPath: String?
    private var simulatedKeyEnabled: Bool = true
    private var guardsVerified: Bool = false
    private var firstOrderRecord: [String: Any]?
    private var swizzledWindowClasses: Set<ObjectIdentifier> = []
    private static var preOrderInstalled = false
    private static var origOrder: (@convention(c) (AnyObject, Selector, NSWindow.OrderingMode, Int) -> Void)?
    private static var origOrderFront: (@convention(c) (AnyObject, Selector, AnyObject?) -> Void)?
    private static var origOrderFrontRegardless: (@convention(c) (AnyObject, Selector) -> Void)?
    private static var origSetAlphaValue: (@convention(c) (AnyObject, Selector, CGFloat) -> Void)?
    private static var origSetIgnoresMouseEvents: (@convention(c) (AnyObject, Selector, Bool) -> Void)?
    private static var origSetLevel: (@convention(c) (AnyObject, Selector, NSWindow.Level) -> Void)?
    private static var origSetCollectionBehavior: (@convention(c) (AnyObject, Selector, NSWindow.CollectionBehavior) -> Void)?
    private static var origIsKeyWindow: (@convention(c) (AnyObject, Selector) -> Bool)?
    private static let requiredCollectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    private var results: [[String: Any]] = []
    private var meta: [String: Any] = [:]
    private var launch: [String: Any] = [:]
    private var initTime = 0.0
    /// When the window was covered or uncovered (a covered window may stop drawing, so its frames mean nothing).
    private var occlusion: [(time: Double, visible: Bool)] = []
    private let signposter = OSSignposter(subsystem: "type.perf", category: .pointsOfInterest)

    struct SplitMix: RandomNumberGenerator {
        var s: UInt64
        init(seed: UInt64) { s = seed }
        mutating func next() -> UInt64 {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Optional lightweight counter hook for diagnosing hot paths during investigations.
    nonisolated(unsafe) private(set) static var counts: [String: Int] = [:]
    nonisolated static func hit(_ name: String) { if on { counts[name, default: 0] += 1 } }
    private nonisolated static let on = ProcessInfo.processInfo.arguments.contains("-TypePerfScript")
    private static func since(_ before: [String: Int]) -> [String: Int] {
        counts.mapValues { $0 }.reduce(into: [:]) {
            let n = $1.value - (before[$1.key] ?? 0)
            if n > 0 { $0[$1.key] = n }
        }
    }

    /// Where this window believes the pointer is (far away unless a scenario moves it).
    nonisolated(unsafe) static var pointer = NSPoint(x: -1000, y: -1000)

    // MARK: Fail-Closed Safety Guards

    private static let bundleSuffixPattern = #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#

    private static func refuse(_ message: String) -> Never {
        fputs("PERF SAFETY REFUSAL: \(message)\n", stderr)
        fflush(stderr)
        exit(2)
    }

    private static func isSameOrUnder(_ candidate: String, root: String) -> Bool {
        let c = (candidate as NSString).standardizingPath.lowercased()
        let r = (root as NSString).standardizingPath.lowercased()
        if r == "/" { return c == "/" }
        return c == r || c.hasPrefix(r + "/")
    }

    private static func isStrictlyUnder(_ candidate: String, root: String) -> Bool {
        let c = (candidate as NSString).standardizingPath.lowercased()
        let r = (root as NSString).standardizingPath.lowercased()
        if r == "/" { return c != "/" && c.hasPrefix("/") }
        return c.hasPrefix(r + "/")
    }

    private static func forbiddenTempRoots() -> [String] {
        var roots = ["/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp"]
        let nsTmp = NSTemporaryDirectory()
        if !nsTmp.isEmpty {
            roots.append(URL(fileURLWithPath: nsTmp).standardizedFileURL.path)
            roots.append(URL(fileURLWithPath: nsTmp).resolvingSymlinksInPath().standardizedFileURL.path)
        }
        if let envTmp = ProcessInfo.processInfo.environment["TMPDIR"], !envTmp.isEmpty {
            roots.append(URL(fileURLWithPath: envTmp).standardizedFileURL.path)
            roots.append(URL(fileURLWithPath: envTmp).resolvingSymlinksInPath().standardizedFileURL.path)
        }
        return roots.map { ($0 as NSString).standardizingPath.lowercased() }
    }

    /// Strict raw argv lookup that does not rely on UserDefaults.argumentDomain
    /// (which drops negative numbers like `-0.1` as separate flags).
    private static func rawFlagValue(_ flag: String) -> (present: Bool, value: String?) {
        let argv = Array(ProcessInfo.processInfo.arguments.dropFirst())
        var matches: [String?] = []
        for i in argv.indices {
            let arg = argv[i]
            if arg == flag {
                let next = (i + 1 < argv.count) ? argv[i + 1] : nil
                matches.append(next)
            } else if arg.hasPrefix(flag + "=") || arg == "-" + flag || arg.hasPrefix("-" + flag + "=") {
                refuse("malformed flag '\(arg)'; use '\(flag) <value>'")
            }
        }
        if matches.count > 1 {
            refuse("duplicate \(flag) flag is not allowed")
        }
        guard let first = matches.first else { return (false, nil) }
        return (true, first)
    }

    private static func parseStrictAlpha() -> Double {
        let lookup = rawFlagValue("-TypePerfAlpha")
        guard lookup.present else { return defaultAlpha }
        guard let raw = lookup.value else {
            refuse("-TypePerfAlpha requires a numeric value in 0.0...\(maxAllowedAlpha)")
        }
        if raw.isEmpty || raw.trimmingCharacters(in: .whitespacesAndNewlines) != raw || raw.hasPrefix("-") {
            refuse("-TypePerfAlpha '\(raw)' must be a non-negative finite number in 0.0...\(maxAllowedAlpha)")
        }
        guard let parsed = Double(raw), parsed.isFinite, parsed >= 0.0, parsed <= maxAllowedAlpha else {
            refuse("-TypePerfAlpha '\(raw)' must be a finite number in 0.0...\(maxAllowedAlpha)")
        }
        return parsed
    }

    private static func parseStrictBoolFlag(_ flag: String, defaultValue: Bool) -> Bool {
        let lookup = rawFlagValue(flag)
        guard lookup.present else { return defaultValue }
        guard let raw = lookup.value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            refuse("\(flag) requires a boolean value (YES/NO)")
        }
        switch raw {
        case "yes", "true", "1": return true
        case "no", "false", "0": return false
        default: refuse("\(flag) '\(raw)' must be YES or NO")
        }
    }

    private static func validateLibraryPath(_ rawPath: String?, label: String) -> String {
        guard let rawPath, !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            refuse("\(label) is required on the command line")
        }
        if rawPath.contains("\0") {
            refuse("\(label) contains invalid NUL character")
        }
        let expanded = (rawPath as NSString).expandingTildeInPath
        let stdPath = URL(fileURLWithPath: expanded).standardizedFileURL.path
        let realPath = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path

        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        let homeReal = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL.path
        let docs = URL(fileURLWithPath: home).appendingPathComponent("Documents").standardizedFileURL.path
        let docsReal = URL(fileURLWithPath: home).appendingPathComponent("Documents").resolvingSymlinksInPath().standardizedFileURL.path
        let tmpRoots = Set(forbiddenTempRoots())

        for candidate in [stdPath, realPath] {
            let lowered = (candidate as NSString).standardizingPath.lowercased()
            if candidate == "/" || candidate == home || candidate == homeReal || tmpRoots.contains(lowered) {
                refuse("\(label) '\(rawPath)' cannot be root, home, or a temp root directory")
            }
            if isSameOrUnder(candidate, root: docs) || isSameOrUnder(candidate, root: docsReal) {
                refuse("\(label) '\(rawPath)' resolves inside ~/Documents, which is strictly forbidden")
            }
            if isSameOrUnder(candidate, root: "/Applications/Type.app") {
                refuse("\(label) '\(rawPath)' resolves inside /Applications/Type.app, which is strictly forbidden")
            }
        }
        return realPath
    }

    private static func validateNotebookName(_ name: String, label: String = "notebook") -> String {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.contains("\\") || name.contains("\0") || name.hasPrefix(".") {
            refuse("invalid \(label) name '\(name)'")
        }
        return name
    }

    private static func validateRelativePageURL(_ relativePath: String, rootURL: URL) -> URL {
        if relativePath.isEmpty || relativePath.contains("\0") || relativePath.contains("\\") || relativePath.hasPrefix("/") || relativePath.hasPrefix("~") {
            refuse("invalid relative page path '\(relativePath)'")
        }
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else {
            refuse("page path '\(relativePath)' must be '<notebook>/<file>.md'")
        }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                refuse("page path '\(relativePath)' contains forbidden traversal component")
            }
        }
        _ = validateNotebookName(parts[0], label: "page notebook")

        let rootReal = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        if rootReal.lowercased() != shared.validatedLibraryPath.lowercased() {
            refuse("LibraryStore.rootURL '\(rootReal)' no longer matches validated library '\(shared.validatedLibraryPath)'")
        }

        // Reject symlinks escaping root along the target path.
        var cursor = URL(fileURLWithPath: rootReal, isDirectory: true)
        for part in parts {
            cursor.appendPathComponent(part)
            let resolved = cursor.resolvingSymlinksInPath().standardizedFileURL.path
            if !isStrictlyUnder(resolved, root: rootReal) {
                refuse("page path '\(relativePath)' escapes scratch library root")
            }
        }

        let targetURL = rootURL.appendingPathComponent(relativePath).standardizedFileURL
        let targetReal = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
        if !isStrictlyUnder(targetReal, root: rootReal) {
            refuse("page path '\(relativePath)' resolves outside scratch library root")
        }
        _ = validateLibraryPath(targetReal, label: "step page")
        return targetURL
    }

    private static func enforceSafetyGuards() -> (alpha: Double, libraryPath: String, scriptPath: String, outPath: String, trashPath: String?, simulateKey: Bool) {
        // 1. Isolated perf bundle identifier only, and CFBundleDocumentTypes must be stripped.
        guard let bundleID = Bundle.main.bundleIdentifier,
              bundleID.hasPrefix(perfBundlePrefix)
        else {
            refuse("bundle identifier must start with '\(perfBundlePrefix)' (got '\(Bundle.main.bundleIdentifier ?? "nil")')")
        }
        let suffix = String(bundleID.dropFirst(perfBundlePrefix.count))
        guard suffix.range(of: bundleSuffixPattern, options: .regularExpression) != nil else {
            refuse("invalid perf bundle identifier '\(bundleID)'")
        }
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") != nil {
            refuse("CFBundleDocumentTypes must be stripped from perf app Info.plist")
        }

        // 2. -TypePerfScript must ALWAYS be present and valid (never fall through to normal startup).
        let scriptFlag = rawFlagValue("-TypePerfScript")
        guard scriptFlag.present, let rawScript = scriptFlag.value, !rawScript.isEmpty, !rawScript.hasPrefix("-") else {
            refuse("-TypePerfScript <script.json> is required on every perf build launch")
        }
        let scriptPath = validateLibraryPath(rawScript, label: "-TypePerfScript")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: scriptPath, isDirectory: &isDir), !isDir.boolValue else {
            refuse("-TypePerfScript '\(rawScript)' does not point to an existing script file")
        }

        // 3. Explicit -libraryPath required in raw argv and strictly outside ~/Documents.
        let libFlag = rawFlagValue("-libraryPath")
        guard libFlag.present, let rawLib = libFlag.value, !rawLib.isEmpty, !rawLib.hasPrefix("-") else {
            refuse("-libraryPath <scratch> is required on the command line")
        }
        let libPath = validateLibraryPath(rawLib, label: "-libraryPath")
        guard rawLib.hasPrefix("/"), FileManager.default.fileExists(atPath: libPath, isDirectory: &isDir), isDir.boolValue else {
            refuse("-libraryPath '\(rawLib)' must be the absolute path of an existing directory")
        }
        // The app reads this through UserDefaults, which can drop a value it parses as something else
        // and would then fall back to ~/Documents/Type.
        guard UserDefaults.standard.string(forKey: "libraryPath") == rawLib else {
            refuse("-libraryPath '\(rawLib)' is not the library path the app would open")
        }
        // A notebook that is a link out of the library would be edited where it leads.
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: libPath)) ?? [] {
            let full = (libPath as NSString).appendingPathComponent(entry)
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: full)) != nil else { continue }
            if !isStrictlyUnder(URL(fileURLWithPath: full).resolvingSymlinksInPath().standardizedFileURL.path, root: libPath) {
                refuse("-libraryPath '\(rawLib)' holds a symlink that leads outside it: \(entry)")
            }
        }

        // 4. Opacity strictly parsed from raw argv (rejects -0.1, NaN, Inf, non-numeric, > 0.05).
        let alpha = parseStrictAlpha()

        // 5. Output path must be specified in raw argv and outside ~/Documents.
        let outFlag = rawFlagValue("-TypePerfOut")
        guard outFlag.present, let rawOut = outFlag.value, !rawOut.isEmpty, !rawOut.hasPrefix("-") else {
            refuse("-TypePerfOut <out.json> is required on the command line")
        }
        let outPath = validateLibraryPath(rawOut, label: "-TypePerfOut")

        // 6. Optional explicit trash dir (validated outside ~/Documents).
        let trashFlag = rawFlagValue("-TypePerfTrash")
        let trashPath: String?
        if trashFlag.present {
            guard let rawTrash = trashFlag.value, !rawTrash.isEmpty, !rawTrash.hasPrefix("-") else {
                refuse("-TypePerfTrash requires a valid scratch directory path")
            }
            trashPath = validateLibraryPath(rawTrash, label: "-TypePerfTrash")
        } else {
            trashPath = nil
        }

        let simulateKey = parseStrictBoolFlag("-TypePerfKey", defaultValue: true)

        return (alpha, libPath, scriptPath, outPath, trashPath, simulateKey)
    }

    // MARK: Start

    static func startIfRequested() {
        // PerfDriver is only injected into throwaway com.ajm.type.perf.* builds, so
        // unconditionally enforce all startup guards on EVERY launch (even with 0 args).
        let checked = enforceSafetyGuards()
        shared.validatedAlpha = checked.alpha
        shared.validatedLibraryPath = checked.libraryPath
        shared.validatedScriptPath = checked.scriptPath
        shared.validatedOutPath = checked.outPath
        shared.validatedTrashPath = checked.trashPath
        shared.simulatedKeyEnabled = checked.simulateKey
        shared.guardsVerified = true
        // Install NSWindow pre-order protections BEFORE NSApplication creates or shows any window.
        installPreOrderWindowProtections()
        shared.begin()
    }

    static func attach(state: LibraryWindowState, controller: EditorController) {
        guard shared.guardsVerified else {
            refuse("PerfDriver.attach called before startup guards were verified")
        }
        guard shared.state == nil else { return }
        let liveRoot = validateLibraryPath(LibraryStore.shared.rootURL.path, label: "LibraryStore.rootURL")
        if liveRoot.lowercased() != shared.validatedLibraryPath.lowercased() {
            refuse("LibraryStore.rootURL '\(liveRoot)' does not match validated -libraryPath '\(shared.validatedLibraryPath)'")
        }
        shared.state = state
        shared.controller = controller
        shared.launch["listingReady"] = shared.sinceStart()
    }

    private static let processStart: Double = {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let t = info.kp_proc.p_starttime
        let age = Date().timeIntervalSince1970 - (Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
        return CACurrentMediaTime() - age
    }()
    private func sinceStart(_ t: Double = CACurrentMediaTime()) -> Double { (t - Self.processStart) * 1000 }

    /// Installs class-level NSWindow protections before any window can ever order on screen.
    private static func installPreOrderWindowProtections() {
        guard !preOrderInstalled else { return }
        preOrderInstalled = true

        NSApplication.shared.setActivationPolicy(.accessory)

        let cls: AnyClass = NSWindow.self

        // Capture the genuine AppKit isKeyWindow IMP before any in-process simulation swizzles subclasses.
        if let m = class_getInstanceMethod(cls, #selector(getter: NSWindow.isKeyWindow)) {
            origIsKeyWindow = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector) -> Bool).self)
        }

        // Never allow any window in the perf process to become system key or main.
        let no: @convention(block) (AnyObject) -> Bool = { _ in false }
        for s in [#selector(getter: NSWindow.canBecomeKey), #selector(getter: NSWindow.canBecomeMain)] {
            class_replaceMethod(cls, s, imp_implementationWithBlock(no), "B@:")
        }
        let noop: @convention(block) (AnyObject) -> Void = { _ in }
        for s in [#selector(NSWindow.makeKey), #selector(NSWindow.makeMain)] {
            class_replaceMethod(cls, s, imp_implementationWithBlock(noop), "v@:")
        }

        // Clamp setAlphaValue: so nothing can ever raise window opacity above validatedAlpha.
        if let m = class_getInstanceMethod(cls, #selector(setter: NSWindow.alphaValue)) {
            let orig = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, CGFloat) -> Void).self)
            origSetAlphaValue = orig
            let block: @convention(block) (AnyObject, CGFloat) -> Void = { obj, value in
                let maxA = CGFloat(PerfDriver.shared.validatedAlpha)
                let clamped = min(max(value, 0.0), maxA)
                orig(obj, #selector(setter: NSWindow.alphaValue), clamped)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }

        // Keep click-through, window level, and non-activating space behavior locked against SwiftUI resets.
        if let m = class_getInstanceMethod(cls, #selector(setter: NSWindow.ignoresMouseEvents)) {
            let orig = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, Bool) -> Void).self)
            origSetIgnoresMouseEvents = orig
            let block: @convention(block) (AnyObject, Bool) -> Void = { obj, _ in
                orig(obj, #selector(setter: NSWindow.ignoresMouseEvents), true)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }

        if let m = class_getInstanceMethod(cls, #selector(setter: NSWindow.level)) {
            let orig = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, NSWindow.Level) -> Void).self)
            origSetLevel = orig
            let block: @convention(block) (AnyObject, NSWindow.Level) -> Void = { obj, _ in
                orig(obj, #selector(setter: NSWindow.level), .statusBar)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }

        if let m = class_getInstanceMethod(cls, #selector(setter: NSWindow.collectionBehavior)) {
            let orig = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, NSWindow.CollectionBehavior) -> Void).self)
            origSetCollectionBehavior = orig
            let block: @convention(block) (AnyObject, NSWindow.CollectionBehavior) -> Void = { obj, _ in
                orig(obj, #selector(setter: NSWindow.collectionBehavior), PerfDriver.requiredCollectionBehavior)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }

        // Swizzle order(_:relativeTo:) so protections are applied BEFORE any window ever enters WindowServer visibility.
        if let m = class_getInstanceMethod(cls, #selector(NSWindow.order(_:relativeTo:))) {
            let orig = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, NSWindow.OrderingMode, Int) -> Void).self)
            origOrder = orig
            let block: @convention(block) (AnyObject, NSWindow.OrderingMode, Int) -> Void = { obj, place, otherWin in
                if place != .out, let w = obj as? NSWindow {
                    MainActor.assumeIsolated { PerfDriver.shared.applyPreOrderProtections(w) }
                }
                orig(obj, #selector(NSWindow.order(_:relativeTo:)), place, otherWin)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }

        if let m = class_getInstanceMethod(cls, #selector(NSWindow.orderFront(_:))) {
            let orig = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector, AnyObject?) -> Void).self)
            origOrderFront = orig
            let block: @convention(block) (AnyObject, AnyObject?) -> Void = { obj, sender in
                if let w = obj as? NSWindow {
                    MainActor.assumeIsolated { PerfDriver.shared.applyPreOrderProtections(w) }
                }
                orig(obj, #selector(NSWindow.orderFront(_:)), sender)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }

        if let m = class_getInstanceMethod(cls, #selector(NSWindow.orderFrontRegardless)) {
            let orig = unsafeBitCast(method_getImplementation(m), to: (@convention(c) (AnyObject, Selector) -> Void).self)
            origOrderFrontRegardless = orig
            let block: @convention(block) (AnyObject) -> Void = { obj in
                if let w = obj as? NSWindow {
                    MainActor.assumeIsolated { PerfDriver.shared.applyPreOrderProtections(w) }
                }
                orig(obj, #selector(NSWindow.orderFrontRegardless))
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }

        // Redirect makeKeyAndOrderFront: to non-activating orderFrontRegardless after applying protections.
        if let m = class_getInstanceMethod(cls, #selector(NSWindow.makeKeyAndOrderFront(_:))) {
            let block: @convention(block) (AnyObject, AnyObject?) -> Void = { obj, _ in
                if let w = obj as? NSWindow {
                    MainActor.assumeIsolated { PerfDriver.shared.applyPreOrderProtections(w) }
                }
                if let origOFR = PerfDriver.origOrderFrontRegardless {
                    origOFR(obj, #selector(NSWindow.orderFrontRegardless))
                } else if let origOrd = PerfDriver.origOrder {
                    origOrd(obj, #selector(NSWindow.order(_:relativeTo:)), .above, 0)
                }
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
    }

    /// Applies non-key, click-through, low-opacity protections BEFORE the window ever becomes visible.
    private func applyPreOrderProtections(_ w: NSWindow) {
        preventSystemFocus(w)
        if let origSetAlpha = Self.origSetAlphaValue {
            origSetAlpha(w, #selector(setter: NSWindow.alphaValue), CGFloat(validatedAlpha))
        } else {
            w.alphaValue = CGFloat(validatedAlpha)
        }
        if let origIgnore = Self.origSetIgnoresMouseEvents {
            origIgnore(w, #selector(setter: NSWindow.ignoresMouseEvents), true)
        } else {
            w.ignoresMouseEvents = true
        }
        if let origLvl = Self.origSetLevel {
            origLvl(w, #selector(setter: NSWindow.level), .statusBar)
        } else {
            w.level = .statusBar
        }
        if let origBehav = Self.origSetCollectionBehavior {
            origBehav(w, #selector(setter: NSWindow.collectionBehavior), Self.requiredCollectionBehavior)
        } else {
            w.collectionBehavior = Self.requiredCollectionBehavior
        }
        if NSApplication.shared.activationPolicy() != .accessory {
            NSApplication.shared.setActivationPolicy(.accessory)
        }

        if firstOrderRecord == nil, !(w is NSPanel), w.contentView != nil, w.className != "TUINSWindow" {
            firstOrderRecord = [
                "wasVisible": w.isVisible,
                "alpha": Double(w.alphaValue),
                "ignoresMouseEvents": w.ignoresMouseEvents,
                "canBecomeKey": w.canBecomeKey,
                "canBecomeMain": w.canBecomeMain,
            ]
        }
    }

    private func begin() {
        initTime = CACurrentMediaTime()
        launch["appInit"] = sinceStart()
        // A window nobody is using would otherwise have its timers slowed.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "perf")
        meter.install()
        meter.onSleep = { [unowned self] in
            MainActor.assumeIsolated {
                if window == nil, let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.contentView != nil && $0.frame.width > 400 }) {
                    window = w
                    launch["firstFrame"] = sinceStart()
                    // Re-assert protections (already applied pre-order) and attach occlusion observer.
                    applyPreOrderProtections(w)
                    NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.occlusion.append((CACurrentMediaTime(), w.occlusionState.contains(.visible))) }
                    }
                }
                if launch["pageShown"] == nil, window != nil, let tv = controller?.textView, !tv.string.isEmpty { launch["pageShown"] = sinceStart() }
                if window != nil, launch["pageShown"] != nil { meter.onSleep = nil }
            }
        }
        Task { @MainActor in await self.run() }
    }

    private func run() async {
        let deadline = CACurrentMediaTime() + 60
        while (window == nil || state == nil), CACurrentMediaTime() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        guard let window, state != nil else { NSLog("PERF: no window"); exit(3) }

        // Double-check live library path before touching any pages.
        let liveRoot = Self.validateLibraryPath(LibraryStore.shared.rootURL.path, label: "LibraryStore.rootURL")
        if liveRoot.lowercased() != validatedLibraryPath.lowercased() {
            Self.refuse("LibraryStore.rootURL '\(liveRoot)' does not match validated -libraryPath '\(validatedLibraryPath)'")
        }

        await quiet(for: 0.5, cap: 20)
        let settled = max(meter.lastBusy(over: 4), Self.processStart)
        launch["settled"] = sinceStart(settled)
        launch["work"] = meter.report(from: Self.processStart, to: settled + 0.001, period: period)
        launch["footprint"] = footprint()

        // Pages go to a folder of their own, never the user's Trash.
        let binPath = validatedTrashPath ?? (validatedOutPath + ".trash")
        let bin = URL(fileURLWithPath: binPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        LibraryStore.shared.trash = { url in
            let dest = bin.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        if simulatedKeyEnabled { actKey(window) }
        period = 1.0 / Double(max(60, window.screen?.maximumFramesPerSecond ?? 120))
        let link = window.displayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(1 / period), maximum: Float(1 / period), preferred: Float(1 / period))
        link.add(to: .main, forMode: .common)
        self.link = link
        await quiet(for: 0.4, cap: 10)
        for _ in 0..<20 where !window.occlusionState.contains(.visible) { window.orderFrontRegardless(); try? await Task.sleep(for: .milliseconds(100)) }

        meta = ["library": LibraryStore.shared.rootURL.path, "hz": 1 / period, "bundle": Bundle.main.bundleIdentifier ?? "",
                "window": NSStringFromRect(window.frame), "screen": NSStringFromRect(window.screen?.frame ?? .zero), "alpha": window.alphaValue,
                "simulatedKey": simulatedKeyEnabled,
                "pages": LibraryStore.shared.pages.mapValues(\.count).reduce(into: [String: Int]()) { $0[$1.key.lastPathComponent] = $1.value }]
        let script = URL(fileURLWithPath: validatedScriptPath)
        guard let data = try? Data(contentsOf: script), let steps = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { NSLog("PERF: bad script"); exit(4) }
        for step in steps {
            await perform(step)
            write(done: false)
        }
        write(done: true)
        exit(0)
    }

    /// Ensures macOS will never grant this window system key/main status or steal user focus.
    private func preventSystemFocus(_ w: NSWindow) {
        guard let windowClass: AnyClass = object_getClass(w) else { return }
        let classID = ObjectIdentifier(windowClass)
        guard !swizzledWindowClasses.contains(classID) else { return }
        swizzledWindowClasses.insert(classID)
        let no: @convention(block) (AnyObject) -> Bool = { _ in false }
        for s in [#selector(getter: NSWindow.canBecomeKey), #selector(getter: NSWindow.canBecomeMain)] {
            class_replaceMethod(windowClass, s, imp_implementationWithBlock(no), "B@:")
        }
        let noop: @convention(block) (AnyObject) -> Void = { _ in }
        for s in [#selector(NSWindow.makeKey), #selector(NSWindow.makeMain)] {
            class_replaceMethod(windowClass, s, imp_implementationWithBlock(noop), "v@:")
        }
    }

    /// Simulates key/active state inside this process only (so SwiftUI/AppKit renders active
    /// selections, carets, and accepts synthetic NSEvents) while leaving real system focus
    /// untouched on whatever app the user is working in (never calling becomeMain/becomeKey).
    private func actKey(_ w: NSWindow) {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        let key: @convention(block) (AnyObject) -> NSWindow? = { [weak w] _ in w }
        let windowClass: AnyClass = object_getClass(w)!, appClass: AnyClass = object_getClass(NSApp)!
        for s in [#selector(getter: NSWindow.isKeyWindow), #selector(getter: NSWindow.isMainWindow)] {
            class_replaceMethod(windowClass, s, imp_implementationWithBlock(yes), "B@:")
        }
        for s in [#selector(getter: NSApplication.keyWindow), #selector(getter: NSApplication.mainWindow)] {
            class_replaceMethod(appClass, s, imp_implementationWithBlock(key), "@@:")
        }
        let pointer: @convention(block) (AnyObject) -> NSPoint = { _ in PerfDriver.pointer }
        class_replaceMethod(windowClass, #selector(getter: NSWindow.mouseLocationOutsideOfEventStream), imp_implementationWithBlock(pointer), "{CGPoint=dd}@:")
        class_replaceMethod(appClass, #selector(getter: NSApplication.isActive), imp_implementationWithBlock(yes), "B@:")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: w)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: w)
    }

    /// True system key window status (queries AppKit's real un-swizzled NSWindow.isKeyWindow).
    private var isSystemKeyWindow: Bool {
        guard let window, let orig = Self.origIsKeyWindow else { return false }
        return orig(window, #selector(getter: NSWindow.isKeyWindow))
    }

    /// Whether the menu bar follows this window (Go ▸ Open Quickly… is off without one).
    private var menusFollow: Bool {
        guard let go = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "Go" })?.submenu else { return false }
        go.update()
        return go.items.first { $0.title.hasPrefix("Open Quickly") }?.isEnabled == true
    }

    @objc private func tick(_ link: CADisplayLink) { meter.tick(link); onTick?() }

    private func write(done: Bool) {
        var m = meta
        m["menusFollow"] = menusFollow
        m["frontmost"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        m["key"] = isSystemKeyWindow
        m["canBecomeKey"] = window.canBecomeKey
        m["canBecomeMain"] = window.canBecomeMain
        m["ignoresMouseEvents"] = window.ignoresMouseEvents
        m["alpha"] = window.alphaValue
        if let firstOrderRecord { m["firstOrder"] = firstOrderRecord }
        m["visibleAtEnd"] = window.occlusionState.contains(.visible)
        m["coveredTimes"] = occlusion.filter { !$0.visible }.count
        m["done"] = done
        let out: [String: Any] = ["meta": m, "launch": launch, "results": results]
        let url = URL(fileURLWithPath: validatedOutPath)
        try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys, .prettyPrinted]).write(to: url, options: .atomic)
    }

    // MARK: Measuring

    /// Waits until the main thread has had no stretch over 4 ms for `seconds`.
    private func quiet(for seconds: Double, cap: Double) async {
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - max(start, meter.lastBusy(over: 4)) < seconds, CACurrentMediaTime() - start < cap {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    /// Whether the window was on screen all the time since `t`.
    private func seen(since t: Double) -> Bool {
        window.occlusionState.contains(.visible) && !occlusion.contains { $0.time > t && !$0.visible }
    }

    private func footprint() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1_048_576
    }

    /// One action on its own: everything the main thread does from it until the app is quiet again.
    private func one(window minimum: Double, cap: Double = 6, _ action: @escaping () -> Void) async -> [String: Double] {
        await quiet(for: 0.2, cap: 5)
        var t0 = 0.0, done = 0.0
        let cpu = RunLoopMeter.processCPU()
        let interval = signposter.beginInterval("action"), counted = Self.counts
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.02) {
                t0 = CACurrentMediaTime()
                DispatchQueue.main.async { action(); done = CACurrentMediaTime(); c.resume() }
            }
        }
        try? await Task.sleep(for: .seconds(minimum))
        await quiet(for: 0.15, cap: cap)
        let end = CACurrentMediaTime()
        signposter.endInterval("action", interval)
        var r = meter.report(from: t0, to: end, period: period)
        r["sync"] = (done - t0) * 1000
        r["first"] = ((meter.firstCommit(after: done) ?? end) - t0) * 1000
        r["process"] = (RunLoopMeter.processCPU() - cpu) * 1000
        r["window"] = (end - t0) * 1000
        r["visible"] = seen(since: t0) ? 1 : 0
        for (name, n) in Self.since(counted) { r["n:" + name] = Double(n) }
        return r
    }

    /// `count` actions at a steady rate from a dedicated thread, mirroring key repeat behavior.
    private func stream(count: Int, hz: Double, pauses: Set<Int> = [], pause: Double = 0, tail: Double = 1.2,
                        send: @escaping @Sendable (Int) -> Void, handled: () -> [(index: Int, start: Double, end: Double)]) async -> [String: Any] {
        await quiet(for: 0.3, cap: 5)
        let due = Locked([Double](repeating: 0, count: count)), from = CACurrentMediaTime() + 0.05
        let cpu = RunLoopMeter.processCPU()
        let interval = signposter.beginInterval("stream")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let thread = Thread {
                var t = from
                for i in 0..<count {
                    if pauses.contains(i) { t += pause }
                    let wait = t - CACurrentMediaTime()
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                    due.value[i] = t
                    send(i)
                    t += 1 / hz
                }
                c.resume()
            }
            thread.qualityOfService = .userInteractive
            thread.start()
        }
        let lastSent = CACurrentMediaTime()
        while handled().count < count, CACurrentMediaTime() - lastSent < 60 { try? await Task.sleep(for: .milliseconds(5)) }
        let caughtUp = CACurrentMediaTime()
        try? await Task.sleep(for: .seconds(tail))
        await quiet(for: 0.2, cap: 5)
        let end = CACurrentMediaTime()
        signposter.endInterval("stream", interval)
        var r: [String: Any] = meter.report(from: from, to: end, period: period)
        let marks = handled()
        var latency: [Double] = [], lag: [Double] = [], work: [Double] = []
        for m in marks where m.index < count {
            let commit = meter.firstCommit(after: m.end) ?? end
            latency.append((commit - due.value[m.index]) * 1000)
            lag.append((m.start - due.value[m.index]) * 1000)
            work.append((commit - m.start) * 1000)
        }
        r["latency"] = latency; r["lag"] = lag; r["work"] = work
        r["handled"] = marks.count; r["sent"] = count
        r["catchUp"] = max(0, caughtUp - lastSent) * 1000
        r["process"] = (RunLoopMeter.processCPU() - cpu) * 1000
        r["window"] = (end - from) * 1000
        r["visible"] = seen(since: from) ? 1 : 0
        return r
    }

    final class Locked<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: T
        init(_ v: T) { stored = v }
        var value: T {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            _modify { lock.lock(); defer { lock.unlock() }; yield &stored }
        }
    }

    /// Scrolls `scroll` at `speed` points a second, moved once a frame, and reports the frames.
    private func flick(_ scroll: NSScrollView, to target: CGFloat, speed: CGFloat, cap: Double) async -> [String: Any] {
        await quiet(for: 0.3, cap: 5)
        let clip = scroll.contentView
        let start = clip.bounds.origin.y, direction: CGFloat = target > start ? 1 : -1
        let from = CACurrentMediaTime()
        let interval = signposter.beginInterval("flick")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var finished = false
            onTick = { [unowned self] in
                guard !finished else { return }
                let t = CACurrentMediaTime() - from
                let bottom = (scroll.documentView?.frame.height ?? 0) - clip.bounds.height + scroll.contentInsets.bottom
                let limit = direction > 0 ? min(target, max(0, bottom)) : max(target, -scroll.contentInsets.top)
                var y = start + direction * speed * t
                let reached = direction > 0 ? y >= limit : y <= limit
                if reached { y = limit }
                clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
                scroll.reflectScrolledClipView(clip)
                if reached || t > cap { finished = true; onTick = nil; c.resume() }
            }
        }
        let end = CACurrentMediaTime()
        signposter.endInterval("flick", interval)
        var r: [String: Any] = meter.report(from: from, to: end, period: period)
        r["frameWork"] = meter.spans.reversed().prefix { $0.end > from }.filter { $0.start < end && $0.end - $0.start > 0.0002 }.map { ($0.end - $0.start) * 1000 }
        r["distance"] = Double(abs(clip.bounds.origin.y - start))
        r["window"] = (end - from) * 1000
        r["visible"] = seen(since: from) ? 1 : 0
        return r
    }

    // MARK: Finding things

    private var library: LibraryStore { .shared }
    private func notebookURL(_ name: String) -> URL? { library.notebooks.first { $0.name == name }?.url }

    private func otherNotebookURL(named preferred: String?) -> URL? {
        if let preferred, let url = notebookURL(preferred) { return url }
        return library.notebooks.first { $0.url != state?.notebook }?.url
    }

    private func scrollViews(_ v: NSView?) -> [NSScrollView] {
        guard let v else { return [] }
        return (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(scrollViews)
    }

    /// The sidebar's list: the tallest scroll view on the window's left that isn't the page.
    private var sidebar: NSScrollView? {
        scrollViews(window.contentView?.superview).filter { !($0.documentView is TypeTextView) && $0.convert($0.bounds, to: nil).minX < 60 && $0.bounds.width < 420 }
            .max { $0.bounds.height < $1.bounds.height }
    }
    private var pageScroll: NSScrollView? { controller?.textView?.enclosingScrollView }

    private func randomPages(_ n: Int, seed: Int) -> [URL] {
        var g = SplitMix(seed: UInt64(seed))
        let all = state!.pageOrder.filter { $0 != state!.page }
        return Array(all.shuffled(using: &g).prefix(n))
    }

    // MARK: Motion, as the eye sees it

    /// Walks presentation layers on each display refresh to detect visible movement.
    private final class Eye {
        struct Look { var time: Double; var moved: Bool; var changed: Bool }
        var looks: [Look] = []
        private let root: CALayer
        private var geometry = 0, all = 0
        init(_ root: CALayer) { self.root = root; (geometry, all) = sign() }

        func look(at time: Double) {
            let (g, a) = sign()
            looks.append(Look(time: time, moved: g != geometry, changed: a != all))
            (geometry, all) = (g, a)
        }

        private func sign() -> (Int, Int) {
            var g = Hasher(), a = Hasher()
            func q(_ v: CGFloat) -> Int { v.isFinite ? Int((v * 4).rounded()) : 0 }
            func walk(_ model: CALayer) {
                let l = model.presentation() ?? model
                if l.isHidden || l.opacity <= 0 { a.combine(0); return }
                for v in [l.position.x, l.position.y, l.bounds.origin.x, l.bounds.origin.y, l.bounds.width, l.bounds.height, l.transform.m11 * 50, l.transform.m12 * 50, l.transform.m41, l.transform.m42] { g.combine(q(v)) }
                a.combine(Int((l.opacity * 100).rounded()))
                if let c = model.contents { a.combine(ObjectIdentifier(c as AnyObject)) }
                if let c = l.backgroundColor { a.combine(Int(c.alpha * 100)) }
                for s in model.sublayers ?? [] { walk(s) }
            }
            walk(root)
            let gv = g.finalize(); a.combine(gv)
            return (gv, a.finalize())
        }
    }

    /// Runs `action` and watches presentation layers until still.
    private func watch(whole: Bool = false, still: Double = 0.25, cap: Double = 4, each: ((Double) -> Bool)? = nil, _ action: @escaping () -> Void) async -> [String: Any] {
        guard let content = window.contentView?.superview, let layer = whole ? content.layer : (sidebarColumn ?? content).layer else { return [:] }
        await quiet(for: 0.3, cap: 5)
        let eye = Eye(layer), cpu = RunLoopMeter.processCPU()
        var t0 = 0.0, done = 0.0, moving = each != nil, steps: [Double] = []
        let counted = Self.counts
        let interval = signposter.beginInterval("motion")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.02) { [self] in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    t0 = CACurrentMediaTime()
                    onTick = { [unowned self] in
                        let now = CACurrentMediaTime()
                        eye.look(at: now)
                        meter.exclude(now, CACurrentMediaTime())
                        if moving, let each {
                            let start = CACurrentMediaTime()
                            moving = each(now - t0)
                            steps.append((CACurrentMediaTime() - start) * 1000)
                        }
                    }
                    action(); done = CACurrentMediaTime(); c.resume()
                } }
            }
        }
        while true {
            try? await Task.sleep(for: .milliseconds(30))
            let now = CACurrentMediaTime(), last = eye.looks.last { $0.changed }?.time ?? t0
            if !moving, now - max(last, t0) > still, now - t0 > 0.45 { break }
            if now - t0 > cap { break }
        }
        onTick = nil
        signposter.endInterval("motion", interval)
        let end = CACurrentMediaTime()
        let moves = eye.looks.filter(\.moved).map(\.time)
        let first = moves.first ?? t0, settled = moves.last ?? t0
        var r: [String: Any] = meter.report(from: t0, to: max(settled, done) + 0.02, period: period)
        let expected = max(1, ((settled - first) / period).rounded() + 1)
        r["expected"] = expected; r["delivered"] = Double(moves.count)
        r["share"] = Double(moves.count) / expected * 100
        r["longestWait"] = (zip(moves.dropFirst(), moves).map { $0 - $1 }.max() ?? 0) * 1000
        r["firstMove"] = (first - t0) * 1000
        r["settled"] = (settled - t0) * 1000
        r["sync"] = (done - t0) * 1000
        r["first"] = ((meter.firstCommit(after: done) ?? end) - t0) * 1000
        r["process"] = (RunLoopMeter.processCPU() - cpu) * 1000
        if !steps.isEmpty { r["steps"] = steps }
        var refreshes: [[Double]] = [], at = t0
        let looks = eye.looks
        while at < settled + period {
            let next = at + period
            refreshes.append([(at - t0) * 1000, meter.busy(from: at, to: next) * 1000, looks.contains { $0.moved && $0.time >= at && $0.time < next } ? 1 : 0])
            at = next
        }
        r["refreshes"] = refreshes
        r["window"] = (end - t0) * 1000
        r["watching"] = meter.measuring(from: t0, to: end) / Double(max(1, eye.looks.count)) * 1000
        r["visible"] = seen(since: t0) ? 1 : 0
        r["counts"] = Self.since(counted)
        return r
    }

    /// The sidebar's column: the widest view around its list that is still no wider than a sidebar.
    private var sidebarColumn: NSView? {
        var v: NSView? = sidebar
        while let up = v?.superview, up.bounds.width < 420 { v = up }
        return v
    }

    private func mouse(_ type: NSEvent.EventType, at p: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
    }

    /// The middle of the notebook button above the list.
    private var headerPoint: NSPoint? {
        guard let list = sidebar else { return nil }
        let f = list.convert(list.bounds, to: nil)
        return NSPoint(x: f.midX, y: f.maxY + 4 + 17)
    }

    private func scrollSidebar(to fraction: Double) async {
        guard let list = sidebar else { return }
        let clip = list.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, (list.documentView?.frame.height ?? 0) - clip.bounds.height) * fraction))
        list.reflectScrolledClipView(clip)
        try? await Task.sleep(for: .milliseconds(350))
        await quiet(for: 0.3, cap: 5)
    }

    // MARK: Dragging

    /// A drag of one library item, as AppKit describes it to the view under the pointer.
    private final class Drag: NSObject, NSDraggingInfo {
        let draggingPasteboard: NSPasteboard
        weak var draggingDestinationWindow: NSWindow?
        var draggingLocation = NSPoint.zero
        let draggingSequenceNumber = Int.random(in: 1...1_000_000)
        init(_ url: URL, window: NSWindow) {
            draggingPasteboard = NSPasteboard(name: .init("TypePerfDrag"))
            draggingDestinationWindow = window
            super.init()
            let type = NSPasteboard.PasteboardType("com.ajm.type.library-item")
            draggingPasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setData(try! JSONEncoder().encode(LibraryItem(path: url.path)), forType: type)
            draggingPasteboard.writeObjects([item])
        }
        var draggingSourceOperationMask: NSDragOperation { [.move, .copy] }
        var draggedImageLocation: NSPoint { draggingLocation }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { draggingDestinationWindow }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func resetSpringLoading() {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }

    private func everyView(_ v: NSView?) -> [NSView] { v.map { [$0] + $0.subviews.flatMap(everyView) } ?? [] }

    /// The view AppKit would hand a library drag at `p` to: the innermost one there that takes it.
    private func taker(at p: NSPoint) -> NSView? {
        everyView(window.contentView?.superview).filter { v in
            "\(type(of: v))".contains("DraggingDestinationView") && v is NSDraggingDestination && !"\(type(of: v))".contains("AppKitPlatformViewHost") && !v.isHiddenOrHasHiddenAncestor && v.convert(v.visibleRect.intersection(v.bounds), to: nil).contains(p)
        }.min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    /// Goes to a notebook and (optionally) a page, untimed.
    private func go(_ notebook: String?, page: String?) async {
        guard let state else { return }
        if let page {
            let url = Self.validateRelativePageURL(page, rootURL: library.rootURL)
            state.page = url
            state.notebook = url.deletingLastPathComponent().standardizedFileURL
        } else if let notebook {
            let validName = Self.validateNotebookName(notebook)
            if let url = notebookURL(validName) {
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
                if !Self.isStrictlyUnder(resolved, root: validatedLibraryPath) {
                    Self.refuse("notebook '\(notebook)' resolves outside scratch library root")
                }
                if state.notebook != url { state.notebook = url }
            }
        }
        try? await Task.sleep(for: .milliseconds(500))
        await quiet(for: 0.4, cap: 10)
    }

    // MARK: Keys

    private final class KeyLog: @unchecked Sendable { var marks: [(index: Int, start: Double, end: Double)] = [] }

    private static func keyEvent(_ chars: String, code: UInt16, window: Int, flags: NSEvent.ModifierFlags = [], repeats: Bool = false, type: NSEvent.EventType = .keyDown) -> NSEvent? {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window,
                         context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: repeats, keyCode: code)
    }
    private static let codes: [Character: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, ".": 47, ",": 43, " ": 49]
    private static let prose = "the quiet river moved past the old stone bridge while we talked about nothing much, and the light went on changing over the water. "

    private func typeKeys(_ text: [Character], hz: Double, pauses: Set<Int>, pause: Double, tail: Double = 1.6) async -> [String: Any] {
        guard let tv = controller?.textView else { return [:] }
        window.makeFirstResponder(tv)
        let log = KeyLog(), number = window.windowNumber, before = (tv.string as NSString).length
        let r = await stream(count: text.count, hz: hz, pauses: pauses, pause: pause, tail: tail) { i in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let e = Self.keyEvent(String(text[i]), code: Self.codes[text[i]] ?? 49, window: number) else { return }
                    let start = CACurrentMediaTime()
                    self.window.sendEvent(e)
                    log.marks.append((i, start, CACurrentMediaTime()))
                }
            }
        } handled: { log.marks }
        var out = r
        out["typed"] = (tv.string as NSString).length - before
        return out
    }

    /// Puts the caret at the end of a plain paragraph near the middle of the page, in view.
    private func placeCaret(at fraction: Double = 0.5) {
        guard let tv = controller?.textView else { return }
        let ns = tv.string as NSString
        var loc = Int(Double(ns.length) * fraction), found = ns.length
        while loc < ns.length {
            let line = ns.lineRange(for: NSRange(location: loc, length: 0))
            let s = ns.substring(with: line).trimmingCharacters(in: .newlines)
            if s.count > 30, let f = s.first, f.isLetter, !s.contains("|") { found = line.location + (s as NSString).length; break }
            loc = NSMaxRange(line)
        }
        tv.setSelectedRange(NSRange(location: found, length: 0))
        tv.scrollRangeToVisible(NSRange(location: found, length: 0))
    }

    private func externalRewrite(_ directory: URL, count: Int, round: Int) {
        let resolvedDir = directory.resolvingSymlinksInPath().standardizedFileURL.path
        if !Self.isStrictlyUnder(resolvedDir, root: validatedLibraryPath) {
            Self.refuse("externalRewrite target '\(directory.path)' is outside scratch library root")
        }
        let code = """
        import os,sys
        d,n,r=sys.argv[1],int(sys.argv[2]),int(sys.argv[3])
        for f in sorted(x for x in os.listdir(d) if x.endswith('.md'))[:n]:
            p=os.path.join(d,f); t=open(p,encoding='utf-8').read().rstrip('\\n')
            open(p,'w',encoding='utf-8').write(t+'\\n'*(1+r%2))
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-c", code, resolvedDir, String(count), String(round)]
        try? p.run()
    }

    // MARK: Steps

    private func add(_ label: String, _ kind: String, _ samples: [[String: Any]], _ extra: [String: Any] = [:]) {
        results.append(["label": label, "kind": kind, "samples": samples, "footprint": footprint()].merging(extra) { a, _ in a })
        NSLog("PERF \(label) n=\(samples.count)")
    }

    private func perform(_ step: [String: Any]) async {
        guard let state, let controller else { return }
        let action = step["do"] as? String ?? "", label = step["label"] as? String ?? action
        let count = step["count"] as? Int ?? 20, seed = step["seed"] as? Int ?? 1, hz = step["hz"] as? Double ?? 12
        let wait = step["window"] as? Double ?? 0.8
        if step["notebook"] != nil || step["page"] != nil { await go(step["notebook"] as? String, page: step["page"] as? String) }
        var samples: [[String: Any]] = []

        switch action {
        case "go": break
        case "wait": try? await Task.sleep(for: .seconds(step["seconds"] as? Double ?? 1))
        case "footprint": add(label, "footprint", [])

        case "idle":
            let from = CACurrentMediaTime(), cpu = RunLoopMeter.processCPU(), seconds = step["seconds"] as? Double ?? 5
            link?.isPaused = true
            try? await Task.sleep(for: .seconds(seconds))
            var r = meter.report(from: from, to: CACurrentMediaTime(), period: period)
            r["process"] = (RunLoopMeter.processCPU() - cpu) * 1000
            r["visible"] = seen(since: from) ? 1 : 0
            link?.isPaused = false
            add(label, "idle", [r])

        case "openPages":
            for url in randomPages(count, seed: seed) {
                var r: [String: Any] = await one(window: wait) { state.page = url }
                r["bytes"] = (controller.textView?.string as NSString?)?.length ?? 0
                samples.append(r)
            }
            add(label, "action", samples)

        case "clickPages":
            var g = SplitMix(seed: UInt64(seed)), misses = 0
            for _ in 0..<count {
                guard let list = sidebar else { break }
                let clip = list.contentView, most = max(0, (list.documentView?.frame.height ?? 0) - clip.bounds.height)
                clip.scroll(to: NSPoint(x: 0, y: CGFloat.random(in: 0...max(1, most), using: &g)))
                list.reflectScrolledClipView(clip)
                try? await Task.sleep(for: .milliseconds(250))
                let frame = list.convert(list.bounds, to: nil), before = state.page
                let at = NSPoint(x: frame.minX + 90, y: frame.midY + CGFloat.random(in: -200...200, using: &g)), number = window.windowNumber
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                }
                NSApp.sendEvent(mouse(.leftMouseDown))
                try? await Task.sleep(for: .milliseconds(60))
                let changed = Locked(0.0)
                let watch = state.$page.dropFirst().sink { _ in if changed.value == 0 { changed.value = CACurrentMediaTime() } }
                var up = 0.0
                var r: [String: Any] = await one(window: wait) { up = CACurrentMediaTime(); NSApp.sendEvent(mouse(.leftMouseUp)) }
                watch.cancel()
                if state.page == before { misses += 1; continue }
                r["gesture"] = (changed.value - up) * 1000
                samples.append(r)
            }
            add(label, "action", samples, ["misses": misses])

        case "holdArrow":
            state.page = state.pageOrder.first
            try? await Task.sleep(for: .milliseconds(500))
            state.pageListFocusRequest += 1
            try? await Task.sleep(for: .milliseconds(600))
            let down = step["up"] as? Bool != true
            let log = KeyLog(), number = window.windowNumber
            let start = state.page
            if let e = Self.keyEvent("\u{F701}", code: 125, window: number, flags: [.function, .numericPad]) { window.sendEvent(e) }
            try? await Task.sleep(for: .milliseconds(500))
            let keys = state.page != start && step["via"] as? String != "state"
            let r = await stream(count: count, hz: hz) { i in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let t = CACurrentMediaTime()
                        if keys, let e = Self.keyEvent(down ? "\u{F701}" : "\u{F700}", code: down ? 125 : 126, window: number, flags: [.function, .numericPad], repeats: i > 0) {
                            self.window.sendEvent(e)
                        } else {
                            let urls = state.pageOrder, at = state.page.flatMap { urls.firstIndex(of: $0) } ?? 0
                            state.page = urls[min(max(at + (down ? 1 : -1), 0), urls.count - 1)]
                        }
                        log.marks.append((i, t, CACurrentMediaTime()))
                    }
                }
            } handled: { log.marks }
            var out = r
            out["realKeys"] = keys
            out["endedAt"] = state.page.flatMap { state.pageOrder.firstIndex(of: $0) } ?? -1
            add(label, "stream", [out])

        case "scrollSidebar":
            for _ in 0..<(step["count"] as? Int ?? 2) {
                guard let list = sidebar else { break }
                let speed = step["speed"] as? Double ?? 6000, cap = step["cap"] as? Double ?? 4
                samples.append(await flick(list, to: .greatestFiniteMagnitude, speed: speed, cap: cap))
                samples.append(await flick(list, to: -.greatestFiniteMagnitude, speed: speed, cap: cap))
            }
            add(label, "flick", samples, ["listHeight": Double(sidebar?.documentView?.frame.height ?? 0)])

        case "jumpSidebar":
            for i in 0..<(2 * (step["count"] as? Int ?? 3)) {
                guard let list = sidebar else { break }
                samples.append(await one(window: 0.4) {
                    let clip = list.contentView
                    clip.scroll(to: NSPoint(x: 0, y: i % 2 == 0 ? max(0, (list.documentView?.frame.height ?? 0) - clip.bounds.height) : -list.contentInsets.top))
                    list.reflectScrolledClipView(clip)
                })
            }
            add(label, "action", samples)

        case "switchNotebooks":
            let names = (step["between"] as? [String]).flatMap { $0.isEmpty ? nil : $0 } ?? Array(library.notebooks.prefix(2).map(\.name))
            guard !names.isEmpty else { break }
            for i in 0..<count {
                guard let url = notebookURL(names[i % names.count]) else { continue }
                var r: [String: Any] = await one(window: wait) { state.notebook = url }
                r["to"] = names[i % names.count]
                samples.append(r)
            }
            for name in Set(names).sorted() { add(label + " → " + name, "action", samples.filter { $0["to"] as? String == name }) }

        case "notebookList":
            let scrolled = step["scrolled"] as? Bool == true
            for i in 0..<(2 * count) {
                if scrolled, i % 2 == 0, let list = sidebar {
                    list.contentView.scroll(to: NSPoint(x: 0, y: min(3000, max(0, (list.documentView?.frame.height ?? 0) - list.contentView.bounds.height))))
                    list.reflectScrolledClipView(list.contentView)
                    try? await Task.sleep(for: .milliseconds(300))
                }
                var r: [String: Any] = await one(window: 0.7) { withAnimation(LibrarySidebar.spring) { state.notebookListOpen.toggle() } }
                r["open"] = state.notebookListOpen
                samples.append(r)
            }
            add(label + " open", "action", samples.filter { $0["open"] as? Bool == true })
            add(label + " close", "action", samples.filter { $0["open"] as? Bool == false })

        case "type":
            placeCaret(at: step["at"] as? Double ?? 0.5)
            try? await Task.sleep(for: .milliseconds(400))
            let text = Array((0..<count).map { Array(Self.prose)[$0 % Self.prose.count] })
            let every = step["burst"] as? Int ?? 40
            let pauses = Set(stride(from: every, to: count, by: every))
            var r = await typeKeys(text, hz: hz, pauses: pauses, pause: step["pause"] as? Double ?? 0.9)
            r["bytes"] = (controller.textView?.string as NSString?)?.length ?? 0
            r["pauses"] = pauses.sorted()
            add(label, "stream", [r])

        case "typeDuringRewrite":
            placeCaret()
            guard let dir = state.notebook else { break }
            let text = Array((0..<count).map { Array(Self.prose)[$0 % Self.prose.count] })
            let files = step["files"] as? Int ?? 200
            for (i, at) in [2.0, 5.0, 8.0].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + at) { self.externalRewrite(dir, count: files, round: seed + i) }
            }
            add(label, "stream", [await typeKeys(text, hz: hz, pauses: [], pause: 0)])

        case "rewrite":
            guard let dir = state.notebook else { break }
            let files = step["files"] as? Int ?? 200
            for i in 0..<count { samples.append(await one(window: 2.5) { self.externalRewrite(dir, count: files, round: seed + i) }) }
            add(label, "action", samples)

        case "search", "quick":
            let query = step["query"] as? String ?? "design system"
            let quick = action == "quick"
            if quick { samples.append(await one(window: 0.6) { state.navigation.toggleQuickly() }); add(label + " open panel", "action", samples) }
            for round in 0..<(step["count"] as? Int ?? 2) {
                let log = KeyLog()
                let r = await stream(count: query.count, hz: step["hz"] as? Double ?? 8, tail: 1.0) { i in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let t = CACurrentMediaTime(), q = String(query.prefix(i + 1))
                            if quick { state.navigation.quick.query = q } else { state.search.query = q }
                            log.marks.append((i, t, CACurrentMediaTime()))
                        }
                    }
                } handled: { log.marks }
                var out = r
                out["hits"] = quick ? state.navigation.quick.results.count : state.search.results.count
                add(label + (round == 0 ? " first" : " again"), "stream", [out])
                if quick { state.navigation.quick.query = "" } else {
                    let cleared = await one(window: 0.6) { state.search.clear() }
                    add(label + " clear", "action", [cleared])
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
            if quick { state.navigation.quick.close() }

        case "scrollPage":
            for _ in 0..<(step["count"] as? Int ?? 2) {
                guard let scroll = pageScroll else { break }
                let speed = step["speed"] as? Double ?? 6000
                samples.append(await flick(scroll, to: .greatestFiniteMagnitude, speed: speed, cap: 8))
                samples.append(await flick(scroll, to: -.greatestFiniteMagnitude, speed: speed, cap: 8))
            }
            add(label, "flick", samples, ["pageHeight": Double(pageScroll?.documentView?.frame.height ?? 0)])

        case "pageActions":
            let undo = UndoManager()
            guard let other = otherNotebookURL(named: step["to"] as? String) else { break }
            var all: [String: [[String: Any]]] = [:]
            for i in 0..<count {
                all["new page", default: []].append(await one(window: wait) { state.newPage() })
                guard let made = state.page else { break }
                all["rename", default: []].append(await one(window: wait) { state.rename(made, to: "Perf page \(i)", isNotebook: false) })
                guard let named = state.page else { break }
                all["tag", default: []].append(await one(window: wait) { PageTags.shared.toggle(.blue, for: named) })
                all["pin", default: []].append(await one(window: wait) { withAnimation(Motion.animation(.snappy(duration: 0.25))) { PageArrangement.shared.togglePin(named) } })
                state.page = state.pageAfterTrashing(named)
                try? await Task.sleep(for: .milliseconds(700))
                all["move", default: []].append(await one(window: wait) { state.move(named, to: other) })
                guard let doomed = randomPages(1, seed: seed + i).first else { break }
                state.page = doomed
                try? await Task.sleep(for: .milliseconds(700))
                all["trash", default: []].append(await one(window: wait) { state.trashPage(doomed, selecting: state.pageAfterTrashing(doomed), undoManager: undo) })
                all["undo trash", default: []].append(await one(window: wait) { undo.undo() })
            }
            for (k, v) in all.sorted(by: { $0.key < $1.key }) { add(label + " " + k, "action", v) }

        case "tagFilter":
            for i in 0..<(2 * count) {
                let tags = PageTags.shared.inUse(among: state.pageOrder)
                samples.append(await one(window: 0.6) {
                    withAnimation(Motion.animation(.snappy(duration: 0.22))) { state.tagFilter = i % 2 == 0 ? (tags.first ?? .red) : nil }
                })
            }
            add(label, "action", samples)

        case "toggleList":
            for i in 0..<(2 * count) {
                if let f = step["scrolledTo"] as? Double, !state.notebookListOpen { await scrollSidebar(to: f) }
                guard let p = headerPoint else { break }
                let was = state.notebookListOpen
                NSApp.sendEvent(mouse(.leftMouseDown, at: p))
                try? await Task.sleep(for: .milliseconds(70))
                var r = await watch { NSApp.sendEvent(self.mouse(.leftMouseUp, at: p)) }
                if state.notebookListOpen == was { NSLog("PERF: the header click did nothing (\(i))"); r["missed"] = 1 }
                r["open"] = state.notebookListOpen
                samples.append(r)
            }
            add(label + " opens", "motion", samples.filter { $0["open"] as? Bool == true })
            add(label + " closes", "motion", samples.filter { $0["open"] as? Bool == false })

        case "reorder":
            let speed = step["speed"] as? Double ?? 600
            var lifts: [[String: Any]] = [], drags: [[String: Any]] = [], scrolls: [[String: Any]] = [], drops: [[String: Any]] = [], afters: [[String: Any]] = []
            for i in 0..<count {
                await scrollSidebar(to: step["scrolledTo"] as? Double ?? 0)
                guard let list = sidebar else { break }
                let frame = list.convert(list.bounds, to: nil), down = i % 2 == 0
                let top = frame.maxY - 45, bottom = frame.minY + 45
                let from = down ? top : bottom, travel = min(step["distance"] as? Double ?? 940, Double(top - bottom))
                let row = Int((list.contentView.bounds.origin.y + (frame.maxY - from)) / 31)
                guard state.pageOrder.indices.contains(row) || state.pageOrder.count > 2 else { break }
                let page = state.pageOrder[min(max(row, 0), state.pageOrder.count - 1)]
                let before = state.pageOrder
                let drag = Drag(page, window: window)
                drag.draggingLocation = NSPoint(x: frame.midX, y: from)
                lifts.append(await watch { _ = LibraryDrag.item(forPage: page) })
                guard let view = taker(at: drag.draggingLocation) else { NSLog("PERF: nothing takes the drag"); break }
                var taken: [Int] = []
                var r = await watch(each: { t in
                    let d = min(speed * t, travel)
                    drag.draggingLocation.y = down ? from - d : from + d
                    taken.append(Int(view.draggingUpdated(drag).rawValue))
                    return d < travel
                }) { _ = view.draggingEntered(drag) }
                r["ops"] = taken; r["rows"] = travel / 31; r["taker"] = "\(type(of: view))"
                drags.append(r)
                if let seconds = step["autoscroll"] as? Double {
                    let edge = down ? frame.minY + 8 : frame.maxY - 8, y0 = list.contentView.bounds.origin.y
                    var s = await watch(cap: seconds + 3, each: { t in
                        drag.draggingLocation.y = edge
                        _ = view.draggingUpdated(drag)
                        return t < seconds
                    }) {}
                    s["scrolled"] = abs(Double(list.contentView.bounds.origin.y - y0))
                    scrolls.append(s)
                }
                drops.append(await watch {
                    if view.prepareForDragOperation(drag) { _ = view.performDragOperation(drag) }
                    view.concludeDragOperation(drag)
                })
                drops[drops.count - 1]["reordered"] = state.pageOrder != before ? 1 : 0
                afters.append(await watch { SidebarHover.shared.release() })
                LibraryDrag.page = nil
            }
            add(label + " lift", "motion", lifts)
            add(label + " drag", "motion", drags)
            if !scrolls.isEmpty { add(label + " autoscroll", "motion", scrolls) }
            add(label + " drop", "motion", drops)
            add(label + " pointer moves after", "motion", afters)

        case "dropOnNotebook":
            var overs: [[String: Any]] = [], drops: [[String: Any]] = []
            for i in 0..<count {
                if !state.notebookListOpen { withAnimation(LibrarySidebar.spring) { state.notebookListOpen = true } }
                try? await Task.sleep(for: .milliseconds(700))
                guard let list = sidebar, let page = state.pageOrder.dropFirst(5 + i).first else { break }
                let frame = list.convert(list.bounds, to: nil), names = AppSettings.shared.ordered(library.notebooks).map(\.name)
                let fallbackRow = names.firstIndex { $0 != state.notebook?.lastPathComponent } ?? min(1, max(0, names.count - 1))
                let row = (step["to"] as? String).flatMap { names.firstIndex(of: $0) } ?? fallbackRow
                let drag = Drag(page, window: window)
                _ = LibraryDrag.item(forPage: page)
                var view: NSView?
                let start = frame.maxY - 12, end = frame.maxY - CGFloat(row) * 31 - 15
                overs.append(await watch(each: { t in
                    let y = max(start - 400 * t, end)
                    drag.draggingLocation = NSPoint(x: frame.midX, y: y)
                    let next = self.taker(at: drag.draggingLocation)
                    if next !== view { view?.draggingExited(drag); view = next; _ = view?.draggingEntered(drag) } else { _ = view?.draggingUpdated(drag) }
                    return y > end
                }) {})
                let was = library.pages[state.notebook!]?.count
                drops.append(await watch { if let view { if view.prepareForDragOperation(drag) { _ = view.performDragOperation(drag) }; view.concludeDragOperation(drag) } })
                drops[drops.count - 1]["movedAway"] = library.pages[state.notebook!]?.count != was ? 1 : 0
                SidebarHover.shared.release(); LibraryDrag.page = nil
            }
            withAnimation(LibrarySidebar.spring) { state.notebookListOpen = false }
            try? await Task.sleep(for: .milliseconds(600))
            add(label + " over the notebooks", "motion", overs)
            add(label + " drop", "motion", drops)

        case "toggleSidebar":
            for _ in 0..<(2 * count) {
                samples.append(await watch(whole: true) { NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil) })
                samples[samples.count - 1]["open"] = state.columns != .detailOnly
            }
            add(label + " hides", "motion", samples.filter { $0["open"] as? Bool == false })
            add(label + " shows", "motion", samples.filter { $0["open"] as? Bool == true })

        case "hover":
            for i in 0..<count {
                guard let list = sidebar else { break }
                let frame = list.convert(list.bounds, to: nil), down = i % 2 == 0
                window.acceptsMouseMovedEvents = true
                if let e = NSEvent.enterExitEvent(with: .mouseEntered, location: NSPoint(x: frame.midX, y: frame.maxY - 30), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) {
                    everyView(sidebarColumn).filter { !$0.trackingAreas.isEmpty }.forEach { $0.mouseEntered(with: e) }
                }
                let takers = everyView(sidebarColumn).filter { v in v.trackingAreas.contains { $0.options.contains(.mouseMoved) } }
                samples.append(await watch(each: { t in
                    let d = min(900 * t, frame.height - 60), p = NSPoint(x: frame.midX, y: down ? frame.maxY - 30 - d : frame.minY + 30 + d)
                    Self.pointer = p
                    let e = self.mouse(.mouseMoved, at: p)
                    if t < 0.02 { NSApp.sendEvent(e) }
                    for v in takers where v.convert(v.visibleRect.intersection(v.bounds), to: nil).contains(p) { v.mouseMoved(with: e) }
                    return d < frame.height - 60
                }) {})
                samples[samples.count - 1]["takers"] = takers.map { "\(type(of: $0))" }
            }
            add(label, "motion", samples)

        case "contextMenu":
            for i in 0..<count {
                guard let list = sidebar else { break }
                let frame = list.convert(list.bounds, to: nil), p = NSPoint(x: frame.midX - 40, y: frame.midY + CGFloat(i * 31 % 300))
                guard let content = window.contentView?.superview, let hit = content.hitTest(content.superview?.convert(p, from: nil) ?? p) else { break }
                let e = mouse(.rightMouseDown, at: p)
                var items = 0
                samples.append(await one(window: 0.3) {
                    var v: NSView? = hit, menu: NSMenu?
                    while let view = v, menu == nil { menu = view.menu(for: e); v = view.superview }
                    menu?.update(); items = menu?.items.count ?? -1
                })
                samples[samples.count - 1]["items"] = items
            }
            add(label, "action", samples)

        case "dumpViews":
            let lines = everyView(sidebarColumn).map { v in
                "\(type(of: v)) \(NSStringFromRect(v.convert(v.bounds, to: nil))) drag=\(v.registeredDraggedTypes.map(\.rawValue)) track=\(v.trackingAreas.count)"
            }
            func layers(_ l: CALayer) -> Int { 1 + (l.sublayers ?? []).reduce(0) { $0 + layers($1) } }
            add(label, "dump", [], ["views": lines, "count": lines.count, "layers": sidebarColumn?.layer.map(layers) ?? 0])

        case "session": await session(step, count: count, seed: seed, label: label)
        default: NSLog("PERF: unknown step \(action)"); exit(5)  // never report done for a script that did not run
        }
    }

    /// `count` mixed actions, approximating an ordinary work session.
    private func session(_ step: [String: Any], count: Int, seed: Int, label: String) async {
        guard let state, let controller else { return }
        var g = SplitMix(seed: UInt64(seed))
        let requestedBooks = (step["notebooks"] as? [String])?.compactMap(notebookURL) ?? []
        let books = requestedBooks.isEmpty ? library.notebooks.map(\.url) : requestedBooks
        let queries = (step["queries"] as? [String]).flatMap { $0.isEmpty ? nil : $0 } ?? ["no", "note", "note pa"]
        var prints: [Double] = [footprint()], tally: [String: Int] = [:]
        let from = CACurrentMediaTime()
        for i in 0..<count {
            let roll = Int.random(in: 0..<100, using: &g)
            let kind: String
            switch roll {
            case ..<45: kind = "open"; if let p = state.pageOrder.randomElement(using: &g) { state.page = p }
            case ..<55: kind = "arrows"
                for _ in 0..<5 {
                    let urls = state.pageOrder, at = state.page.flatMap { urls.firstIndex(of: $0) } ?? 0
                    if !urls.isEmpty { state.page = urls[min(at + 1, urls.count - 1)] }
                    try? await Task.sleep(for: .milliseconds(60))
                }
            case ..<63: kind = "notebook"; if let nb = books.randomElement(using: &g) { state.notebook = nb }
            case ..<70: kind = "sidebar scroll"
                if let list = sidebar { _ = await flick(list, to: CGFloat.random(in: 0...6000, using: &g), speed: 8000, cap: 0.6) }
            case ..<78: kind = "page scroll"
                if let s = pageScroll { _ = await flick(s, to: CGFloat.random(in: 0...6000, using: &g), speed: 8000, cap: 0.6) }
            case ..<90: kind = "type"
                if let tv = controller.textView, state.page != nil {
                    window.makeFirstResponder(tv)
                    for c in Self.prose.prefix(15) {
                        if let e = Self.keyEvent(String(c), code: Self.codes[c] ?? 49, window: window.windowNumber) { window.sendEvent(e) }
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                }
            case ..<94: kind = "search"
                for q in queries { state.search.query = q; try? await Task.sleep(for: .milliseconds(120)) }
                try? await Task.sleep(for: .milliseconds(150))
                state.search.clear()
            case ..<97: kind = "tag"; if let p = state.page { PageTags.shared.toggle(.gray, for: p) }
            default: kind = "back"; if state.navigation.canGoBack { state.navigation.goBack() }
            }
            tally[kind, default: 0] += 1
            try? await Task.sleep(for: .milliseconds(170))
            if i % 25 == 24 { prints.append(footprint()) }
        }
        if let endName = step["endNotebook"] as? String, let nb = notebookURL(endName) {
            state.notebook = nb
        } else if let first = books.first {
            state.notebook = first
        }
        try? await Task.sleep(for: .milliseconds(800))
        await quiet(for: 0.4, cap: 10)
        prints.append(footprint())
        var r: [String: Any] = meter.report(from: from, to: CACurrentMediaTime(), period: period)
        r["footprints"] = prints; r["tally"] = tally
        r["visible"] = seen(since: from) ? 1 : 0
        add(label, "session", [r])
    }
}
