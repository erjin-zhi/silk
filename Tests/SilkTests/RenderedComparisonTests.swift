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

    @Test func rewriteShowsOnlyChangedPartsWithColorsAndClickableCounter() async throws {
        _ = NSApplication.shared
        let view = RenderedComparison(frame: NSRect(x: 0, y: 0, width: 660, height: 300))
        let paras = (1...12).map { "第 \($0) 段，原来的说法。" }, text = paras.joined(separator: "\n\n")
        let start = (text as NSString).range(of: "第 4 段"), end = (text as NSString).range(of: "第 9 段，原来的说法。")
        let range = NSRange(location: start.location, length: NSMaxRange(end) - start.location)
        let result = (text as NSString).substring(with: range).replacingOccurrences(of: "第 4 段，原来的说法。", with: "第 4 段，新的说法。")
            .replacingOccurrences(of: "第 9 段，原来的说法。", with: "第 9 段，换个讲法。")
        view.show(.rewrite(text, range: range, result: result, base: .temporaryDirectory))
        try await ready(view)
        try await check(view, """
            const rows = [...document.querySelectorAll('.comparison-row')], gaps = document.querySelectorAll('.comparison-gap');
            const count = document.querySelector('.comparison-count'), word = document.querySelector('.comparison-before .comparison-word');
            const ok = rows.length === 6 && gaps.length === 3 && !document.querySelector('main').textContent.includes('第 1 段')
                && count.textContent === '第 1 / 2 处变化' && document.querySelectorAll('.comparison-active').length === 1
                && getComputedStyle(word).textDecorationLine === 'line-through'
                && getComputedStyle(document.querySelector('.comparison-after .comparison-word')).backgroundColor !== 'rgba(0, 0, 0, 0)';
            count.click();
            const next = count.textContent === '第 2 / 2 处变化' && document.querySelector('.comparison-active').textContent.includes('第 9 段');
            gaps[0].querySelector('button').click();
            return ok && next && document.querySelectorAll('.comparison-gap').length === 2 && document.querySelector('main').textContent.includes('第 1 段');
            """)
    }

    @Test func resultViewShowsOriginalWhenHoveringChanges() async throws {
        _ = NSApplication.shared
        let view = RenderedComparison(frame: NSRect(x: 0, y: 0, width: 660, height: 360))
        let text = "开头。\n\n第一句不变。这里要删掉一些字，然后继续。\n\n这一段会整段删掉。\n\n结尾。"
        let range = (text as NSString).range(of: "第一句不变。这里要删掉一些字，然后继续。\n\n这一段会整段删掉。")
        view.resultOnly = true
        view.show(.rewrite(text, range: range, result: "第一句不变。这里，然后继续补充。", base: .temporaryDirectory))
        try await ready(view)
        try await check(view, """
            const main = document.querySelector('main'), peek = document.querySelector('.comparison-peek');
            const hover = (n) => n.dispatchEvent(new MouseEvent('mouseover', { bubbles: true }));
            const head = getComputedStyle(document.querySelector('.comparison-header')).display !== 'none'
                && document.querySelector('.comparison-count') !== null;
            const cut = document.querySelector('.comparison-after .comparison-cut'); hover(cut);
            const word = !peek.hidden && peek.querySelector('del').textContent.includes('要删掉一些字') && peek.textContent.includes('然后继续');
            const removed = document.querySelector('.comparison-removed'); hover(removed);
            const block = !peek.hidden && peek.textContent.includes('这一段会整段删掉') && getComputedStyle(removed).display !== 'none';
            main.dispatchEvent(new MouseEvent('mouseleave'));
            // 删除标记都挂在有字的段落里，不会自己占一行。
            const cuts = [...document.querySelectorAll('.comparison-after .comparison-cut')].every((c) => c.parentElement.textContent.trim().length > 0);
            return main.classList.contains('result-only') && head && word && block && peek.hidden && cuts;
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
