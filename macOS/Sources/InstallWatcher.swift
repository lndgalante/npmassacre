import CoreServices
import Foundation

/// A hint to rescan, never a source of paths for cleanup. Directory events are
/// coalesced by macOS, so a periodic scan still covers moves and missed changes.
final class InstallWatcher {
    static let changed = Notification.Name("npmassacre.installationChanged")
    private let stream: FSEventStreamRef

    init?(root: String) {
        guard !root.isEmpty else { return nil }
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagIgnoreSelf
        let callback: FSEventStreamCallback = { _, _, _, rawPaths, _, _ in
            // UseCFTypes lends the callback a CFArray for this invocation only.
            let paths = Unmanaged<NSArray>.fromOpaque(rawPaths).takeUnretainedValue()
            for case let path as String in paths
            where path.hasSuffix("/node_modules") || path.contains("/node_modules/") {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: InstallWatcher.changed, object: nil)
                }
                break
            }
        }
        guard
            let stream = FSEventStreamCreate(
                nil, callback, nil, [root] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2,
                FSEventStreamCreateFlags(flags))
        else { return nil }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "npmassacre.changes", qos: .utility))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
