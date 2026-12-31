import Foundation
import Testing

@testable import MenuBar

/// Every test owns its entire tree, including the destinations of links.
private final class Fixture {
    let files = FileManager.default
    let root: URL

    init() throws {
        root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try files.createDirectory(at: root, withIntermediateDirectories: false)
    }

    deinit { try? files.removeItem(at: root) }

    @discardableResult
    func install(_ name: String, manifest: Bool = true) throws -> URL {
        let project = root.appendingPathComponent(name)
        let modules = project.appendingPathComponent("node_modules")
        try files.createDirectory(at: modules.appendingPathComponent("pkg"), withIntermediateDirectories: true)
        if manifest { try Data("{}".utf8).write(to: project.appendingPathComponent("package.json")) }
        return modules
    }

    func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) }
}

@Test func scanAndCleanOne() async throws {
    let tree = try Fixture()
    let modules = try tree.install("apps/studio")
    let other = try tree.install("archived/studio")
    let marker = other.appendingPathComponent("keep")
    try Data("untouched".utf8).write(to: marker)
    try tree.files.createSymbolicLink(at: modules.appendingPathComponent("linked"), withDestinationURL: other)
    let worker = DiskWorker()
    let scan = try await worker.scan(root: tree.root.path)
    let project = try #require(scan.projects.first { $0.path == modules.path })
    #expect(project.bytes == 4096)
    #expect(Selection.project(project.index).projects(in: scan.projects) == [project])
    #expect(await worker.remove(project, from: scan, individually: true) == nil)
    #expect(!tree.exists(modules))
    #expect(tree.exists(modules.deletingLastPathComponent().appendingPathComponent("package.json")))
    #expect(try Data(contentsOf: marker) == Data("untouched".utf8))
    let after = try await worker.scan(root: tree.root.path)
    #expect(after.projects.map(\.path) == [other.path])
}

@Test func bulkCleanupRequiresARegularManifest() throws {
    let tree = try Fixture()
    let normal = try tree.install("ordinary")
    let stray = try tree.install("manual", manifest: false)
    let link = try tree.install("symlink", manifest: false)
    try tree.files.createSymbolicLink(
        at: link.deletingLastPathComponent().appendingPathComponent("package.json"),
        withDestinationURL: normal.deletingLastPathComponent().appendingPathComponent("package.json"))
    let scan = try Scan(root: tree.root.path)
    let batch = Selection.all.projects(in: scan.projects)
    #expect(batch.map(\.path) == [normal.path])
    for project in batch { #expect(scan.remove(project, individually: false) == nil) }
    #expect(tree.exists(stray) && tree.exists(link))
    let manual = try #require(scan.projects.first { $0.path == stray.path })
    #expect(scan.remove(manual, individually: false) != nil)
    #expect(tree.exists(stray))
    #expect(scan.remove(manual, individually: true) == nil)
    #expect(!tree.exists(stray))
}

@Test func skipToolsLinksAndNestedInstallations() throws {
    let tree = try Fixture()
    let main = try tree.install("apps/東京 with spaces")
    try tree.install("apps/東京 with spaces/node_modules/pkg", manifest: false)
    try tree.install("Library/Application Support/Editor")
    try tree.install(".config/cli")
    try tree.install("Editor.app/Contents/Resources")
    try Data().write(to: tree.root.appendingPathComponent("Editor.app/Contents/Info.plist"))
    try tree.install("source/.git/work")
    try tree.files.createSymbolicLink(at: tree.root.appendingPathComponent("loop"), withDestinationURL: tree.root)
    let scan = try Scan(root: tree.root.path, home: tree.root.path)
    #expect(scan.projects.map(\.path) == [main.path])
    let expectedBytes: UInt64 = 3 * 4096
    #expect(scan.projects.map(\.bytes) == [expectedBytes])
    #expect(scan.skipped == 0)
}

@Test func staleScanCannotCleanAReplacementRoot() throws {
    let tree = try Fixture()
    let modules = try tree.install("original")
    let original = modules.deletingLastPathComponent()
    let scan = try Scan(root: original.path)
    let project = try #require(scan.projects.first)
    let old = tree.root.appendingPathComponent("moved")
    try tree.files.moveItem(at: original, to: old)
    try tree.install("original")
    #expect(scan.remove(project, individually: true) != nil)
    #expect(tree.exists(modules))
    #expect(tree.exists(old.appendingPathComponent("node_modules")))
}

@Test func incompleteMeasurementIsNeverOfferedForCleanup() throws {
    let tree = try Fixture()
    let unreadable = try tree.install("private").appendingPathComponent("pkg")
    let available = try tree.install("available")
    try tree.files.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
    defer { try? tree.files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path) }
    guard !tree.files.isReadableFile(atPath: unreadable.path) else { return }
    let scan = try Scan(root: tree.root.path)
    #expect(scan.projects.map(\.path) == [available.path])
    #expect(scan.skipped > 0)
}

