import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct AIRewriteTests {
    private func controller(in dir: TempDir) -> DocumentViewController {
        _ = NSApplication.shared
        let store = ConfigStore(root: dir.url)
        dir.write("config.toml", "mode = 'source'")
        store.reload()
        let doc = DocumentViewController(store: store)
        _ = doc.view
        return doc
    }

    private func editor(in view: NSView) -> MarkdownTextView? {
        if let editor = view as? EditorView { return editor.textView }
        for child in view.subviews {
            if let match = editor(in: child) { return match }
        }
        return nil
    }

    @Test func selectionReplacementPreservesSurroundingsAndUndoesInOneStep() throws {
        let dir = TempDir()
        let doc = controller(in: dir)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 700, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = doc.view
        defer { window.contentView = nil }
        let original = "🌿 前文\n选中部分\n后文"
        doc.open(dir.write("a.md", original))
        let view = try #require(editor(in: doc.view))
        view.setSelectedRange((original as NSString).range(of: "选中部分"))
        let target = try #require(doc.beginRewrite())
        #expect(target.selection)
        #expect(target.original == "选中部分")
        #expect(doc.applyRewrite("新内容🐦", to: target, truncated: false))
        doc.endRewrite()
        #expect(doc.text == "🌿 前文\n新内容🐦\n后文")
        #expect(doc.selectedText == "新内容🐦")
        #expect(doc.isDirty)
        let undo = try #require(view.undoManager)
        #expect(undo.undoActionName == "AI 改写")
        undo.undo()
        #expect(doc.text == original)
    }

    @Test func scopeChangeInvalidatesPreviousResultAndRejectsTruncation() throws {
        let dir = TempDir()
        let doc = controller(in: dir)
        doc.open(dir.write("a.md", "前中后"))
        let view = try #require(editor(in: doc.view))
        view.setSelectedRange(NSRange(location: 1, length: 1))
        let selected = try #require(doc.beginRewrite())
        defer { doc.endRewrite() }
        let full = try #require(doc.rewriteTarget(selection: false))
        #expect(selected.original == "中")
        #expect(!full.selection)
        #expect(full.original == "前中后")
        #expect(!doc.applyRewrite("过期", to: selected, truncated: false))
        #expect(!doc.applyRewrite("截断", to: full, truncated: true))
        #expect(doc.text == "前中后")
        #expect(!doc.isDirty)
        #expect(doc.applyRewrite("完成", to: full, truncated: false))
        #expect(view.selectedRange() == NSRange(location: 0, length: 0))
        #expect(doc.text == "完成")
    }

    @Test func readModeIgnoresHiddenEditorSelectionAndPreservesHeader() throws {
        let dir = TempDir()
        let doc = controller(in: dir)
        let header = "---\ntitle: 测试\n---\n"
        doc.open(dir.write("a.md", header + "原文\n"))
        let view = try #require(editor(in: doc.view))
        view.setSelectedRange(NSRange(location: 1, length: 2))
        doc.setMode(.read, remember: false)
        let target = try #require(doc.beginRewrite())
        defer { doc.endRewrite() }
        #expect(!target.selection)
        #expect(doc.rewriteTarget(selection: true) == nil)
        let prompt = AIPrompt(original: target.original, selection: target.selection)
        #expect(prompt.body == "原文\n")
        #expect(doc.applyRewrite(prompt.cleaned("结果"), to: target, truncated: false))
        #expect(doc.text == header + "结果\n")
        #expect(doc.mode == .read)
        #expect(doc.isDirty)
    }

    @Test func previewMenuPreservesWebKitItemsAndTargetsTheCurrentDocument() throws {
        func preview(in view: NSView) -> PreviewWebView? {
            if let web = view as? PreviewWebView { return web }
            for child in view.subviews {
                if let match = preview(in: child) { return match }
            }
            return nil
        }
        let dir = TempDir()
        let doc = controller(in: dir)
        doc.open(dir.write("a.md", "正文"))
        doc.onPreviewRewrite = { _, _ in }
        let web = try #require(preview(in: doc.view))
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        for mode in [ViewMode.read, .split] {
            doc.setMode(mode, remember: false)
            let menu = NSMenu()
            let copy = menu.addItem(withTitle: "拷贝", action: nil, keyEquivalent: "")
            web.willOpenMenu(menu, with: event)
            #expect(menu.items.first?.title == "编辑")
            #expect(menu.items.first?.target === doc)
            #expect(menu.items.last === copy)
            let ai = try #require(menu.item(withTitle: "AI 改写")?.submenu)
            #expect(ai.item(withTitle: "整理与改写…")?.target === doc)
            let quick = try #require(ai.item(withTitle: "润色"))
            #expect(quick.target === doc)
            #expect(quick.representedObject as? String == "润色")
        }
        doc.beginComparing()
        let blocked = NSMenu()
        web.willOpenMenu(blocked, with: event)
        #expect(blocked.items.isEmpty)
        doc.finishComparing(.close)
    }

    @Test func previewSelectionSupportsScopeSwitchingAndReplacementInReadMode() throws {
        let dir = TempDir()
        let doc = controller(in: dir)
        let original = "🌱 前文 **选中** 后文"
        doc.open(dir.write("a.md", original))
        doc.setMode(.read, remember: false)
        let range = (original as NSString).range(of: "选中")
        let context = try #require(PreviewContext([
            "line": 0, "selected": true, "location": range.location, "length": range.length,
        ], source: original))
        let target = try #require(doc.beginRewrite(previewContext: context))
        defer { doc.endRewrite() }
        #expect(target.original == "选中")
        #expect(doc.rewriteTarget(selection: false)?.original == original)
        #expect(doc.rewriteSelectionText == "选中")
        let back = try #require(doc.rewriteTarget(selection: true))
        #expect(!doc.applyRewrite("过期", to: target, truncated: false))
        #expect(doc.applyRewrite("改写", to: back, truncated: false))
        #expect(doc.text == "🌱 前文 **改写** 后文")
        #expect(doc.mode == .read)
    }

    @Test func unresolvedPreviewSelectionNeverSendsTheWholeDocument() throws {
        let dir = TempDir()
        let doc = controller(in: dir)
        let original = "🌱 正文"
        doc.open(dir.write("a.md", original))
        doc.setMode(.split, remember: false)
        let view = try #require(editor(in: doc.view))
        view.setSelectedRange((original as NSString).range(of: "正文"))
        for info: [String: Any] in [
            ["line": 0, "selected": true],
            ["line": 0, "selected": true, "location": 1, "length": 1],
            ["line": 0, "selected": true, "location": Int.max, "length": 2],
        ] {
            let context = try #require(PreviewContext(info, source: original))
            #expect(doc.beginRewrite(previewContext: context) == nil)
            #expect(!doc.isRewriting)
        }
        let context = try #require(PreviewContext(["line": 0, "selected": false], source: original))
        let target = try #require(doc.beginRewrite(previewContext: context))
        defer { doc.endRewrite() }
        #expect(!target.selection)
        #expect(target.original == original)
        #expect(doc.rewriteTarget(selection: true) == nil)
    }

    @Test(arguments: ["新内容", "短", "原内容与追加文字"])
    func refusesToOverwriteReloadedDocument(updated: String) throws {
        let dir = TempDir()
        let doc = controller(in: dir)
        let file = dir.write("a.md", "原内容")
        doc.open(file)
        let target = try #require(doc.beginRewrite())
        defer { doc.endRewrite() }
        dir.write("a.md", updated)
        doc.filesDidChange([file.path])
        #expect(doc.text == updated)
        #expect(!doc.applyRewrite("不应写入", to: target, truncated: false))
        #expect(doc.text == updated)
        #expect(!doc.isDirty)
    }

    @Test func rejectsChangedAndOutOfBoundsSelection() throws {
        let dir = TempDir()
        let doc = controller(in: dir)
        let file = dir.write("a.md", "甲乙丙丁")
        doc.open(file)
        let view = try #require(editor(in: doc.view))
        view.setSelectedRange(NSRange(location: 2, length: 2))
        let target = try #require(doc.beginRewrite())
        defer { doc.endRewrite() }
        for changed in ["甲乙戊己", "甲"] {
            dir.write("a.md", changed)
            doc.filesDidChange([file.path])
            #expect(!doc.applyRewrite("错误", to: target, truncated: false))
            #expect(doc.text == changed)
        }
    }

    @Test func blocksSwitchingButAllowsAutosaveAndChecksPendingDiskEvents() throws {
        let dir = TempDir()
        let doc = controller(in: dir)
        let first = dir.write("a.md", "原文")
        let second = dir.write("b.md", "另一篇")
        doc.open(first)
        let view = try #require(editor(in: doc.view))
        view.insertText("补充", replacementRange: NSRange(location: 2, length: 0))
        #expect(doc.isDirty)
        let target = try #require(doc.beginRewrite())
        #expect(doc.isRewriting)
        #expect(doc.beginRewrite() == nil)
        var opened: Bool?
        doc.open(second) { opened = $0 }
        #expect(opened == false)
        #expect(doc.fileURL == first)
        doc.saveIfNeeded()
        #expect(dir.read("a.md") == "原文补充")
        dir.write("a.md", "磁盘修改")
        #expect(!doc.applyRewrite("错误", to: target, truncated: false))
        #expect(doc.text == "原文补充")
        doc.endRewrite()
        #expect(!doc.isRewriting)
        doc.open(second)
        #expect(doc.fileURL == second)
        #expect(!doc.applyRewrite("过期", to: target, truncated: false))
        #expect(doc.text == "另一篇")
    }

    @Test func unavailableWithoutContentOrWhileComparing() {
        let dir = TempDir()
        let doc = controller(in: dir)
        #expect(!doc.canRewrite)
        doc.open(dir.write("a.md", ""))
        #expect(doc.beginRewrite() == nil)
        doc.open(dir.write("b.md", "---\ntitle: 文件头\n---\n"))
        #expect(!doc.canRewrite)
        doc.open(dir.write("c.md", "正文"))
        doc.beginComparing()
        #expect(doc.beginRewrite() == nil)
        doc.finishComparing(.close)
        #expect(doc.canRewrite)
    }
}
