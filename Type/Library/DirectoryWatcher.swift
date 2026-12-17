import Foundation
import CoreServices

/// Watches a folder tree with FSEvents and calls `onChange` (debounced, on main)
/// with the paths that changed since the last call.
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: ([String], Bool) -> Void
    private var pending: DispatchWorkItem?
    private var mustScan = false
    private var changedPaths: Set<String> = []

    init(url: URL, onChange: @escaping ([String], Bool) -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
                .fire(Array(list.prefix(count)), flags: UnsafeBufferPointer(start: flags, count: count))
        }
        stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [url.resolvingSymlinksInPath().path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    func fire(_ paths: [String], flags: UnsafeBufferPointer<FSEventStreamEventFlags>) {
        let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
                                          kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
        if flags.contains(where: { $0 & lost != 0 }) { mustScan = true }
        changedPaths.formUnion(paths)
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let paths = Array(self.changedPaths)
            self.changedPaths = []
            let full = self.mustScan
            self.mustScan = false
            self.onChange(paths, full)
        }
        pending = work
        // FSEvents batches can arrive a stream latency apart during a bulk rewrite.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
