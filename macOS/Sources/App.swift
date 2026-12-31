import AppKit

@main @MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    private enum Activity: Equatable {
        case ready, scanning, reviewing, failed
        case cleaning(Int, Int)
    }

    private let root: String = {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--root") else { return "/" }
        guard index + 1 < arguments.count, arguments[index + 1].hasPrefix("/") else { return "" }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true).canonicalDirectoryPath
    }()
    private let worker = DiskWorker()
    private var scan: Scan?
    private var activity = Activity.ready
    private var menuOpen = false
    private var quitting = false
    private var watcher: InstallWatcher?
    private var pendingRefresh: Timer?
    private var nextAutomaticScan = Date.distantPast
    private lazy var scheduler = AutoCleanScheduler(root: root)
    private var settings: AutoCleanWindow?
    private var autoCleaning = false
    private var stopping = false

    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let summary = SummaryView()
    private let cleanAll = NSMenuItem(title: "Clean All…", action: #selector(reviewAll), keyEquivalent: "")
    private let projects = NSMenuItem(title: "Projects", action: nil, keyEquivalent: "")
    private let autoClean = NSMenuItem(title: "Auto-Clean…", action: #selector(configureAutoClean), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        let overview = NSMenuItem(title: "Scan Again", action: #selector(refresh), keyEquivalent: "r")
        overview.target = self
        overview.view = summary
        summary.refresh.target = self
        summary.refresh.action = #selector(refresh)
        menu.addItem(overview)
        menu.addItem(.separator())
        cleanAll.target = self
        cleanAll.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        projects.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        menu.addItem(cleanAll)
        menu.addItem(projects)
        autoClean.target = self
        menu.addItem(autoClean)
        menu.addItem(.separator())
        let quit = menu.addItem(
            withTitle: "Quit npmassacre", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        quit.target = NSApp
        status.autosaveName = "npmassacre"
        // Let AppKit track the same menu for primary and secondary clicks.
        status.menu = menu
        status.button?.imagePosition = .imageLeading
        status.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        refresh()

        NotificationCenter.default.addObserver(
            self, selector: #selector(installationChanged(_:)),
            name: InstallWatcher.changed, object: nil)
        watcher = InstallWatcher(root: root)
        let timer = Timer.scheduledTimer(
            timeInterval: 900, target: self, selector: #selector(automaticRefresh(_:)),
            userInfo: nil, repeats: true)
        timer.tolerance = 60
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(automaticRefresh(_:)),
            name: NSWorkspace.didWakeNotification, object: nil)
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        render()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
    }

    @objc private func installationChanged(_ notification: Notification) {
        // Wait for an install to settle. Limit background scans during builds
        // that write to a cache inside node_modules continuously.
        pendingRefresh?.invalidate()
        let delay = max(5, nextAutomaticScan.timeIntervalSinceNow)
        pendingRefresh = Timer.scheduledTimer(
            timeInterval: delay, target: self, selector: #selector(automaticRefresh(_:)),
            userInfo: nil, repeats: false)
    }

    @objc private func automaticRefresh(_ sender: Any) {
        guard !menuOpen else { return }
        nextAutomaticScan = Date(timeIntervalSinceNow: 60)
        refresh()
    }

    private func armSchedule() {
        scheduler.arm { [weak self] in
            guard let self else { return }
            if !menuOpen && settings == nil && (activity == .ready || activity == .failed) {
                refresh()
            } else {
                armSchedule()
            }
        }
    }

    @objc private func configureAutoClean() {
        if autoCleaning {
            stopping = true
            render()
            return
        }
        guard activity == .ready || activity == .failed else { return }
        NSApp.activate()
        if settings == nil {
            settings = AutoCleanWindow(scheduler: scheduler, projects: scan?.projects ?? [], root: root) {
                [weak self] in
                guard let self else { return }
                settings = nil
                armSchedule()
                render()
            }
            render()
        }
        settings?.makeKeyAndOrderFront(nil)
    }

    @objc private func refresh() {
        guard settings == nil, activity == .ready || activity == .failed else { return }
        pendingRefresh?.invalidate()
        let due = menuOpen ? nil : scheduler.claimDueRun()
        autoCleaning = due != nil
        stopping = false
        armSchedule()
        activity = .scanning
        render()
        Task {
            do {
                let result = try await worker.scan(root: root)
                if let due {
                    let chosen = due.eligible(result.projects)
                    if !stopping && !chosen.isEmpty {
                        await clean(chosen, from: result, individually: false)
                        return
                    }
                    scheduler.record(stopping ? "Stopped" : "No eligible projects")
                }
                scan = result
                projects.submenu = projectsMenu(
                    result.projects, skipped: result.skipped,
                    target: self, action: #selector(reviewProject(_:)))
                activity = .ready
            } catch {
                if autoCleaning { scheduler.record("Scan failed") }
                scan = nil
                projects.submenu = nil
                activity = .failed
            }
            autoCleaning = false
            stopping = false
            render()
        }
    }

    private func render() {
        let disk = root.isEmpty ? nil : DiskSpace.read(at: root)
        let items = scan?.projects ?? []
        let bytes = scan?.bytes ?? 0
        let busy = activity != .ready && activity != .failed
        var compact = Display.size(bytes, compact: true)
        var title = Display.size(bytes)
        let canCleanAll = items.contains { !$0.needsReview }
        var detail = canCleanAll ? "Ready to clean" : "Review in Projects"
        if items.isEmpty { detail = "No node_modules found" }
        switch activity {
        case .scanning:
            if scan == nil {
                title = "Scanning…"
                compact = "…"
            }
            detail = scan == nil ? "Looking for node_modules" : "Updating estimate…"
            if autoCleaning { detail = stopping ? "Stopping Auto-Clean…" : "Scanning for Auto-Clean…" }
        case .cleaning(let current, let count):
            title = stopping ? "Stopping…" : "Cleaning…"
            compact = "\(current)/\(count)"
            detail = autoCleaning ? "Auto-Clean · \(current) of \(count)" : "Folder \(current) of \(count)"
        case .failed:
            title = "Scan failed"
            compact = "—"
            detail = "Check access and scan again"
        case .ready, .reviewing:
            break
        }
        var help = "npmassacre · \(title)\n\(detail)"
        if !items.isEmpty && activity == .ready {
            help += " · " + Display.count(items.count, "node_modules folder")
        }
        if let scan, scan.shared > 0 {
            help += "\n" + Display.size(scan.shared) + " shared across projects"
        }
        if let disk { help += "\n\(Display.disk(disk))" }
        let plan = scheduler.schedule
        let next = plan.nextRun.formatted(date: .abbreviated, time: .shortened)
        if plan.enabled { help += "\nAuto-Clean · \(plan.frequency) · Next \(next)" }
        if let scan, scan.skipped > 0 {
            let skipped = "Couldn’t read \(Display.count(Int(scan.skipped), "location"))"
            help += "\n\(skipped)"
            if items.isEmpty && activity == .ready { detail = skipped }
        }
        status.button?.title = compact
        status.button?.image = NodeMark.statusIcon(free: disk?.fractionFree)
        status.button?.toolTip = help
        status.button?.setAccessibilityLabel(help)
        summary.update(title: title, detail: detail, disk: disk, bytes: bytes, busy: busy)
        let ready = !busy && settings == nil
        summary.refresh.isEnabled = ready
        cleanAll.isEnabled = ready && canCleanAll
        projects.isEnabled = ready && !items.isEmpty
        projects.badge = items.isEmpty ? nil : NSMenuItemBadge(count: items.count)
        autoClean.title = autoCleaning ? (stopping ? "Stopping…" : "Stop This Cleanup") : "Auto-Clean…"
        autoClean.image = NSImage(
            systemSymbolName: autoCleaning ? "stop.circle" : "calendar.badge.clock", accessibilityDescription: nil)
        autoClean.badge = autoCleaning ? nil : NSMenuItemBadge(string: plan.enabled ? plan.frequency : "Off")
        autoClean.subtitle = plan.enabled && !autoCleaning ? "Next \(next)" : nil
        autoClean.isEnabled = autoCleaning ? !stopping : !busy && !root.isEmpty
        autoClean.toolTip =
            autoCleaning ? "Finish the current folder and stop." : scheduler.lastRun.map { "Last run · " + $0 }
    }

    @objc private func reviewAll() { review(.all) }

    @objc private func reviewProject(_ sender: NSMenuItem) {
        guard sender.menu === projects.submenu, sender.tag >= 0 else { return }
        review(.project(UInt64(sender.tag)))
    }

    private func review(_ selection: Selection) {
        guard activity == .ready, settings == nil, let scan else { return }
        let chosen = selection.projects(in: scan.projects)
        guard !chosen.isEmpty else { return }
        activity = .reviewing
        let individual = if case .project = selection { true } else { false }
        let excluded = individual ? 0 : scan.projects.count - chosen.count
        let alert = Review.confirmation(for: chosen, excluded: excluded, shared: individual ? 0 : scan.bulkShared)
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else {
            activity = .ready
            return
        }

        Task { await clean(chosen, from: scan, individually: individual) }
    }

    private func clean(_ chosen: [Project], from scan: Scan, individually: Bool) async {
        var failures = [(String, String)]()
        var removed = 0
        for (index, project) in chosen.enumerated() {
            if stopping || quitting { break }
            activity = .cleaning(index + 1, chosen.count)
            render()
            if let reason = await worker.remove(project, from: scan, individually: individually) {
                failures.append((Display.path(reason), Display.path(project.path)))
            } else {
                removed += 1
            }
        }
        let scheduled = autoCleaning
        if scheduled {
            var result = "\(removed) cleaned"
            if !failures.isEmpty { result += ", \(failures.count) failed" }
            if stopping || quitting { result += " · Stopped" }
            scheduler.record(result)
            autoCleaning = false
        }
        if quitting {
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        self.scan = nil
        projects.submenu = nil
        activity = .ready
        refresh()
        if !scheduled && !failures.isEmpty { Review.showFailures(failures) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Finish the folder already in progress, then stop before the next one.
        if case .cleaning = activity {
            quitting = true
            return .terminateLater
        }
        return .terminateNow
    }
}
