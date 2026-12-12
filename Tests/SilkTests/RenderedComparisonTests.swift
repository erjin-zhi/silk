import AppKit
import Testing
import WebKit
@testable import Silk

@MainActor
@Suite(.serialized) struct RenderedComparisonTests {
    private func ready(_ view: RenderedComparison) async throws {
        view.layoutSubtreeIfNeeded()
        for _ in 0..<400 where view.webView.isHidden { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!view.webView.isHidden)
    }

    private func check(_ view: RenderedComparison, _ js: String) async throws {
        let result: Bool = try await withCheckedThrowingContinuation { continuation in
            view.webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
                continuation.resume(with: result.map { $0 as? Bool == true })
            }
        }
        #expect(result, "\(js)")
    }

    @Test func inlineRewriteKeepsDocumentLayoutAndShowsOnlyChangedWords() async throws {
        _ = NSApplication.shared
        let view = RenderedComparison(frame: NSRect(x: 0, y: 0, width: 900, height: 440))
        let text = "# 本周进展 🌿\n\n- 完成 **18 项**\n- 已复核\n\n![本地图片](logo.png)"
        let range = (text as NSString).range(of: "18")
        view.show(.rewrite(text, range: range, result: "28", base: URL(filePath: "/tmp/silk-assets")))
        try await ready(view)
        try await check(view, """
            const q = s => document.querySelector(s);
            return document.querySelectorAll('.comparison-row').length === 3
                && document.querySelectorAll('.comparison-change').length === 1
                && q('.comparison-before h1').textContent === '本周进展 🌿'
                && q('.comparison-before li strong').textContent === '18 项'
                && q('.comparison-after li strong').textContent === '28 项'
                && q('.comparison-after .comparison-word').textContent === '2'
                && q('.comparison-after img').src.endsWith('/silk-assets/logo.png')
                && !q('main').textContent.includes('**');
            """)
        view.resultOnly = true
        try await check(view, """
            return document.querySelector('main').classList.contains('result-only')
                && getComputedStyle(document.querySelector('.comparison-cell.comparison-before')).display === 'none'
                && document.querySelector('.comparison-after li').textContent.includes('28 项');
            """)
    }

    @Test func diskVersionsRenderAsTablesAndCanSwitchToSource() async throws {
        _ = NSApplication.shared
        let before = "| 任务 | 状态 |\n|---|---|\n| 交付 | 准备中 |"
        let sheet = DiffSheet(fileName: "进度.md", disk: before, mine: before.replacingOccurrences(of: "准备中", with: "完成"),
                              base: .temporaryDirectory) { _ in }
        _ = sheet.view
        sheet.view.layoutSubtreeIfNeeded()
        try await ready(sheet.comparison)
        try await check(sheet.comparison, """
            return document.querySelectorAll('.comparison-change table').length === 2
                && document.querySelector('.comparison-before td:last-child').textContent === '准备中'
                && document.querySelector('.comparison-after td:last-child').textContent === '完成';
            """)
        sheet.display.selectedSegment = 1
        _ = sheet.display.sendAction(sheet.display.action, to: sheet.display.target)
        #expect(sheet.comparison.isHidden)
        #expect(sheet.textView.string.contains("| 交付 | 完成 |"))
    }

    @Test func missingDiskVersionShowsOnlyCurrentDocument() async throws {
        _ = NSApplication.shared
        let sheet = DiffSheet(fileName: "日志.md", disk: nil, mine: "# 日志\n\n**保留我的内容**",
                              base: .temporaryDirectory) { _ in }
        _ = sheet.view
        sheet.view.layoutSubtreeIfNeeded()
        try await ready(sheet.comparison)
        try await check(sheet.comparison, """
            return document.querySelector('main').classList.contains('result-only')
                && document.querySelector('.comparison-after strong').textContent === '保留我的内容'
                && getComputedStyle(document.querySelector('.comparison-header')).display === 'none';
            """)
    }
}
