import Foundation
import NpmassacreCore

extension URL {
    /// Use the same on-disk spelling for a picked project and a scan root.
    /// Foundation can shorten /private/var to /var when resolving symlinks.
    var canonicalDirectoryPath: String {
        let resolved = resolvingSymlinksInPath()
        return (try? resolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? resolved.path
    }
}

struct Project: Equatable, Sendable {
    let index: UInt64
    let path: String
    let bytes: UInt64
    let needsReview: Bool

    var folder: String { (path as NSString).deletingLastPathComponent }
    var name: String { (folder as NSString).lastPathComponent }
}

enum Selection: Sendable {
    case all
    case project(UInt64)

    func projects(in projects: [Project]) -> [Project] {
        switch self {
        case .all: projects.filter { !$0.needsReview }
        case .project(let index): projects.filter { $0.index == index }
        }
    }
}

/// Keeps the Blood scan alive for exactly as long as its results are displayed
/// or under review. Only the scan that produced an index can act on it.
final class Scan: Sendable {
    private let handle: UInt64
    let projects: [Project]
    let skipped: UInt64
    let bytes: UInt64
    let shared: UInt64
    let bulkShared: UInt64

    enum Failure: Error {
        case cannotScan
        case invalidResult
    }

    init(root: String, home: String = NSHomeDirectory()) throws {
        let path = Array(root.utf8)
        let user = Array(home.utf8)
        var totals = npmassacre_DesktopTotals()
        let handle = npmassacre_scan(path, path.count, user, user.count, &totals)
        guard handle != 0 else { throw Failure.cannotScan }

        var projects = [Project]()
        var buffer = [UInt8](repeating: 0, count: 1024)
        for index in 0..<totals.count {
            var size: UInt64 = 0
            var needsReview = false
            let length = npmassacre_project(handle, index, &buffer, buffer.count, &size, &needsReview)
            guard length > 0, let length = Int(exactly: length) else {
                npmassacre_release(handle)
                throw Failure.invalidResult
            }
            if length > buffer.count {
                buffer = [UInt8](repeating: 0, count: length)
                guard npmassacre_project(handle, index, &buffer, length, &size, &needsReview) == length else {
                    npmassacre_release(handle)
                    throw Failure.invalidResult
                }
            }
            let path = String(decoding: buffer.prefix(length), as: UTF8.self)
            projects.append(Project(index: index, path: path, bytes: size, needsReview: needsReview))
        }
        self.handle = handle
        self.projects = projects
        skipped = totals.skipped
        shared = totals.shared
        bulkShared = totals.bulk_shared
        bytes = projects.reduce(totals.shared) { $0 + $1.bytes }
    }

    deinit {
        npmassacre_release(handle)
    }

    func remove(_ project: Project, individually: Bool) -> String? {
        guard project.index < projects.count, projects[Int(project.index)] == project else {
            return "This project is no longer in the scan."
        }
        var error = [UInt8](repeating: 0, count: 2048)
        if npmassacre_clean(handle, project.index, individually, &error, error.count) { return nil }
        let reason = String(decoding: error.prefix { $0 != 0 }, as: UTF8.self)
        return reason.isEmpty ? "Couldn’t remove the folder." : reason
    }
}

// Keep filesystem work off the main thread, including on Swift toolchains
// where nonisolated async functions inherit the caller's actor.
actor DiskWorker {
    func scan(root: String) throws -> Scan { try Scan(root: root) }

    func remove(_ project: Project, from scan: Scan, individually: Bool) -> String? {
        scan.remove(project, individually: individually)
    }
}
