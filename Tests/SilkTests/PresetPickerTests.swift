import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct PresetPickerTests {
    private let presets = (1...7).map { AIPreset(name: "项目\($0)", prompt: "要求\($0)", hint: "提示\($0)") }

    @Test func 再点已选方向可取消_来自更多的项目能与原第五项互换() throws {
        _ = NSApplication.shared
        let dir = TempDir()
        let picker = PresetPicker(style: false, store: ConfigStore(root: dir.url))
        var changes = 0
        picker.onChange = { changes += 1 }
        picker.update(presets, selected: "项目2")
        let segments = try #require(picker.arrangedSubviews.compactMap { $0 as? NSSegmentedControl }.first)
        let more = try #require(picker.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first)
        #expect(changes == 0)
        #expect(segments.trackingMode == .selectOne)
        #expect(segments.segmentCount == 5)
        #expect(segments.selectedSegment == 1)
        #expect(segments.toolTip(forSegment: 1) == "提示2")
        #expect(more.menu?.items.last?.title == "打开配置文件")
        _ = segments.sendAction(segments.action, to: segments.target)
        #expect(picker.selected == nil)
        #expect(segments.selectedSegment == -1)

        func choose(_ name: String) throws {
            let menu = try #require(more.menu)
            let index = try #require(menu.items.firstIndex { $0.representedObject as? String == name })
            menu.performActionForItem(at: index)
            #expect(picker.selected?.name == name)
            #expect(segments.selectedSegment == 4)
            #expect(segments.label(forSegment: 4) == name)
        }
        try choose("项目7")
        try choose("项目5")
        #expect(changes == 3)
        picker.update([], selected: "项目5")
        #expect(picker.selected == nil)
        #expect(segments.isHidden)
        #expect(more.menu?.items.last?.title == "打开配置文件")
        #expect(changes == 3)
    }

    @Test func 风格首项固定无_长名称限制宽度_可以禁用整组() throws {
        _ = NSApplication.shared
        let dir = TempDir()
        let picker = PresetPicker(style: true, store: ConfigStore(root: dir.url))
        let segments = try #require(picker.arrangedSubviews.compactMap { $0 as? NSSegmentedControl }.first)
        let more = try #require(picker.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first)
        let long = AIPreset(name: String(repeating: "长风格名", count: 50), prompt: "改写")
        picker.update(presets + [long], selected: long.name)
        #expect(segments.segmentCount == 5)
        #expect(segments.label(forSegment: 0) == "无")
        #expect(segments.selectedSegment == 4)
        #expect(picker.selected == long)
        #expect(segments.width(forSegment: 4) <= 100)
        #expect(more.item(withTitle: "项目4") != nil)
        segments.selectedSegment = 0
        _ = segments.sendAction(segments.action, to: segments.target)
        #expect(picker.selected == nil)
        #expect(segments.selectedSegment == 0)
        #expect(segments.label(forSegment: 4) == "项目4")
        picker.isEnabled = false
        #expect(!segments.isEnabled && !more.isEnabled)
    }
}
