#if os(macOS)
import CoreServices
import Foundation

/// Watches app folders with FSEvents and reports which app bundles changed
/// (added, removed or replaced), a few seconds after the changes settle.
public final class AppFolderWatcher: @unchecked Sendable {
    public typealias Handler = @Sendable (Set<String>) -> Void

    private var stream: FSEventStreamRef?
    private let handler: Handler
    private let queue = DispatchQueue(label: "com.badamsz.MacUpdateManager.watcher")

    public init(roots: [URL] = InventoryScanner.defaultSearchRoots, latency: TimeInterval = 5, handler: @escaping Handler) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<AppFolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.handler(Set(list.prefix(count).compactMap(AppFolderWatcher.bundlePath)))
        }
        let paths = roots.map(\.path) as CFArray
        stream = FSEventStreamCreate(nil, callback, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                     latency, FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    /// "/Applications/Foo.app/Contents/Info.plist" → "/Applications/Foo.app".
    static func bundlePath(_ path: String) -> String? {
        guard let range = path.range(of: ".app", options: .caseInsensitive) else { return nil }
        let end = range.upperBound
        guard end == path.endIndex || path[end] == "/" else { return nil }
        return String(path[..<end])
    }
}
#endif
