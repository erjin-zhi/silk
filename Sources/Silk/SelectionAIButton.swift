import AppKit

@MainActor
final class SelectionAIButton: NSButton {
    static let size = NSSize(width: 34, height: 22)
    private var hovering = false, tracking: NSTrackingArea?

    convenience init(target: AnyObject?, action: Selector?) {
        self.init(frame: NSRect(origin: .zero, size: Self.size)); self.target = target; self.action = action
        title = ""; isBordered = false; bezelStyle = .regularSquare; focusRingType = .none; refusesFirstResponder = true; wantsLayer = true
        toolTip = "AI 改写（⌃⌘A）"; setAccessibilityLabel("AI 改写"); isHidden = true
    }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var intrinsicContentSize: NSSize { Self.size }
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); if let tracking { removeTrackingArea(tracking) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a); tracking = a
    }
    override func mouseEntered(with e: NSEvent) { hovering = true; needsDisplay = true; NSCursor.arrow.set() }
    override func mouseMoved(with e: NSEvent) { NSCursor.arrow.set() }
    override func cursorUpdate(with e: NSEvent) { NSCursor.arrow.set() }
    override func mouseExited(with e: NSEvent) { hovering = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    static func covers(_ host: NSView, at locationInWindow: NSPoint) -> Bool {
        host.subviews.contains { ($0 as? SelectionAIButton).map { !$0.isHidden && $0.bounds.contains($0.convert(locationInWindow, from: nil)) } == true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pill = bounds.insetBy(dx: 1, dy: 1), path = CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil)
        ctx.saveGState(); ctx.addPath(path); ctx.clip(); ctx.setAlpha(hovering ? 1 : 0.92)
        let cols = [SiriGlowView.colors[0], SiriGlowView.colors[1], SiriGlowView.colors[4], SiriGlowView.colors[5]].map(\.cgColor) as CFArray
        ctx.drawLinearGradient(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: cols, locations: [0, 0.3, 0.7, 1])!, start: CGPoint(x: pill.minX, y: pill.minY), end: CGPoint(x: pill.maxX, y: pill.maxY), options: [])
        ctx.restoreGState(); ctx.addPath(path); ctx.setStrokeColor(NSColor.white.withAlphaComponent(hovering ? 0.7 : 0.35).cgColor); ctx.setLineWidth(1); ctx.strokePath()
        let sp = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .bold).applying(.init(paletteColors: [.white])))
        let lbl = NSAttributedString(string: "AI", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .heavy), .foregroundColor: NSColor.white])
        let ls = lbl.size(), isz = sp?.size ?? .zero; var x = bounds.midX - (isz.width + 2 + ls.width) / 2
        if let sp { sp.draw(in: NSRect(x: x, y: bounds.midY - isz.height / 2, width: isz.width, height: isz.height)); x += isz.width + 2 }
        lbl.draw(at: NSPoint(x: x, y: bounds.midY - ls.height / 2))
    }

    static func frame(below end: NSRect, in visible: NSRect, flipped: Bool) -> NSRect {
        let gap: CGFloat = 4, x = min(max(end.maxX + 2, visible.minX + 2), visible.maxX - size.width - 2)
        var y = flipped ? end.maxY + gap : end.minY - gap - size.height
        if flipped { if y + size.height > visible.maxY - 2 { y = end.minY - gap - size.height }; y = max(y, visible.minY + 2) }
        else { if y < visible.minY + 2 { y = end.maxY + gap }; y = min(y, visible.maxY - size.height - 2) }
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }
}
