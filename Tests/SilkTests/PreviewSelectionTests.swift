import AppKit
import Testing
import WebKit
@testable import Silk

@MainActor
@Suite(.serialized) struct PreviewSelectionTests {
    private func load(_ source: String) async throws -> PreviewController {
        _ = NSApplication.shared
        let preview = PreviewController()
        preview.webView.frame = NSRect(x: 0, y: 0, width: 680, height: 480)
        preview.setDocument(source, base: FileManager.default.temporaryDirectory)
        for _ in 0..<400 where !preview.ready { try await Task.sleep(for: .milliseconds(20)) }
        try #require(preview.ready)
        return preview
    }

    private func rightClick(_ preview: PreviewController, source: String, selector: String, select: String = "") async throws -> PreviewContext {
        let script = """
        const target = document.querySelector(selector);
        const selection = window.getSelection();
        selection.removeAllRanges();
        \(select)
        target.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, button: 2 }));
        selection.removeAllRanges();
        """
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            preview.webView.callAsyncJavaScript(script, arguments: ["selector": selector], in: nil, in: .page) { result in
                continuation.resume(with: result.map { _ in () })
            }
        }
        let result = await context(preview, source: source)
        return try #require(result)
    }

    private func context(_ preview: PreviewController, source: String) async -> PreviewContext? {
        await withCheckedContinuation { continuation in
            preview.contextTarget(source: source) { continuation.resume(returning: $0) }
        }
    }

    @Test func rightClickMapsRepeatedListItemsAndRejectsStaleContent() async throws {
        let source = "# 🌱\r\n\r\n- 相同\r\n- 相同\r\n"
        let preview = try await load(source)
        let whole = try await rightClick(preview, source: source, selector: "li:last-child")
        #expect(whole.line == 3)
        #expect(!whole.selected && whole.range == nil)

        let item = try await rightClick(preview, source: source, selector: "li:last-child", select: "selection.selectAllChildren(target);")
        #expect(item.selected)
        #expect(item.range == (source as NSString).range(of: "相同", options: .backwards))
        #expect(await context(preview, source: source + "新内容") == nil)
        preview.setDocument(source, base: FileManager.default.temporaryDirectory)
        #expect(await context(preview, source: source) == nil)
    }

    @Test func selectionPreservesInlineDelimitersAndCannotIncludeHiddenText() async throws {
        let source = "相同 **相同** 结束\n\n前文<!-- 隐藏 -->后文"
        let preview = try await load(source)
        let word = try await rightClick(preview, source: source, selector: "strong", select: "selection.selectAllChildren(target);")
        #expect(word.range == (source as NSString).range(of: "相同", options: .backwards))
        let across = try await rightClick(preview, source: source, selector: "strong", select: """
        selection.setBaseAndExtent(target.firstChild, 0, target.nextSibling, 3);
        """)
        #expect(across.range == (source as NSString).range(of: "**相同** 结束"))
        let partial = try await rightClick(preview, source: source, selector: "strong", select: """
        selection.setBaseAndExtent(target.firstChild, 1, target.nextSibling, 3);
        """)
        #expect(partial.selected && partial.range == nil)
        let hidden = try await rightClick(preview, source: source, selector: ".blk:last-child p", select: "selection.selectAllChildren(target);")
        #expect(hidden.selected && hidden.range == nil)
    }

    @Test func ignoresWebKitAutomaticWordSelectionButKeepsExplicitSelection() async throws {
        let source = "需要保留的选区"
        let preview = try await load(source)
        for button in [0, 2] {
            let press = """
            target.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, button: \(button), ctrlKey: \(button == 0) }));
            """
            let automatic = try await rightClick(preview, source: source, selector: "p", select: """
            \(press)
            selection.setBaseAndExtent(target.firstChild, 2, target.firstChild, 4);
            """)
            #expect(!automatic.selected && automatic.range == nil)
            let explicit = try await rightClick(preview, source: source, selector: "p", select: """
            selection.setBaseAndExtent(target.firstChild, 4, target.firstChild, 2);
            \(press)
            selection.removeAllRanges();
            """)
            #expect(explicit.selected && explicit.range == NSRange(location: 2, length: 2))
        }
    }
}