@Test func missingRootIsDistinctFromAnEmptyScan() throws {
    let tree = try Fixture()
    let scan = try Scan(root: tree.root.path)
    #expect(scan.projects.isEmpty && scan.skipped == 0)
    #expect(throws: Scan.Failure.cannotScan) { try Scan(root: tree.root.appendingPathComponent("missing").path) }
    #expect(throws: Scan.Failure.cannotScan) { try Scan(root: "") }
}

@Test func reclaimableBytesCountTheLastHardLinkOnce() throws {
    let tree = try Fixture()
    let one = try tree.install("a")
    let two = try tree.install("b")
    let manual = try tree.install("c", manifest: false)

    // Each new file has at least one directory entry inside a project. Only
    // files with no other names outside the chosen set can free disk blocks.
    func linked(_ name: String, alsoIn destination: URL) throws -> UInt64 {
        let source = one.appendingPathComponent(name)
        try Data(repeating: 0x41, count: 32000).write(to: source)
        try tree.files.linkItem(at: source, to: destination.appendingPathComponent(name + "-link"))
        var info = stat()
        #expect(stat(source.path, &info) == 0)
        return UInt64(info.st_blocks) * 512
    }
    let local = try linked("local", alsoIn: one)
    let installations = try linked("shared", alsoIn: two)
    let other = try linked("review", alsoIn: manual)
    _ = try linked("external", alsoIn: tree.root)

    let scan = try Scan(root: tree.root.path)
    #expect(scan.projects.first { $0.path == one.path }?.bytes == 4096 + local)
    #expect(scan.projects.first { $0.path == two.path }?.bytes == 4096)
    #expect(scan.shared == installations + other)
    #expect(scan.bulkShared == installations)
    #expect(scan.bytes == 3 * 4096 + local + installations + other)
}

@MainActor
@Test func scheduledScanPreservesKeptProjectAcrossReinstalls() async throws {
    let tree = try Fixture()
    let kept = try tree.install("work/api")
    let sameName = try tree.install("personal/api")
    let stray = try tree.install("loose", manifest: false)
    let worker = DiskWorker()
    let first = try await worker.scan(root: tree.root.path)
    let suite = "npmassacre.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let scheduler = AutoCleanScheduler(root: tree.root.path, defaults: defaults)
    var plan = scheduler.schedule
    plan.enabled = true
    plan.kept = [kept.deletingLastPathComponent().path]
    #expect(scheduler.save(plan))
    #expect(plan.eligible(first.projects).map(\.path) == [sameName.path])

    // Simulate a reinstall and a new project between configuration and the timer.
    try tree.files.removeItem(at: kept)
    try tree.install("work/api")
    let new = try tree.install("new")
    let due = try #require(scheduler.claimDueRun(now: plan.nextRun))
    let fresh = try await worker.scan(root: tree.root.path)
    let chosen = due.eligible(fresh.projects)
    #expect(Set(chosen.map(\.path)) == [sameName.path, new.path])
    for project in chosen {
        #expect(await worker.remove(project, from: fresh, individually: false) == nil)
    }
    #expect(tree.exists(kept) && tree.exists(stray))
    #expect(!tree.exists(new) && !tree.exists(sameName))
    #expect(tree.exists(new.deletingLastPathComponent().appendingPathComponent("package.json")))
}

@Test func pickedFolderAndScanUseTheSamePath() throws {
    let tree = try Fixture()
    let modules = try tree.install("work/東京")
    let alias = tree.root.appendingPathComponent("shortcut")
    try tree.files.createSymbolicLink(at: alias, withDestinationURL: modules.deletingLastPathComponent())
    let root = tree.root.canonicalDirectoryPath
    let scan = try Scan(root: root)
    let project = try #require(scan.projects.first)
    var plan = AutoCleanSchedule()
    plan.keep(alias)
    plan.keep(modules)
    plan.keep(modules.deletingLastPathComponent())
    #expect(plan.kept == [project.folder])
    #expect(plan.eligible(scan.projects).isEmpty)
    #expect(Selection.all.projects(in: scan.projects) == [project])
}
