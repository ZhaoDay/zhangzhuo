import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: alpha)
}
func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}
func fill(_ path: NSBezierPath, _ ink: NSColor) { ink.setFill(); path.fill() }
func stroke(_ path: NSBezierPath, _ ink: NSColor, _ width: CGFloat) {
    ink.setStroke(); path.lineWidth = width; path.lineCapStyle = .round; path.lineJoinStyle = .round; path.stroke()
}
func gradient(_ path: NSBezierPath, _ colors: [NSColor], _ angle: CGFloat) {
    NSGradient(colors: colors)!.draw(in: path, angle: angle)
}
func shadow(_ ink: NSColor, _ blur: CGFloat, _ dy: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowColor = ink; shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: dy); shadow.set()
    draw(); NSGraphicsContext.restoreGraphicsState()
}
func bezier(_ cg: CGPath) -> NSBezierPath {
    let path = NSBezierPath()
    cg.applyWithBlock { element in
        let e = element.pointee
        switch e.type {
        case .moveToPoint: path.move(to: e.points[0])
        case .addLineToPoint: path.line(to: e.points[0])
        case .addQuadCurveToPoint:
            let a = path.currentPoint, b = e.points[0], end = e.points[1]
            path.curve(to: end,
                controlPoint1: NSPoint(x: a.x + (b.x - a.x) * 2 / 3, y: a.y + (b.y - a.y) * 2 / 3),
                controlPoint2: NSPoint(x: end.x + (b.x - end.x) * 2 / 3, y: end.y + (b.y - end.y) * 2 / 3))
        case .addCurveToPoint: path.curve(to: e.points[2], controlPoint1: e.points[0], controlPoint2: e.points[1])
        case .closeSubpath: path.close()
        @unknown default: break
        }
    }
    return path
}
func loop(_ cx: CGFloat, _ cy: CGFloat, _ width: CGFloat) -> NSBezierPath {
    let path = CGMutablePath()
    path.addEllipse(in: CGRect(x: cx - 181, y: cy - 244, width: 362, height: 488))
    var transform = CGAffineTransform(translationX: cx, y: cy).rotated(by: -.pi / 4).translatedBy(x: -cx, y: -cy)
    let rotated = path.copy(using: &transform)!
    return bezier(rotated.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10))
}
func bitmap(_ size: Int) -> NSBitmapImageRep {
    NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
}

func drawIcon(size: Int) -> Data {
    let image = bitmap(size)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let transform = NSAffineTransform()
    transform.translateX(by: CGFloat(size) * 0.05, yBy: CGFloat(size) * 0.05)
    transform.scale(by: CGFloat(size) / 1024 * 0.9)
    transform.concat()

    // White porcelain base and two interwoven bands. The outer inset leaves
    // transparent room for the shadow at every exported icon size. The full
    // artwork is inset together to match neighboring macOS Dock icon plates.
    let tile = rounded(NSRect(x: 52, y: 52, width: 920, height: 920), 210)
    shadow(color(19, 26, 45, 0.24), 24, -11) { fill(tile, .white) }
    gradient(tile, [color(237, 241, 247), .white], 85)
    stroke(tile, color(255, 255, 255, 0.9), 3)

    let back = loop(426, 583, 119), front = loop(594, 425, 119)
    let backColors = [color(64, 63, 201), color(120, 98, 235), color(179, 162, 255)]
    let frontColors = [color(9, 125, 182), color(23, 188, 201), color(108, 230, 213)]
    shadow(color(47, 45, 118, 0.20), 27, -15) { gradient(back, backColors, 60) }
    shadow(color(24, 88, 112, 0.18), 22, -12) { gradient(front, frontColors, 80) }

    // Restore the back band at the upper crossing. The clip boundary is in
    // the gap between crossings; full gradient bounds keep the join seamless.
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: NSRect(x: 0, y: 520, width: 1024, height: 504)).addClip()
    gradient(back, backColors, 60)
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}

for (name, size) in [("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)] {
    try drawIcon(size: size).write(to: directory.appendingPathComponent(name))
}

// Transparent monochrome counterpart for the menu bar. Small gaps preserve
// which band goes over each crossing after macOS tints the template image.
if CommandLine.arguments.count > 2 {
    let image = bitmap(40)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let transform = NSAffineTransform(); transform.scale(by: 40 / 850); transform.translateX(by: -87, yBy: -87); transform.concat()
    let back = loop(426, 583, 119), front = loop(594, 425, 119)
    func clear(_ path: NSBezierPath) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .clear
        fill(path, .black); NSGraphicsContext.restoreGraphicsState()
    }
    fill(back, .black)
    clear(loop(594, 425, 175)); fill(front, .black)
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(rect: NSRect(x: 0, y: 520, width: 1024, height: 504)).addClip()
    clear(loop(426, 583, 175)); fill(back, .black)
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()
    try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
