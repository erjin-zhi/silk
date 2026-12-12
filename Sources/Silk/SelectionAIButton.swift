import AppKit

/// 选中文字后浮在选区末尾右下方的「AI」小按钮，点一下等于右键里的「AI 改写…」。
/// 只是一个快捷入口，不拦截键盘，选区一变就跟着挪或者藏起来。
@MainActor
final class SelectionAIButton: NSButton {
    static let size = NSSize(width: 34, height: 22)

    convenience init(target: AnyObject?, action: Selector?) {
        self.init(frame: NSRect(origin: .zero, size: Self.size))
        self.target = target
        self.action = action
        title = ""
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        refusesFirstResponder = true
        wantsLayer = true
        toolTip = "AI 改写（⌃⌘A）"
        setAccessibilityLabel("AI 改写")
        isHidden = true
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var intrinsicContentSize: NSSize { Self.size }

    private var hovering = false
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
                                                          .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    // 鼠标一进来就是箭头。底下的编辑器和预览也会在鼠标移动时设光标（竖线），
    // 它们那边用 covers(_:at:) 让开，见 MarkdownTextView 和 PreviewWebView。
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
        NSCursor.arrow.set()
    }
    override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set() }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    /// 鼠标（窗口坐标）是否落在 `host` 里一个显示着的 AI 按钮上。
    static func covers(_ host: NSView, at locationInWindow: NSPoint) -> Bool {
        host.subviews.contains { view in
            guard let button = view as? SelectionAIButton, !button.isHidden else { return false }
            return button.bounds.contains(button.convert(locationInWindow, from: nil))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let pill = bounds.insetBy(dx: 1, dy: 1)
        let path = CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil)

        // 炫彩底，和改写小窗的光圈同一套颜色。
        context.saveGState()
        context.addPath(path)
        context.clip()
        let colors = [SiriGlowView.colors[0], SiriGlowView.colors[1], SiriGlowView.colors[4], SiriGlowView.colors[5]]
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: colors.map(\.cgColor) as CFArray, locations: [0, 0.3, 0.7, 1])!
        context.setAlpha(hovering ? 1 : 0.92)
        context.drawLinearGradient(gradient, start: CGPoint(x: pill.minX, y: pill.minY),
                                   end: CGPoint(x: pill.maxX, y: pill.maxY), options: [])
        context.restoreGState()

        context.addPath(path)
        context.setStrokeColor(NSColor.white.withAlphaComponent(hovering ? 0.7 : 0.35).cgColor)
        context.setLineWidth(1)
        context.strokePath()

        let sparkle = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold).applying(.init(paletteColors: [.white])))
        let label = NSAttributedString(string: "AI", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .heavy), .foregroundColor: NSColor.white,
        ])
        let labelSize = label.size()
        let iconSize = sparkle?.size ?? .zero
        let total = iconSize.width + 2 + labelSize.width
        var x = bounds.midX - total / 2
        if let sparkle {
            sparkle.draw(in: NSRect(x: x, y: bounds.midY - iconSize.height / 2, width: iconSize.width, height: iconSize.height))
            x += iconSize.width + 2
        }
        label.draw(at: NSPoint(x: x, y: bounds.midY - labelSize.height / 2))
    }

    /// 放在选区末尾右下方：左边对着最后一个字，往下错开一点，不压住选中的文字。
    /// `end` 是最后一个字的矩形（`container` 的坐标）。放不下时往左、往上挪，保持在可见范围里。
    static func frame(below end: NSRect, in visible: NSRect, flipped: Bool) -> NSRect {
        let gap: CGFloat = 4
        var x = end.maxX + 2
        var y = flipped ? end.maxY + gap : end.minY - gap - size.height
        x = min(max(x, visible.minX + 2), visible.maxX - size.width - 2)
        if flipped {
            if y + size.height > visible.maxY - 2 { y = end.minY - gap - size.height }
            y = max(y, visible.minY + 2)
        } else {
            if y < visible.minY + 2 { y = end.maxY + gap }
            y = min(y, visible.maxY - size.height - 2)
        }
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }
}
