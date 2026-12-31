import AppKit
import Testing

@testable import MenuBar

@Test func humanSizesAndFreeSpace() {
    let separator = Locale.current.decimalSeparator ?? "."
    #expect(Display.size(14_230_000_000, compact: true) == "14\(separator)23GB")
    #expect(Display.size(1_000_000_000) == "1\(separator)00 GB")
    #expect(Display.size(52_500_000) == "52\(separator)5 MB")
    #expect(Display.size(999_999_999) == Display.size(1_000_000_000))
    #expect(Display.size(999_999) == Display.size(1_000_000))
    #expect(Display.size(4096) == "4 KB")
    #expect(Display.size(0, compact: true) == "0GB")
    #expect(DiskSpace(available: 25, capacity: 100).fractionFree == 0.25)
    #expect(DiskSpace(available: 500, capacity: 100).fractionFree == 1)
    #expect(DiskSpace(available: 1, capacity: 0).fractionFree == 0)
}

@Test func pathsCannotForgeRows() {
    #expect(Display.path("café\\ui\n\t\u{202e}foo") == "café\\\\ui\\n\\t\\u{202e}foo")
    #expect(Display.path("a\nb") != Display.path("a\\nb"))
}

@MainActor
@Suite(.serialized)
struct MenuTests {
    private let projects = [
        Project(index: 0, path: "/work/manual/node_modules", bytes: 8_000_000_000, needsReview: true),
        Project(index: 1, path: "/work/app/web/node_modules", bytes: 1_000_000_000, needsReview: false),
        Project(index: 2, path: "/work/demo/web/node_modules", bytes: 10_000_000, needsReview: false),
    ]

    @Test func groupedRowsKeepOriginalIdentities() throws {
        let menu = projectsMenu(
            projects, skipped: 2, target: NSApplication.shared,
            action: #selector(NSApplication.terminate(_:)))
        let rows = menu.items.filter { $0.action != nil }
        #expect(rows.map(\.tag) == [1, 2, 0])
        #expect(rows.map(\.subtitle) == ["app", "demo", nil])
        #expect(rows.first?.badge?.stringValue == Display.size(1_000_000_000))
        #expect(rows.last?.toolTip == projects[0].path)
        #expect(menu.items.last?.title.contains("2 locations") == true)
        #expect(Selection.all.projects(in: projects) == Array(projects.dropFirst()))
        #expect(Selection.project(0).projects(in: projects) == [projects[0]])
        #expect(Selection.project(9).projects(in: projects).isEmpty)
    }

    @Test func reviewListsOnlySelectedPathsAndDefaultsToCancel() throws {
        _ = NSApplication.shared
        let chosen = Selection.all.projects(in: projects)
        let review = Review.confirmation(for: chosen, excluded: 1, shared: 500_000_000)
        let list = try #require(review.accessoryView as? NSScrollView)
        let text = try #require(list.documentView as? NSTextView)
        #expect(chosen.allSatisfy { text.string.contains($0.path) })
        #expect(!text.string.contains(projects[0].path))
        #expect(review.informativeText.contains(Display.size(1_510_000_000)))
        #expect(review.informativeText.contains("1 folder without package.json"))
        #expect(review.buttons.first?.hasDestructiveAction == true)
        #expect(review.buttons.first?.keyEquivalent == "")
        #expect(review.window.defaultButtonCell?.title == "Cancel")
        let single = Review.confirmation(for: [projects[0]], excluded: 0, shared: 0)
        #expect(single.informativeText.contains("No package.json"))
    }

    @Test func diskMeterFillsFromTheBottom() throws {
        _ = NSApplication.shared
        let icon = NodeMark.statusIcon(free: 0.5)
        #expect(icon.isTemplate)
        let bitmap = try #require(icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        func opacity(_ rows: Range<Int>) -> CGFloat {
            rows.reduce(CGFloat.zero) { result, y in
                result
                    + (0..<bitmap.pixelsWide).reduce(CGFloat.zero) { sum, x in
                        sum + (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0)
                    }
            }
        }
        let height = bitmap.pixelsHigh
        let top = opacity(0..<(height / 2))
        let bottom = opacity(((height + 1) / 2)..<height)
        #expect(top > 0)
        #expect(bottom > top)
    }
}
