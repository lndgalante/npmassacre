// Build the Finder icon from the same vector mark as the status item.
import AppKit

let mark = NSImage(contentsOfFile: CommandLine.arguments[1])!
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let transform = NSAffineTransform()
        transform.scale(by: CGFloat(pixels) / 1024)
        transform.concat()

        let tile = NSBezierPath(
            roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
            xRadius: 185, yRadius: 185)
        let top = NSColor(srgbRed: 0.21, green: 0.26, blue: 0.24, alpha: 1)
        let bottom = NSColor(srgbRed: 0.045, green: 0.075, blue: 0.06, alpha: 1)
        NSGradient(starting: top, ending: bottom)!.draw(in: tile, angle: -90)
        NSColor.white.withAlphaComponent(0.14).setStroke()
        tile.lineWidth = 4
        tile.stroke()
        let rect = NSRect(x: 250, y: 217, width: 524, height: 590)
        mark.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        mark.draw(in: rect, from: .zero, operation: .plusLighter, fraction: 0.45)
        NSGraphicsContext.restoreGraphicsState()

        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
