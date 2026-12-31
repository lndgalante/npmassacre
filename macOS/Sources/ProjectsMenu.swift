import AppKit

@MainActor
func projectsMenu(_ projects: [Project], skipped: UInt64, target: AnyObject, action: Selector) -> NSMenu {
    let menu = NSMenu(title: "Projects")
    menu.autoenablesItems = false
    // For a repeated name, show only the differing part of its parent path.
    let shared = Dictionary(grouping: projects, by: \.name).compactMapValues { group -> String? in
        guard group.count > 1 else { return nil }
        let prefix = group.dropFirst().reduce(group[0].folder) { $0.commonPrefix(with: $1.folder) }
        return prefix.lastIndex(of: "/").map { String(prefix[...$0]) }
    }
    let regular = Selection.all.projects(in: projects)
    let review = projects.filter(\.needsReview)

    func add(_ group: [Project], title: String) {
        guard !group.isEmpty else { return }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(.sectionHeader(title: title))
        for project in group {
            let name = Display.path(project.name)
            let label = name.count > 38 ? "\(name.prefix(23))…\(name.suffix(12))" : name
            let item = menu.addItem(withTitle: label, action: action, keyEquivalent: "")
            item.target = target
            item.tag = Int(project.index)
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            item.badge = NSMenuItemBadge(string: Display.size(project.bytes))
            if let prefix = shared[project.name] {
                let parent = (project.folder as NSString).deletingLastPathComponent
                let path = Display.path(parent.hasPrefix(prefix) ? String(parent.dropFirst(prefix.count)) : parent)
                item.subtitle = path.count > 40 ? "…\(path.suffix(39))" : path
            }
            item.toolTip = Display.path(project.path)
            item.setAccessibilityLabel("Clean \(Display.path(project.folder)), \(Display.size(project.bytes))")
        }
    }
    add(regular, title: "Clean a Project")
    add(review, title: "Review Individually · No package.json")
    if skipped > 0 {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(.sectionHeader(title: "Couldn’t read \(Display.count(Int(skipped), "location"))"))
    }
    return menu
}
