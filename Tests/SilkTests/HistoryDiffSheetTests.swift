import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct HistoryDiffSheetTests {
    private func buttons(_ sheet: DiffSheet) -> [NSButton] {
        sheet.view.subviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
    }

    @Test func 历史版本与当前内容可切换源码对比且不提供磁盘操作() {
        _ = NSApplication.shared
        let sheet = DiffSheet(fileName: "记录.md", historical: "旧稿", versionLabel: "昨天", current: "新稿", base: .temporaryDirectory) { _ in
            Issue.record("预览不应触发恢复或取消")
        }
        let actions = buttons(sheet)
        #expect(actions.map(\.title) == ["取消", "恢复此版本"])
        #expect(actions.last?.isEnabled == true)
        #expect(sheet.comparison.content?.titles == ["历史版本", "当前内容"])
        #expect(sheet.comparison.content?.before == "旧稿")
        #expect(sheet.comparison.content?.after == "新稿")
        sheet.display.selectedSegment = 1
        _ = sheet.display.sendAction(sheet.display.action, to: sheet.display.target)
        #expect(sheet.textView.string.contains("−  旧稿"))
        #expect(sheet.textView.string.contains("+  新稿"))
    }

    @Test func 内容相同时禁用恢复但换行符差异仍可恢复() {
        _ = NSApplication.shared
        for current in ["甲\n乙", "甲\r\n乙"] {
            let sheet = DiffSheet(fileName: "记录.md", historical: "甲\n乙", versionLabel: "昨天", current: current, base: .temporaryDirectory) { _ in }
            #expect(buttons(sheet).last?.isEnabled == current.contains("\r\n"))
        }
    }
}
