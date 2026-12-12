import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct AIMenuTests {
    @Test func 菜单只有一个改写入口() throws {
        _ = NSApplication.shared
        let menu = MainMenu.make(recentMenu: NSMenu())
        let index = menu.indexOfItem(withTitle: "AI")
        #expect(index == menu.indexOfItem(withTitle: "格式") + 1)
        #expect(index == menu.indexOfItem(withTitle: "显示") - 1)
        let ai = try #require(menu.item(withTitle: "AI")?.submenu)
        #expect(ai.items.filter { !$0.isSeparatorItem }.map(\.title) == ["AI 改写…", "打开配置文件"])
        let rewrite = try #require(ai.item(withTitle: "AI 改写…"))
        #expect(rewrite.action == #selector(WorkspaceWindowController.aiRewrite(_:)))
        #expect(rewrite.identifier?.rawValue == "ai-rewrite")
        #expect(rewrite.keyEquivalent == "a")
        #expect(rewrite.keyEquivalentModifierMask == [.command, .control])
        #expect(ai.item(withTitle: "打开配置文件")?.keyEquivalent == ",")
    }

    @Test func 编辑器右键直接是改写入口而不是子菜单() throws {
        _ = NSApplication.shared
        let editor = MarkdownTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let menu = try #require(editor.menu(for: event))
        let item = try #require(menu.item(withTitle: "AI 改写…"))
        #expect(menu.index(of: item) == 1)
        #expect(item.submenu == nil)
        #expect(item.action == #selector(WorkspaceWindowController.aiRewrite(_:)))
    }
}
