import AppKit
import Testing
@testable import Silk

@Suite struct KeybindTests {
    @Test func modifiersAndFunctionKeys() throws {
        let combo = try #require(Keybind.parse("Cmd+Alt+ShIfT+F"))
        #expect(combo == Keybind.parse("opt+shift+cmd+f"))
        #expect(combo.key == "f")
        #expect(combo.modifiers == [.command, .option, .shift])
        #expect(Keybind.parse("ctrl+F1")?.key == String(NSEvent.SpecialKey.f1.unicodeScalar))
        #expect(Keybind.parse("ctrl+F12")?.key == String(NSEvent.SpecialKey.f12.unicodeScalar))
    }

    @Test func shiftedSymbols() throws {
        let symbols = ["comma": "<", "period": ">", "equal": "+", "minus": "_", "slash": "?", "0": ")", "4": "$"]
        for (name, expected) in symbols {
            let binding = try #require(Keybind.parse("cmd+shift+" + name))
            #expect(binding.key == expected)
            #expect(binding.modifiers == .command)
        }
        #expect(Keybind.parse("ctrl+opt+9")?.key == "9")
        #expect(Keybind.parse("cmd+equal")?.key == "=")
    }

    @Test(arguments: ["", "a", "shift+1", "ctrl+", "ctrl++6", "alt+opt+x", "cmd+ctrl", "cmd+ab", "cmd+f13", "cmd+f01", "cmd+=", "super+a"])
    func rejectsInvalidCombinations(_ text: String) {
        #expect(Keybind.parse(text) == nil)
    }

    @MainActor
    @Test func rejectsConflictsInOrderAndIgnoresOldDirections() {
        _ = NSApplication.shared
        let menu = NSMenu()
        let child = NSMenu()
        menu.addItem(withTitle: "子菜单", action: nil, keyEquivalent: "").submenu = child
        let item = child.addItem(withTitle: "AI 改写…", action: nil, keyEquivalent: "a")
        item.keyEquivalentModifierMask = [.command, .control]
        let old = child.addItem(withTitle: "上一轮方向", action: nil, keyEquivalent: "9")
        old.keyEquivalentModifierMask = [.control, .option]
        old.identifier = .init("ai-action:上一轮方向")

        var issues: [ConfigIssue] = []
        let bindings = Keybind.resolve([
            ("甲", "ctrl+cmd+a", .init(file: nil, line: 2)),
            ("乙", "ctrl+opt+9", .init(file: nil, line: 4)),
            ("丙", "alt+CTRL+9", .init(file: nil, line: 6)),
            ("丁", "shift+b", .init(file: nil, line: 8)),
        ], in: menu, issues: &issues)
        #expect(bindings.count == 1)
        #expect(bindings["乙"] == Keybind.parse("ctrl+opt+9"))
        #expect(issues.map(\.location.line) == [2, 6, 8])
        #expect(issues.first?.message == "ctrl+cmd+a 已被「AI 改写…」占用")
        #expect(issues.contains { $0.message == "alt+CTRL+9 已被「乙」占用" })
    }

    @MainActor
    @Test func checksRealMenusAndStableIdentifiers() {
        _ = NSApplication.shared
        let menu = MainMenu.make(recentMenu: NSMenu())
        var ids = Set<String>()
        func visit(_ menu: NSMenu) {
            for item in menu.items {
                if let child = item.submenu { visit(child) }
                if !item.keyEquivalent.isEmpty {
                    #expect(item.identifier != nil)
                    if let id = item.identifier?.rawValue { ids.insert(id) }
                }
            }
        }
        visit(menu)
        #expect(ids.isSuperset(of: ["quick-open", "export-pdf", "heading-1", "open-config", "reload-config"]))
        var issues: [ConfigIssue] = []
        let claimed = ["cmd+1", "cmd+comma", "cmd+shift+comma", "cmd+shift+equal", "cmd+shift+0", "cmd+shift+e"]
        let bindings = Keybind.resolve(claimed.enumerated().map { index, key in
            (key, key, ConfigLocation(file: nil, line: index + 1))
        }, in: menu, issues: &issues)
        #expect(bindings.isEmpty)
        #expect(issues.count == claimed.count)
    }
}
