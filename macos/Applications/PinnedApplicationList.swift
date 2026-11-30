import AppKit

private let pinnedDragType = NSPasteboard.PasteboardType("com.kozono.loupe.pinned-application")

/// Only the handle starts a drag; clicking an application still opens its picker.
final class PinnedApplicationDragHandle: NSView, NSDraggingSource {
    weak var list: PinnedApplicationList?
    var index = 0
    var applicationName = ""
    var canDrag = false { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    private var isDragging = false

    override func draw(_ dirtyRect: NSRect) {
        let text = NSAttributedString(string: "⠿", attributes: [
            .font: NSFont.systemFont(ofSize: 21),
            .foregroundColor: canDrag ? NSColor.secondaryLabelColor : NSColor.disabledControlTextColor
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }

    override func resetCursorRects() {
        if canDrag { addCursorRect(bounds, cursor: .openHand) }
    }
    override func mouseDown(with event: NSEvent) { isDragging = false }
    override func mouseDragged(with event: NSEvent) {
        guard canDrag, !isDragging, let list else { return }
        let item = NSPasteboardItem()
        item.setString(String(index), forType: pinnedDragType)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        let preview = NSImage(size: NSSize(width: 220, height: 36), flipped: false) { rect in
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            NSAttributedString(string: self.applicationName, attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
            ]).draw(in: rect.insetBy(dx: 12, dy: 8))
            return true
        }
        draggingItem.setDraggingFrame(NSRect(x: 0, y: 0, width: 220, height: 36), contents: preview)
        isDragging = true
        list.clearDropIndicator()
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        list?.clearDropIndicator()
    }
}

final class PinnedApplicationList: NSStackView {
    var itemCount = 0
    var onMove: ((Int, Int) -> Void)?
    private let dropIndicator = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([pinnedDragType])
        dropIndicator.wantsLayer = true
        dropIndicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        dropIndicator.isHidden = true
        addSubview(dropIndicator)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func clearDropIndicator() { dropIndicator.isHidden = true }

    private func sourceIndex(_ sender: NSDraggingInfo) -> Int? {
        guard let handle = sender.draggingSource as? PinnedApplicationDragHandle,
              handle.list === self, itemCount > 1,
              let text = sender.draggingPasteboard.string(forType: pinnedDragType),
              let index = Int(text), index >= 0, index < itemCount else { return nil }
        return index
    }
    private func insertionIndex(_ sender: NSDraggingInfo) -> Int {
        let point = convert(sender.draggingLocation, from: nil)
        for (index, view) in arrangedSubviews.prefix(itemCount).enumerated() {
            if isFlipped ? point.y < view.frame.midY : point.y > view.frame.midY { return index }
        }
        return itemCount
    }
    private func updateDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sourceIndex(sender) != nil, arrangedSubviews.count >= itemCount else { clearDropIndicator(); return [] }
        let index = insertionIndex(sender)
        let view = arrangedSubviews[min(index, itemCount - 1)]
        let y = index < itemCount ? (isFlipped ? view.frame.minY : view.frame.maxY) : (isFlipped ? view.frame.maxY : view.frame.minY)
        dropIndicator.frame = NSRect(x: 0, y: y - 1, width: bounds.width, height: 2)
        dropIndicator.isHidden = false
        return .move
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { updateDrop(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { clearDropIndicator() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { sourceIndex(sender) != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearDropIndicator() }
        guard let source = sourceIndex(sender) else { return false }
        let insertion = insertionIndex(sender)
        let destination = insertion > source ? insertion - 1 : insertion
        guard destination >= 0, destination < itemCount else { return false }
        if source != destination { onMove?(source, destination) }
        return true
    }
}
