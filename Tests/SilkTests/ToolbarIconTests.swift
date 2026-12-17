import AppKit
import Testing
@testable import Silk

@MainActor
@Suite(.serialized) struct ToolbarIconTests {
    @Test func 每个按钮都包含可随外观着色的动效帧() throws {
        for icon in ToolbarIcon.allCases {
            let frames = icon.frames
            #expect(frames.count > 1)
            #expect(icon.image.isTemplate)
            #expect(icon.image === icon.image)
            #expect(frames.first?.tiffRepresentation != icon.image.tiffRepresentation)
            #expect(frames.allSatisfy { $0.isTemplate && $0.size == icon.image.size && $0.accessibilityDescription == icon.image.accessibilityDescription })
            #expect(frames.contains { $0.tiffRepresentation != icon.image.tiffRepresentation })
        }
    }

    @Test func 关于窗口和第三方许可都包含KubaiIcons() throws {
        #expect(AboutWindowController.credits.contains { $0.name == "Kubai Icons" && $0.url == "https://icons.kubai.design/" })
        let dir = try #require(Resources.directory("Licenses"))
        let license = try String(contentsOf: dir.appending(path: "KubaiIcons.txt"), encoding: .utf8)
        #expect(license.contains("Copyright (c) 2026 Kubai087 and the Kubai Icons contributors"))
        #expect(license.contains("The above copyright notice and this permission notice"))
    }

    @Test func 工具栏悬停不改变模式和编辑历史菜单() async throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        let file = env.dir.write("notes/hello.md", "# Silk")
        app.open(file)
        defer { app.windows.forEach { $0.window?.close() } }
        let controller = try #require(app.windows.first), window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        controller.docView.setMode(.split, remember: false)
        let toolbar = try #require(window.toolbar)
        let group = try #require(toolbar.items.compactMap { $0 as? NSToolbarItemGroup }.first)
        let history = try #require(toolbar.items.compactMap { $0 as? NSMenuToolbarItem }.first)
        let selection = group.selectedIndex, menu = history.menu
        func trackers(in view: NSView) -> [IconHover] {
            view.trackingAreas.compactMap { $0.owner as? IconHover } + view.subviews.flatMap { trackers(in: $0) }
        }
        let root = try #require(window.contentView?.superview)
        let bindings = trackers(in: root)
        #expect(bindings.count == 6)
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        #expect(trackers(in: root).count == bindings.count)
        let picker = try #require(bindings.first { $0.control is NSSegmentedControl })
        let segments = try #require(picker.control as? NSSegmentedControl)
        #expect(selection == 1)
        #expect(segments.image(forSegment: 1) === ToolbarIcon.split.frames[0])
        let clock = try #require(bindings.first { ($0.control as? NSButton)?.image === ToolbarIcon.editHistory.image })
        let button = try #require(clock.control as? NSButton)
        func point(_ n: Int) -> NSPoint {
            let column = segments.userInterfaceLayoutDirection == .rightToLeft ? 2 - n : n
            return segments.convert(NSPoint(x: segments.bounds.width * (CGFloat(column) + 0.5) / 3, y: segments.bounds.midY), to: nil)
        }
        picker.update(at: point(0))
        picker.update(at: point(2))
        clock.update(at: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil))
        try await Task.sleep(for: .milliseconds(130))
        #expect(segments.image(forSegment: 0) === ToolbarIcon.read.image)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #expect((segments.image(forSegment: 2) === ToolbarIcon.source.image) == reduced)
        #expect((button.image === ToolbarIcon.editHistory.image) == reduced)
        picker.update(at: point(2), reduceMotion: true)
        clock.stop()
        try await Task.sleep(for: .milliseconds(45))
        #expect(segments.image(forSegment: 2) === ToolbarIcon.source.image)
        #expect(button.image === ToolbarIcon.editHistory.image)
        #expect(group.selectedIndex == selection)
        #expect(menu === history.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        #expect(history.label == "编辑历史")
        #expect(menu.items.contains { $0.title == "暂无可恢复的版本" })
        #expect(!menu.items.contains { $0.representedObject is URL })
    }
}
