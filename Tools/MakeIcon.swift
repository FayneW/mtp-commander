import AppKit

// Draw directly at each resolution so the divider remains sharp in the Dock.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let dim = pt * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: dim, pixelsHigh: dim,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let transform = NSAffineTransform()
        transform.scale(by: CGFloat(dim) / 1024)
        transform.concat()
        let box = NSBezierPath(roundedRect: NSRect(x: 90, y: 90, width: 844, height: 844), xRadius: 193, yRadius: 193)
        NSGradient(starting: NSColor(srgbRed: 0.04, green: 0.30, blue: 0.34, alpha: 1),
                   ending: NSColor(srgbRed: 0.09, green: 0.79, blue: 0.67, alpha: 1))!.draw(in: box, angle: 62)
        let folder = NSBezierPath()
        folder.move(to: NSPoint(x: 210, y: 560))
        folder.line(to: NSPoint(x: 210, y: 680))
        folder.curve(to: NSPoint(x: 275, y: 745), controlPoint1: NSPoint(x: 210, y: 720), controlPoint2: NSPoint(x: 235, y: 745))
        folder.line(to: NSPoint(x: 423, y: 745))
        folder.line(to: NSPoint(x: 510, y: 665))
        folder.line(to: NSPoint(x: 752, y: 665))
        folder.curve(to: NSPoint(x: 814, y: 603), controlPoint1: NSPoint(x: 790, y: 665), controlPoint2: NSPoint(x: 814, y: 643))
        folder.line(to: NSPoint(x: 814, y: 560))
        folder.close()
        NSColor.white.withAlphaComponent(0.55).setFill()
        folder.fill()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 210, y: 279, width: 604, height: 333), xRadius: 60, yRadius: 60).fill()
        NSColor(srgbRed: 0.04, green: 0.51, blue: 0.47, alpha: 1).setFill()
        for x in [282, 548] {
            for y in [365, 472] {
                NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 194, height: 52), xRadius: 24, yRadius: 24).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(pt)x\(pt)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
    }
}
