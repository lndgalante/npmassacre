import AppKit
import SwiftUI

@MainActor
final class AutoCleanWindow: NSWindow, NSWindowDelegate {
    private let onClose: () -> Void

    init(scheduler: AutoCleanScheduler, projects: [Project], root: String, onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 528, height: 600),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = "Auto-Clean"
        isReleasedWhenClosed = false
        delegate = self
        let form = AutoCleanForm(
            schedule: scheduler.schedule, lastRun: scheduler.lastRun, projects: projects, root: root,
            save: { scheduler.save($0) }, close: { [weak self] in self?.close() })
        let host = NSHostingView(rootView: form)
        host.sizingOptions = [.minSize]
        contentView = host
        center()
    }

    func windowWillClose(_ notification: Notification) { onClose() }

    // A menu bar accessory has no application Edit or Window menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil)
            case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct AutoCleanForm: View {
    private static let presets = [1, 7, 14, 30]
    let original: AutoCleanSchedule
    let lastRun: String?
    let projects: [Project]
    let root: String
    let save: (AutoCleanSchedule) -> Bool
    let close: () -> Void

    @State private var draft: AutoCleanSchedule
    @State private var cadence: Int
    @State private var customDays: String
    @State private var pickedDate: Bool
    @State private var search = ""
    @State private var keptOnly = false
    @State private var confirming = false
    @State private var saveFailed = false

    init(
        schedule: AutoCleanSchedule, lastRun: String?, projects: [Project], root: String,
        save: @escaping (AutoCleanSchedule) -> Bool, close: @escaping () -> Void
    ) {
        original = schedule
        self.lastRun = lastRun
        self.projects = Selection.all.projects(in: projects)
        self.root = root
        self.save = save
        self.close = close
        var draft = schedule
        if !draft.enabled {
            draft.nextRun = AutoCleanSchedule.suggestedDate(days: draft.days)
        }
        _draft = State(initialValue: draft)
        _cadence = State(initialValue: Self.presets.contains(schedule.days) ? schedule.days : 0)
        _customDays = State(initialValue: String(schedule.days))
        _pickedDate = State(initialValue: schedule.enabled)
    }

    private var days: Int { cadence == 0 ? Int(customDays) ?? 0 : cadence }
    private var proposed: AutoCleanSchedule {
        var plan = draft
        if (1...365).contains(days) { plan.days = days }
        return plan
    }

    private var count: Int { draft.eligible(projects).count }
    private var problem: String? {
        if !draft.enabled { return nil }
        if !(1...365).contains(days) { return "Enter a number of days from 1 to 365." }
        if draft.nextRun <= .now { return "Choose a future date and time." }
        if saveFailed { return "Couldn’t save. Check the date and try again." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NodeMark.logo)
                    .resizable().scaledToFit().frame(width: 34, height: 38).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Clean automatically").font(.headline)
                    Text("Permanently delete node_modules without asking.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Clean automatically", isOn: $draft.enabled).labelsHidden().toggleStyle(.switch)
            }
            scheduleControls
            Text("Keep npmassacre open. If you miss a cleanup, it runs once when your Mac wakes or the app reopens.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            keepList
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Display.count(count, "project")) eligible")
                        .font(.callout.weight(.medium))
                    if let lastRun {
                        Text("Last run · " + lastRun).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).help(lastRun)
                    }
                }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(draft.enabled && !original.enabled ? "Enable…" : "Save") {
                    if draft.enabled { confirming = true } else { commit() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(22)
        .frame(minWidth: 490, minHeight: 530)
        .alert(original.enabled ? "Update Auto-Clean?" : "Enable Auto-Clean?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button(original.enabled ? "Update Schedule" : "Enable Auto-Clean", role: .destructive) { commit() }
        } message: {
            let date = draft.nextRun.formatted(date: .abbreviated, time: .shortened)
            let scope = root == "/" ? "the startup disk" : Display.path(root)
            Text(
                "\(proposed.frequency) starting \(date)\n\nnpmassacre will permanently delete eligible node_modules on \(scope) without asking. This includes new projects.\n\n\(count) eligible now · \(draft.kept.count) on the keep list"
            )
        }
    }

    private func commit() {
        if save(proposed) { close() } else { saveFailed = true }
    }

    private var scheduleControls: some View {
        let dateLabel = original.enabled ? "Next cleanup" : "First cleanup"
        return Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Text("Repeat").gridColumnAlignment(.trailing)
                HStack {
                    Picker("Repeat", selection: $cadence) {
                        Text("Daily").tag(1)
                        Text("Weekly").tag(7)
                        Text("Every 2 weeks").tag(14)
                        Text("Every 30 days").tag(30)
                        Divider()
                        Text("Custom…").tag(0)
                    }
                    .labelsHidden().frame(width: 157)
                    if cadence == 0 {
                        Text("Every")
                        TextField("Days", text: $customDays).frame(width: 50)
                            .multilineTextAlignment(.trailing)
                        Text(days == 1 ? "day" : "days")
                    }
                }
            }
            GridRow {
                Text(dateLabel)
                DatePicker(
                    dateLabel,
                    selection: Binding(
                        get: { draft.nextRun },
                        set: {
                            draft.nextRun = $0
                            pickedDate = true
                            saveFailed = false
                        }),
                    displayedComponents: [.date, .hourAndMinute]
                )
                .labelsHidden()
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
        }
        .disabled(!draft.enabled)
        .onChange(of: days) { _, value in
            if !pickedDate && (1...365).contains(value) {
                draft.nextRun = AutoCleanSchedule.suggestedDate(days: value)
            }
        }
    }

    private var keepList: some View {
        let sizes = Dictionary(projects.map { ($0.folder, $0.bytes) }, uniquingKeysWith: max)
        let query = search.hasPrefix("~/") ? (search as NSString).expandingTildeInPath : search
        let paths = Set(sizes.keys).union(draft.kept)
            .filter { (!keptOnly || draft.kept.contains($0)) && (query.isEmpty || $0.localizedStandardContains(query)) }
            .sorted { a, b in
                let first = (a as NSString).lastPathComponent
                let second = (b as NSString).lastPathComponent
                if first == second { return a < b }
                return first.localizedStandardCompare(second) == .orderedAscending
            }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Keep projects").font(.headline)
                Spacer()
                Button("Add Folder…", action: chooseFolder).controlSize(.small)
            }
            Text("Auto-Clean skips checked paths and projects without package.json. You can still clean them manually.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Find a project or path", text: $search).textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button {
                            search = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 8).frame(height: 25)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
                Toggle("Kept only (\(draft.kept.count))", isOn: $keptOnly).toggleStyle(.button)
            }
            List(paths, id: \.self) { path in
                Toggle(
                    isOn: Binding(
                        get: { draft.kept.contains(path) },
                        set: { keep in
                            if keep { draft.kept.insert(path) } else { draft.kept.remove(path) }
                        })
                ) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Display.path((path as NSString).lastPathComponent)).fontWeight(.medium)
                            Text(Display.path((path as NSString).abbreviatingWithTildeInPath))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(sizes[path].map { Display.size($0) } ?? "Not in scan")
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                    .padding(.vertical, 3)
                }
                .toggleStyle(.checkbox)
                .help(Display.path(path))
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            .overlay {
                if paths.isEmpty {
                    Text(
                        !search.isEmpty
                            ? "No matching projects" : keptOnly ? "No projects kept" : "No eligible projects found"
                    )
                    .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 108)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Keep"
        panel.message = "Choose project folders. Each selection keeps that project’s own node_modules."
        if root != "/" { panel.directoryURL = URL(fileURLWithPath: root) }
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { draft.keep(url) }
        search = ""
        keptOnly = true
    }
}
