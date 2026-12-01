import AppKit

enum WorkspaceAppearance: String, CaseIterable {
    case system, dark, light
    static let preferenceKey = "workspaceAppearance"
    var title: String { switch self { case .system: "跟随系统"; case .dark: "深色"; case .light: "浅色" } }
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }
    static func saved(in defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: preferenceKey) ?? "") ?? .system
    }
    @MainActor func apply() { NSApp.appearance = appearance }
}

/// Opaque semantic surfaces keep remote capture inexpensive and follow macOS appearance.
enum WorkspaceTheme {
    static let surface = NSColor.controlBackgroundColor
    static let border = NSColor.separatorColor
    static let button = NSColor.quaternaryLabelColor.withAlphaComponent(0.09)
    static let pressed = NSColor.controlAccentColor.withAlphaComponent(0.16)
}

class WorkspaceSurfaceView: NSView {
    var fillColor: NSColor = WorkspaceTheme.surface
    var radius: CGFloat = 14
    var showsBorder = true

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        fillColor.setFill(); shape.fill()
        if showsBorder {
            WorkspaceTheme.border.setStroke(); shape.lineWidth = 1; shape.stroke()
        }
    }
}

final class WorkspaceNavigationButton: NSButton {
    var symbol = ""
    var selected = false { didSet { needsDisplay = true } }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor = selected ? .controlAccentColor : .labelColor
        if selected || isHighlighted {
            (selected ? NSColor.controlAccentColor.withAlphaComponent(0.12) : WorkspaceTheme.button).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let icon = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
                image.draw(in: rect); color.setFill(); rect.fill(using: .sourceAtop); return true
            }
            icon.draw(in: NSRect(x: 12, y: bounds.midY - 10, width: 20, height: 20))
        }
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: selected ? .semibold : .medium),
            .foregroundColor: color, .paragraphStyle: paragraph])
        text.draw(in: NSRect(x: 42, y: bounds.midY - ceil(text.size().height) / 2,
            width: max(0, bounds.width - 50), height: ceil(text.size().height)))
    }
}
