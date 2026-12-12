import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct AIMenuTests {
    @Test func 快捷方向提示实际目标主机且标题不可点() throws {
        _ = NSApplication.shared
        let suite = "silk-menu-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let menu = NSMenu()
        var config = AIConfig()
        config.actions = [AIPreset(name: "润色", prompt: "保留原意")]
        MainMenu.populateAI(menu, config: config, defaults: defaults)
        #expect(menu.items.first?.title == "润色")
        config.providers = [
            AIProvider(name: "甲", kind: .openai, baseURL: "https://a.example/v1", model: "a"),
            AIProvider(name: "乙", kind: .openai, baseURL: "https://b.example/v1", model: "b"),
        ]
        config.defaultProvider = "乙"
        for (preferred, host) in [("已删除", "b.example"), ("甲", "a.example")] {
            defaults.set(preferred, forKey: "aiProvider")
            MainMenu.populateAI(menu, config: config, defaults: defaults)
            let context = try #require(MainMenu.aiContextItem(config: config, defaults: defaults).submenu)
            for target in [menu, context] {
                let title = try #require(target.items.first)
                #expect(title.title == "点选后立即发送到 \(host)")
                #expect(title.isSectionHeader && !title.isEnabled && title.action == nil)
                #expect(target.items[1].title == "润色")
            }
        }
    }

    @Test func 菜单位置与完整入口() throws {
        _ = NSApplication.shared
        let menu = MainMenu.make(recentMenu: NSMenu())
        let index = menu.indexOfItem(withTitle: "AI")
        #expect(index == menu.indexOfItem(withTitle: "格式") + 1)
        #expect(index == menu.indexOfItem(withTitle: "显示") - 1)
        let ai = try #require(menu.item(withTitle: "AI")?.submenu)
        #expect(ai.delegate != nil)
        let full = try #require(ai.item(withTitle: "整理与改写…"))
        #expect(full.action == #selector(WorkspaceWindowController.aiRewrite(_:)))
        #expect(full.identifier?.rawValue == "ai-rewrite")
        #expect(full.keyEquivalent == "a")
        #expect(full.keyEquivalentModifierMask == [.command, .control])
        #expect(ai.item(withTitle: "打开配置文件")?.keyEquivalent == ",")
    }

    @Test func 方向在菜单和右键中共用快捷键_冲突仍保留方向() throws {
        _ = NSApplication.shared
        let main = MainMenu.make(recentMenu: NSMenu())
        let ai = try #require(main.item(withTitle: "AI")?.submenu)
        var config = AIConfig()
        config.actions = [AIPreset(name: "自定义", prompt: "保留原意", hint: "简短"), AIPreset(name: "冲突", prompt: "提炼")]
        var issues: [ConfigIssue] = []
        config.bindings = Keybind.resolve([
            ("自定义", "ctrl+opt+9", .init(file: nil, line: 3)),
            ("冲突", "ctrl+cmd+a", .init(file: nil, line: 7)),
        ], in: main, issues: &issues)
        #expect(issues.map(\.location.line) == [7])
        #expect(issues.first?.message == "ctrl+cmd+a 已被「整理与改写…」占用")
        MainMenu.populateAI(ai, config: config)
        let item = MainMenu.aiContextItem(config: config)
        let context = try #require(item.submenu)
        #expect(context.title == "AI 改写")
        #expect(context.item(withTitle: "打开配置文件") == nil)
        for menu in [ai, context] {
            let custom = try #require(menu.item(withTitle: "自定义"))
            #expect(custom.action == #selector(WorkspaceWindowController.aiQuickRewrite(_:)))
            #expect(custom.representedObject as? String == "自定义")
            #expect(custom.identifier?.rawValue == "ai-action:自定义")
            #expect(custom.toolTip == "简短")
            #expect(custom.keyEquivalent == "9")
            #expect(custom.keyEquivalentModifierMask == [.control, .option])
            let conflict = try #require(menu.item(withTitle: "冲突"))
            #expect(conflict.keyEquivalent.isEmpty)
            #expect(conflict.action == custom.action)
            #expect(menu.item(withTitle: "整理与改写…")?.keyEquivalent == "a")
        }

        let recorder = AIMenuRecorder()
        let direction = try #require(context.item(withTitle: "自定义"))
        direction.target = recorder
        direction.action = #selector(AIMenuRecorder.pick(_:))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: 0, windowNumber: 0,
            context: nil, characters: "9", charactersIgnoringModifiers: "9", isARepeat: false, keyCode: 25
        ))
        #expect(context.performKeyEquivalent(with: event))
        #expect(recorder.selected == "自定义")
    }
}

@MainActor
private final class AIMenuRecorder: NSObject {
    var selected: String?
    @objc func pick(_ item: NSMenuItem) { selected = item.representedObject as? String }
}
