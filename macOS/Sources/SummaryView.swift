import AppKit

@MainActor
enum NodeMark {
    static let logo =
        Bundle.main.image(forResource: "Node")
        ?? NSImage(systemSymbolName: "hexagon", accessibilityDescription: nil)!

    static func statusIcon(free: Double?) -> NSImage {
        let source = logo
        let icon = NSImage(size: NSSize(width: 17, height: 19), flipped: false) { rect in
            // Two alpha levels keep the meter legible when the system changes
            // menu bar contrast independently of the application's appearance.
            let level = rect.height * CGFloat(free ?? 1)
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.5)
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: 0, y: 0, width: rect.width, height: level).clip()
            source.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        icon.isTemplate = true
        return icon
    }
}

private final class StorageBar: NSView {
    var disk: DiskSpace?
    var bytes: UInt64 = 0

    override func draw(_ dirtyRect: NSRect) {
        guard let disk else { return }
        let available = bounds.width * disk.fractionFree
        let cleanable = min(bounds.width - available, bounds.width * Double(bytes) / Double(disk.capacity))
        let track = NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3)
        track.addClip()
        NSColor.quaternaryLabelColor.setFill()
        track.fill()
        NSColor.tertiaryLabelColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width - available, height: bounds.height).fill()
        NSColor.systemGreen.setFill()
        NSRect(x: bounds.width - available - cleanable, y: 0, width: cleanable, height: bounds.height).fill()
    }
}

/// A small, non-selectable overview above the standard menu commands.
final class SummaryView: NSView {
    private let amount = NSTextField(labelWithString: "")
    private let caption = NSTextField(labelWithString: "")
    private let capacity = NSTextField(labelWithString: "")
    private let bar = StorageBar()
    private let spinner = NSProgressIndicator()
    let refresh = NSButton(
        image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Scan Again")!,
        target: nil, action: nil)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 272, height: 107))
        autoresizingMask = [.width]
        let mark = NSImageView(image: NodeMark.logo)
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.setAccessibilityElement(false)
        mark.frame = NSRect(x: 16, y: 55, width: 36, height: 41)
        addSubview(mark)

        amount.font = .systemFont(ofSize: 24, weight: .semibold)
        amount.frame = NSRect(x: 63, y: 72, width: 158, height: 30)
        caption.font = .systemFont(ofSize: 12)
        caption.textColor = .secondaryLabelColor
        caption.frame = NSRect(x: 64, y: 55, width: 190, height: 17)
        capacity.font = .systemFont(ofSize: 11)
        capacity.textColor = .secondaryLabelColor
        capacity.frame = NSRect(x: 15, y: 9, width: 242, height: 15)
        bar.frame = NSRect(x: 17, y: 30, width: 238, height: 6)

        refresh.isBordered = false
        refresh.bezelStyle = .circular
        refresh.showsBorderOnlyWhileMouseInside = true
        refresh.contentTintColor = .secondaryLabelColor
        refresh.frame = NSRect(x: 228, y: 67, width: 29, height: 29)
        refresh.toolTip = "Scan Again (⌘R)"
        refresh.setAccessibilityLabel("Scan Again")
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.frame = NSRect(x: 235, y: 74, width: 16, height: 16)
        for view in [amount, caption, capacity, bar] as [NSView] {
            view.autoresizingMask = [.width]
            addSubview(view)
        }
        for view in [refresh, spinner] as [NSView] {
            view.autoresizingMask = [.minXMargin]
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(title: String, detail: String, disk: DiskSpace?, bytes: UInt64, busy: Bool) {
        amount.stringValue = title
        caption.stringValue = detail
        capacity.stringValue = disk.map(Display.disk) ?? "Disk space unavailable"
        bar.disk = disk
        bar.bytes = bytes
        bar.needsDisplay = true
        refresh.isHidden = busy
        refresh.isEnabled = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }
}
