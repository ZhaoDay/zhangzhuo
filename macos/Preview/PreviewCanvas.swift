import AppKit
import CoreImage
import ScreenCaptureKit
import UniformTypeIdentifiers

final class PreviewCanvas: NSView {
    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); needsDisplay = true
    }
    override var acceptsFirstResponder: Bool { true }
    var client: DesktopClient?
    var videoFrame: DesktopFrame?
    var placeholder = "正在准备虚拟小屏…" { didSet { needsDisplay = true } }
    var onDraw: ((DesktopFrame, Double) -> Void)?
    var onZoom: ((Double) -> Void)?
    private(set) var zoomScale: CGFloat = 1
    private var pan = NSPoint.zero
    private var dragStart: NSPoint?
    private var didDrag = false
    private var pinchAnchor: NSPoint?
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var image: CGImage?
    var displayedImageRect: NSRect {
        guard let frame = videoFrame else { return .zero }
        let width = CGFloat(CVPixelBufferGetWidth(frame.pixels)), height = CGFloat(CVPixelBufferGetHeight(frame.pixels))
        let scale = min(bounds.width / width, bounds.height / height) * zoomScale
        return NSRect(x: (bounds.width - width * scale) / 2 + pan.x,
            y: (bounds.height - height * scale) / 2 + pan.y, width: width * scale, height: height * scale)
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize); clampPan(); needsDisplay = true
    }

    func display(_ frame: DesktopFrame) {
        self.videoFrame = frame
        image = nil
        needsDisplay = true
    }
    func clear(resetZoom: Bool = true) {
        videoFrame = nil; image = nil
        if resetZoom { setZoom(1) }
        needsDisplay = true
    }
    func setZoom(_ value: CGFloat, anchor: NSPoint? = nil) {
        let previous = zoomScale
        zoomScale = min(4, max(1, value))
        let fixed = anchor ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let factor = zoomScale / previous
        pan.x = fixed.x + (bounds.midX + pan.x - fixed.x) * factor - bounds.midX
        pan.y = fixed.y + (bounds.midY + pan.y - fixed.y) * factor - bounds.midY
        if zoomScale == 1 { pan = .zero }
        clampPan()
        onZoom?(Double(zoomScale))
        needsDisplay = true
    }
    private func clampPan() {
        guard let frame = videoFrame else { pan = .zero; return }
        let width = CGFloat(CVPixelBufferGetWidth(frame.pixels)), height = CGFloat(CVPixelBufferGetHeight(frame.pixels))
        let scale = min(bounds.width / width, bounds.height / height) * zoomScale
        let maxX = max(0, (width * scale - bounds.width) / 2), maxY = max(0, (height * scale - bounds.height) / 2)
        pan.x = min(maxX, max(-maxX, pan.x)); pan.y = min(maxY, max(-maxY, pan.y))
    }
    override func magnify(with event: NSEvent) {
        if pinchAnchor == nil || event.phase == .began {
            let point = convert(event.locationInWindow, from: nil)
            pinchAnchor = NSPoint(x: max(0, min(bounds.width, point.x)), y: max(0, min(bounds.height, point.y)))
        }
        setZoom(zoomScale * (1 + event.magnification), anchor: pinchAnchor)
        if event.phase == .ended || event.phase == .cancelled { pinchAnchor = nil }
    }
    override func scrollWheel(with event: NSEvent) {
        guard zoomScale > 1 else { return }
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        pan.x += event.scrollingDeltaX * factor; pan.y += event.scrollingDeltaY * factor
        clampPan(); needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        (videoFrame == nil ? NSColor.textBackgroundColor : NSColor(calibratedWhite: 0.025, alpha: 1)).setFill()
        bounds.fill()
        guard let frame = videoFrame else {
            let text = placeholder as NSString
            text.draw(at: NSPoint(x: 24, y: bounds.midY), withAttributes: [.foregroundColor: NSColor.secondaryLabelColor,
                .font: NSFont.systemFont(ofSize: 15)])
            return
        }
        let sourceWidth = CGFloat(CVPixelBufferGetWidth(frame.pixels))
        let sourceHeight = CGFloat(CVPixelBufferGetHeight(frame.pixels))
        clampPan()
        let pictureRect = displayedImageRect
        if image == nil {
            let ci = CIImage(cvPixelBuffer: frame.pixels)
            image = context.createCGImage(ci, from: ci.extent)
        }
        guard let image else { return }
        NSImage(cgImage: image, size: NSSize(width: sourceWidth, height: sourceHeight))
            .draw(in: pictureRect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        onDraw?(frame, Date().timeIntervalSince1970)
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { setZoom(1); dragStart = nil; return }
        dragStart = convert(event.locationInWindow, from: nil)
        didDrag = false
        window?.makeFirstResponder(self)
    }
    override func mouseDragged(with event: NSEvent) {
        guard zoomScale > 1, let start = dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - start.x, dy = point.y - start.y
        if abs(dx) + abs(dy) > 3 || didDrag {
            didDrag = true; pan.x += dx; pan.y += dy; dragStart = point
            clampPan(); needsDisplay = true
        }
    }
    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        guard dragStart != nil, !didDrag else { return }
        guard let frame = videoFrame else { return }
        let point = convert(event.locationInWindow, from: nil)
        let pictureRect = displayedImageRect
        guard pictureRect.contains(point), pictureRect.width > 0 else { return }
        let x = Int((point.x - pictureRect.minX) / pictureRect.width * CGFloat(CVPixelBufferGetWidth(frame.pixels)))
        let y = Int((point.y - pictureRect.minY) / pictureRect.height * CGFloat(CVPixelBufferGetHeight(frame.pixels)))
        window?.makeFirstResponder(self)
        client?.sendPointer(x: x, y: y, click: true)
    }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), event.keyCode == 8 { client?.sendAction(2); return }
        let actions: [UInt16: UInt8] = [53: 1, 36: 4, 51: 5, 48: 6, 126: 7, 125: 8, 123: 9, 124: 10]
        if let action = actions[event.keyCode] { client?.sendAction(action) }
        else if let characters = event.characters, !event.modifierFlags.contains(.command) {
            client?.sendText(characters)
        }
    }
    func saveImage(to url: URL) {
        guard let image else { return }
        let bitmap = NSBitmapImageRep(cgImage: image)
        if let data = bitmap.representation(using: .png, properties: [:]) { try? data.write(to: url) }
    }
    func saveViewport(to url: URL) {
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return }
        cacheDisplay(in: bounds, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) { try? data.write(to: url, options: .atomic) }
    }
}

final class DesktopSidebarView: NSView {
    override var isFlipped: Bool { true }
}
