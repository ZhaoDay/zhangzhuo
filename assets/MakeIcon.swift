import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: alpha)
}
func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}
func stroke(_ path: NSBezierPath, _ ink: NSColor, _ width: CGFloat) {
    ink.setStroke(); path.lineWidth = width; path.lineCapStyle = .round; path.lineJoinStyle = .round; path.stroke()
}

func drawIcon(size: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(size) / 1024)
    transform.concat()

    let tile = rounded(NSRect(x: 68, y: 68, width: 888, height: 888), 196)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0, 8, 24, 0.25)
    shadow.shadowBlurRadius = 22
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.set()
    color(13, 28, 48).setFill(); tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(14, 28, 48), ending: color(29, 58, 81))!.draw(in: tile, angle: 90)

    // One portrait workspace, one application window, one pointer.
    let workspace = rounded(NSRect(x: 268, y: 156, width: 478, height: 716), 80)
    color(12, 38, 58).setFill(); workspace.fill()
    stroke(workspace, color(104, 228, 222), 28)
    let application = rounded(NSRect(x: 310, y: 220, width: 394, height: 578), 38)
    NSGradient(starting: color(22, 88, 105), ending: color(30, 127, 135))!.draw(in: application, angle: 90)
    let header = NSBezierPath()
    header.move(to: NSPoint(x: 324, y: 714)); header.line(to: NSPoint(x: 690, y: 714))
    stroke(header, color(120, 231, 224, 0.75), 14)
    if size > 32 {
        for x: CGFloat in [350, 380, 410] {
            color(191, 251, 239, 0.9).setFill()
            NSBezierPath(ovalIn: NSRect(x: x - 8, y: 750, width: 16, height: 16)).fill()
        }
        color(144, 235, 226, 0.65).setFill()
        rounded(NSRect(x: 346, y: 613, width: 226, height: 20), 10).fill()
        color(128, 226, 219, 0.28).setFill()
        rounded(NSRect(x: 346, y: 563, width: 150, height: 20), 10).fill()
    }
    let pointer = NSBezierPath()
    pointer.move(to: NSPoint(x: 594, y: 446))
    pointer.line(to: NSPoint(x: 594, y: 216))
    pointer.line(to: NSPoint(x: 656, y: 265))
    pointer.line(to: NSPoint(x: 702, y: 180))
    pointer.line(to: NSPoint(x: 748, y: 205))
    pointer.line(to: NSPoint(x: 702, y: 289))
    pointer.line(to: NSPoint(x: 785, y: 302))
    pointer.close()
    stroke(pointer, color(11, 33, 50), 25)
    color(223, 255, 249).setFill(); pointer.fill()
    stroke(pointer, color(118, 236, 224), 10)

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for (name, size) in [("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)] {
    try drawIcon(size: size).write(to: directory.appendingPathComponent(name))
}

// Matching template icon for the macOS menu bar.
if CommandLine.arguments.count > 2 {
    let size = 40
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.black.setStroke()
    let frame = rounded(NSRect(x: 8, y: 4, width: 23, height: 32), 5)
    frame.lineWidth = 3; frame.stroke()
    let header = NSBezierPath()
    header.move(to: NSPoint(x: 10, y: 28)); header.line(to: NSPoint(x: 29, y: 28))
    header.lineWidth = 2; header.stroke()
    let pointer = NSBezierPath()
    pointer.move(to: NSPoint(x: 23, y: 19)); pointer.line(to: NSPoint(x: 23, y: 5))
    pointer.line(to: NSPoint(x: 27, y: 8)); pointer.line(to: NSPoint(x: 30, y: 2))
    pointer.line(to: NSPoint(x: 33, y: 4)); pointer.line(to: NSPoint(x: 30, y: 10))
    pointer.line(to: NSPoint(x: 36, y: 11)); pointer.close()
    NSColor.black.setFill(); pointer.fill()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
