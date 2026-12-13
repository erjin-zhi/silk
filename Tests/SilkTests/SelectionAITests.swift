import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct SelectionAITests {
    @Test func 彩色从选区一侧斜扫过小窗_扫完边缘呼吸流动_最后熄灭() {
        let start = SiriGlowView.frame(at: 0)
        #expect(start.intensity == 0)
        // 斜扫：前沿从起点边外面一直推到对面边外面，开头推得快。
        let fronts = stride(from: 0.0, through: SiriGlowView.sweepEnd, by: 0.05).map { SiriGlowView.frame(at: $0).front }
        #expect(zip(fronts, fronts.dropFirst()).allSatisfy { $0 < $1 })
        #expect(fronts.first! < 0 && fronts.last! > 1.1)
        #expect(SiriGlowView.frame(at: 0.15).front > 0.4)
        // 扫的时候里面有彩色：前沿亮，前沿前面没有，身后留一层淡色。
        let mid = SiriGlowView.frame(at: 0.2)
        #expect(mid.wash == 1)
        #expect(SiriGlowView.washAlpha(at: mid.front + 0.1, front: mid.front, wash: 1) == 0)
        #expect(SiriGlowView.washAlpha(at: mid.front, front: mid.front, wash: 1) > 0.5)
        let behind = SiriGlowView.washAlpha(at: mid.front - 0.4, front: mid.front, wash: 1)
        #expect(behind > 0 && behind < 0.2)
        // 边缘光只在扫过的地方亮。
        #expect(SiriGlowView.reveal(at: mid.front - 0.1, front: mid.front) == 1)
        #expect(SiriGlowView.reveal(at: mid.front + 0.1, front: mid.front) == 0)
        // 扫完后里面的彩色退掉，只留边缘。
        #expect(SiriGlowView.frame(at: 1.1).wash == 0)
        // 呼吸：边缘光粗细和亮度有起伏，但幅度不大；颜色一直在流动。
        let held = stride(from: 1.1, to: SiriGlowView.holdEnd, by: 0.05).map { SiriGlowView.frame(at: $0) }
        let widths = held.map(\.width)
        #expect((widths.max() ?? 0) - (widths.min() ?? 0) > 0.15)
        #expect((widths.max() ?? 0) < 1.3 && (widths.min() ?? 0) > 0.8)
        #expect(held.allSatisfy { $0.intensity >= 0.79 && $0.intensity <= 1 })
        #expect(SiriGlowView.frame(at: 1.5).flow > SiriGlowView.frame(at: 0.8).flow)
        // 最后变细、变淡，到点归零。
        #expect(SiriGlowView.frame(at: 2.65).intensity < 0.05)
        #expect(SiriGlowView.frame(at: 2.65).width < SiriGlowView.frame(at: 1.8).width)
        #expect(SiriGlowView.frame(at: SiriGlowView.duration) == SiriGlowView.Frame())
    }

    @Test func 减少动态效果时只淡入淡出() {
        let frames = stride(from: 0.0, to: SiriGlowView.duration, by: 0.05).map {
            SiriGlowView.frame(at: $0, reduceMotion: true)
        }
        #expect(frames.allSatisfy { $0.width == 1 && $0.flow == 0 && $0.wash == 0 && $0.front > 1.1 })
        #expect(frames.map(\.intensity).max() ?? 0 <= 0.8)
    }

    @Test func 光圈播完自己移除_不挡点击() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: .borderless,
                              backing: .buffered, defer: false)
        let glow = SiriGlowView(frame: window.contentView!.bounds)
        window.contentView!.addSubview(glow)
        #expect(glow.hitTest(NSPoint(x: 150, y: 100)) == nil)
        glow.play()
        #expect(glow.isPlaying)
        for _ in 0..<300 where glow.superview != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(glow.superview == nil && !glow.isPlaying)
    }

    @Test func AI按钮放在选区末尾右下方且不压住选区() {
        let size = SelectionAIButton.size
        let visible = NSRect(x: 0, y: 0, width: 600, height: 400)
        // 三行选区：最后一行到 x=214 为止。按钮在末尾字右下方，整块选区下面。
        let end = NSRect(x: 200, y: 140, width: 14, height: 20), box = NSRect(x: 20, y: 100, width: 560, height: 60)
        let below = SelectionAIButton.frame(for: .init(end: end, bounds: box), in: visible, flipped: true)
        #expect(below.minX == end.maxX + 2 && below.minY == box.maxY + 4 && below.size == size)
        // 末尾矩形不在最底下（预览里的边框矩形）也照样落在整块选区外。
        let odd = SelectionAIButton.frame(for: .init(end: NSRect(x: 200, y: 110, width: 14, height: 20), bounds: box), in: visible, flipped: true)
        #expect(!odd.intersects(box))
        // 下方放不下：去选区上方，不退回选区里面。
        let lowBox = NSRect(x: 20, y: 300, width: 560, height: 90), lowEnd = NSRect(x: 200, y: 370, width: 14, height: 20)
        let above = SelectionAIButton.frame(for: .init(end: lowEnd, bounds: lowBox), in: visible, flipped: true)
        #expect(above.maxY <= lowBox.minY && !above.intersects(lowBox))
        // 选区占满可见区：贴到末行右侧。
        let full = SelectionAIButton.frame(for: .init(end: NSRect(x: 200, y: 200, width: 14, height: 20), bounds: visible), in: visible, flipped: true)
        #expect(full.minX >= 214 && full.maxX <= visible.maxX - 2)
        let right = SelectionAIButton.frame(for: .init(end: NSRect(x: 590, y: 100, width: 10, height: 20), bounds: NSRect(x: 590, y: 100, width: 10, height: 20)), in: visible, flipped: true)
        #expect(right.maxX <= visible.maxX - 2)
        let cocoa = SelectionAIButton.frame(for: .init(end: end, bounds: end), in: visible, flipped: false)
        #expect(cocoa.maxY == end.minY - 4)
    }

    @Test func 编辑器选中文字才显示AI按钮_点了走改写入口() throws {
        _ = NSApplication.shared
        let dir = TempDir()
        let doc = DocumentViewController()
        let window = NSWindow(contentViewController: doc)
        window.setContentSize(NSSize(width: 900, height: 600))
        defer { window.close() }
        doc.open(dir.write("a.md", "第一段\n\n第二段要改写\n"))
        doc.setMode(.source, remember: false)
        doc.view.layoutSubtreeIfNeeded()
        let button = doc.editorAIButton
        #expect(button.isHidden)
        var tapped: Bool?
        doc.onAIButton = { tapped = $0 }
        let textView = try #require(button.superview as? NSTextView)
        textView.setSelectedRange((doc.text as NSString).range(of: "第二段要改写"))
        #expect(!button.isHidden)
        let end = try #require(doc.selectionEndRect(in: textView, range: textView.selectedRange()))
        #expect(button.frame.minX >= end.maxX && button.frame.minY >= end.maxY)
        // 多行选区：按钮在最后一行右下方，不压住任何一行。
        textView.setSelectedRange(NSRange(location: 0, length: (doc.text as NSString).range(of: "第二段要改写").upperBound))
        let box = try #require(doc.selectionRects(in: textView, range: textView.selectedRange())).bounds
        #expect(!button.frame.intersects(box) && button.frame.minY >= box.maxY)
        textView.setSelectedRange((doc.text as NSString).range(of: "第二段要改写"))
        // 鼠标在按钮上：编辑器让开，不再设竖线光标；移出按钮就交还给编辑器。
        let inside = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let outside = button.convert(NSPoint(x: button.bounds.maxX + 40, y: button.bounds.midY), to: nil)
        #expect(SelectionAIButton.covers(textView, at: inside))
        #expect(!SelectionAIButton.covers(textView, at: outside))
        let moved = try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: inside, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        ))
        NSCursor.iBeam.set()
        textView.mouseMoved(with: moved)
        #expect(NSCursor.current == NSCursor.arrow)
        #expect(button.sendAction(button.action, to: button.target))
        #expect(tapped == false && button.isHidden)
        #expect(!SelectionAIButton.covers(textView, at: inside))
        // 只选到空白或换行不显示。
        textView.setSelectedRange(NSRange(location: 3, length: 2))
        #expect(button.isHidden)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(button.isHidden)
        // 阅读模式下编辑器藏起来了，不显示。
        textView.setSelectedRange(NSRange(location: 0, length: 3))
        #expect(!button.isHidden)
        doc.setMode(.read, remember: false)
        textView.setSelectedRange(NSRange(location: 0, length: 2))
        #expect(button.isHidden)
    }
}
