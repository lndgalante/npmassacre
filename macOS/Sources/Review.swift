import AppKit

@MainActor
enum Review {
    static func confirmation(for projects: [Project], excluded: Int, shared: UInt64) -> NSAlert {
        let size = Display.size(projects.reduce(shared) { $0 + $1.bytes })
        let one = projects.count == 1
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText =
            one
            ? "Clean “\(Display.path(projects[0].name))”?"
            : "Clean \(projects.count) projects?"
        let folders = one ? "the node_modules folder" : "the node_modules folders"
        var message = "This permanently deletes \(folders) (about \(size))."
        if shared > 0 { message += " This includes \(Display.size(shared)) shared across projects." }
        if projects.first?.needsReview == true {
            message += " No package.json was found. Check the path carefully."
        } else if excluded > 0 {
            message += "\n\n\(Display.count(excluded, "folder")) without package.json will be left alone."
        }
        alert.informativeText = message
        alert.accessoryView = list(
            projects.map { project in
                (
                    one ? "" : "\(Display.path(project.name))  ·  \(Display.size(project.bytes))",
                    Display.path(project.path)
                )
            })

        let remove = alert.addButton(withTitle: one ? "Delete Folder" : "Delete \(projects.count) Folders")
        remove.hasDestructiveAction = true
        remove.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        alert.window.initialFirstResponder = cancel
        return alert
    }

    static func showFailures(_ failures: [(String, String)]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t finish cleaning \(Display.count(failures.count, "folder"))"
        alert.informativeText = "Some files may remain. Check the paths below before trying again."
        alert.accessoryView = list(failures)
        NSApp.activate()
        alert.runModal()
    }

    private static func list(_ rows: [(String, String)]) -> NSScrollView {
        let frame = NSRect(x: 0, y: 0, width: 350, height: min(180, CGFloat(rows.count) * 60 + 10))
        let scroll = FolderList(frame: frame)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        let text = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        text.isEditable = false
        text.isSelectable = false
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 7, height: 8)
        let content = NSMutableAttributedString()
        for (title, detail) in rows {
            if content.length > 0 { content.append(NSAttributedString(string: "\n\n")) }
            if !title.isEmpty {
                content.append(
                    NSAttributedString(
                        string: title + "\n",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor,
                        ]))
            }
            content.append(
                NSAttributedString(
                    string: detail,
                    attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                        .foregroundColor: title.isEmpty ? NSColor.labelColor : NSColor.secondaryLabelColor,
                    ]))
        }
        text.textStorage?.setAttributedString(content)
        text.setAccessibilityLabel("Folders")
        scroll.documentView = text
        return scroll
    }
}

// Assigning Return to the native Cancel button replaces its Escape equivalent.
// Keep both cancellation shortcuts local to the open folder review.
private final class FolderList: NSScrollView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.charactersIgnoringModifiers == "\u{1b}", window === NSApp.modalWindow {
            NSApp.stopModal(withCode: .cancel)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
