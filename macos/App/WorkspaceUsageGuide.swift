import AppKit

@MainActor
final class WorkspaceUsageGuide {
    static let shared = WorkspaceUsageGuide()
    private var window: NSWindow?

    func show() {
        if window == nil {
            guard let url = Bundle.main.url(forResource: "UsageGuide", withExtension: "md"),
                  let source = try? String(contentsOf: url, encoding: .utf8) else {
                let alert = NSAlert()
                alert.messageText = "无法打开使用说明"
                alert.informativeText = "安装包中缺少使用说明，请重新安装掌桌。"
                alert.runModal()
                return
            }
            let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == CGMainDisplayID()
            }) ?? NSScreen.screens.first!
            let width = min(700, screen.visibleFrame.width - 60)
            let height = min(760, screen.visibleFrame.height - 60)
            let created = NSWindow(contentRect: NSRect(x: screen.visibleFrame.midX - width / 2,
                y: screen.visibleFrame.midY - height / 2, width: width, height: height),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            created.title = AppBranding.name + " · 使用说明"
            created.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-usage-window")
            created.contentMinSize = NSSize(width: 480, height: 360)
            created.isReleasedWhenClosed = false
            created.backgroundColor = .windowBackgroundColor
            let scroll = NSScrollView(frame: created.contentView!.bounds)
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            text.identifier = NSUserInterfaceItemIdentifier("zhangzhuo-usage-text")
            text.setAccessibilityLabel("掌桌使用说明")
            text.isEditable = false; text.isSelectable = true; text.isRichText = true
            text.drawsBackground = false; text.textContainerInset = NSSize(width: 28, height: 24)
            text.isVerticallyResizable = true; text.isHorizontallyResizable = false
            text.autoresizingMask = [.width]
            text.minSize = NSSize(width: 0, height: height)
            text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            text.textContainer?.widthTracksTextView = true
            text.textContainer?.containerSize = NSSize(width: width - 56, height: CGFloat.greatestFiniteMagnitude)
            text.isContinuousSpellCheckingEnabled = false
            text.isAutomaticSpellingCorrectionEnabled = false
            scroll.documentView = text
            created.contentView?.addSubview(scroll)
            text.textStorage?.setAttributedString(Self.render(source))
            window = created
        }
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // The bundled guide uses headings, paragraphs, lists, emphasis and inline
    // keys. Render that small subset natively from the same Markdown as GitHub.
    private static func render(_ source: String) -> NSAttributedString {
        let document = NSMutableAttributedString(string: "")
        let inline = try! NSRegularExpression(pattern: #"\*\*([^*]+)\*\*|`([^`]+)`"#)
        let numbered = try! NSRegularExpression(pattern: #"^\d+\. "#)
        for raw in source.components(separatedBy: .newlines) {
            guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            var line = raw, size: CGFloat = 15, weight: NSFont.Weight = .regular
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4; paragraph.paragraphSpacing = 10
            for (prefix, headingSize) in [("### ", CGFloat(17)), ("## ", CGFloat(20)), ("# ", CGFloat(27))] {
                if line.hasPrefix(prefix) {
                    line.removeFirst(prefix.count); size = headingSize; weight = .semibold
                    paragraph.paragraphSpacingBefore = 16; paragraph.paragraphSpacing = 12
                    break
                }
            }
            if line.hasPrefix("- ") {
                line = "• " + line.dropFirst(2)
                paragraph.headIndent = 18
            } else if numbered.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
                paragraph.headIndent = 22
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
            ]
            let ns = line as NSString
            var cursor = 0
            for match in inline.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                document.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), attributes: attributes))
                let isBold = match.range(at: 1).location != NSNotFound
                let content = match.range(at: isBold ? 1 : 2)
                var styled = attributes
                styled[.font] = isBold ? NSFont.systemFont(ofSize: size, weight: .semibold) : NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular)
                document.append(NSAttributedString(string: ns.substring(with: content), attributes: styled))
                cursor = match.range.location + match.range.length
            }
            document.append(NSAttributedString(string: ns.substring(from: cursor) + "\n", attributes: attributes))
        }
        return document
    }
}
