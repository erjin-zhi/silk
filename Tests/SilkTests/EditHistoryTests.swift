import AppKit
import Testing
@testable import Silk

@MainActor
@Suite(.serialized) struct EditHistoryTests {
    private func editor(_ window: WorkspaceWindowController) throws -> MarkdownTextView {
        func find(_ view: NSView) -> EditorView? {
            if let editor = view as? EditorView { return editor }
            for child in view.subviews { if let editor = find(child) { return editor } }
            return nil
        }
        return try #require(find(window.docView.view)).textView
    }

    private func replace(_ window: WorkspaceWindowController, with text: String) throws {
        let view = try editor(window)
        view.insertText(text, replacementRange: NSRange(location: 0, length: view.string.utf16.count))
        try #require(window.docView.text == text)
    }

    private func menu(_ window: WorkspaceWindowController) throws -> NSMenu {
        let item = window.window?.toolbar?.items.first { $0.itemIdentifier.rawValue == "editHistory" }
        let menu = try #require(item as? NSMenuToolbarItem).menu
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu
    }

    private func preview(_ window: WorkspaceWindowController) throws -> DiffSheet {
        let m = try menu(window)
        let index = try #require(m.items.firstIndex { $0.representedObject is EditHistory.Version })
        m.performActionForItem(at: index)
        return try #require(window.contentViewController?.presentedViewControllers?.first as? DiffSheet)
    }

    private func click(_ title: String, in sheet: DiffSheet) throws {
        let buttons = sheet.view.subviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
        try #require(buttons.first { $0.title == title }).performClick(nil)
    }

    private func versions(_ window: WorkspaceWindowController) throws -> [String] {
        let history = try #require(window.docView.history)
        return try menu(window).items.compactMap { $0.representedObject as? EditHistory.Version }.map(history.read)
    }

    @Test func 未保存也能从时钟对比和取消_不会触发自动保存或切换文件() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        let a = env.dir.write("docs/a.md", "原文"), b = env.dir.write("docs/b.md", "其他")
        app.open(a)
        let window = try #require(app.windows.first)
        defer { window.window?.close() }
        #expect(try versions(window).isEmpty)
        #expect(window.docView.history?.hasVersions == false)
        window.docView.setMode(.source, remember: false)
        try replace(window, with: "尚未保存")
        let sheet = try preview(window)
        #expect(sheet.comparison.content?.before == "原文")
        #expect(sheet.comparison.content?.after == "尚未保存")
        window.saveIfNeeded()
        app.open(b)
        #expect(window.docView.fileURL == a)
        try click("取消", in: sheet)
        #expect(!window.docView.isComparing)
        #expect(window.docView.isDirty && window.docView.text == "尚未保存")
        #expect(env.dir.read("docs/a.md") == "原文")
    }

    @Test func 阅读模式预览后恢复可撤销_当前稿可再次找回_跨窗口保留且不串文件() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        let file = env.dir.write("docs/a.md", "原文🌱"), other = env.dir.write("docs/b.md", "其他")
        app.open(file)
        let first = try #require(app.windows.first)
        first.docView.setMode(.source, remember: false)
        try replace(first, with: "第二稿")
        first.saveIfNeeded()
        first.window?.close()
        app.open(file)
        let window = try #require(app.windows.first)
        defer { app.windows.forEach { $0.window?.close() } }
        #expect(window.docView.mode == .read)
        #expect(try versions(window) == ["原文🌱"])
        let sheet = try preview(window)
        try click("恢复此版本", in: sheet)
        #expect(window.docView.mode == .read)
        #expect(window.docView.text == "原文🌱")
        #expect(window.docView.isDirty && !window.docView.isComparing)
        #expect(env.dir.read("docs/a.md") == "第二稿")
        let undo = try #require(try editor(window).undoManager)
        #expect(undo.undoActionName == "恢复历史版本")
        undo.undo()
        #expect(window.docView.text == "第二稿")
        undo.redo()
        #expect(window.docView.text == "原文🌱")
        window.saveIfNeeded()
        #expect(env.dir.read("docs/a.md") == "原文🌱")
        #expect(try versions(window) == ["第二稿"])
        window.openFile(other)
        let second = try #require(app.windows.last)
        #expect(second.docView.fileURL == other)
        #expect(try versions(second).isEmpty)
        second.openFile(file)
        #expect(app.windows.count == 2)
        #expect(try versions(window) == ["第二稿"])
    }

    @Test func 对比期间外部改写或更换文档时拒绝回退() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        let file = env.dir.write("docs/a.md", "原文")
        app.open(file)
        let window = try #require(app.windows.first), doc = window.docView
        defer { window.window?.close() }
        doc.beginComparing()
        env.dir.write("docs/a.md", "外部修改")
        #expect(throws: (any Error).self) { try doc.finishHistoryPreview(restore: "旧稿", previewed: "原文") }
        #expect(!doc.isComparing && !doc.isDirty)
        #expect(doc.text == "原文")
        #expect(env.dir.read("docs/a.md") == "外部修改")
        doc.beginComparing()
        doc.showPlaceholder("无文件")
        #expect(throws: (any Error).self) { try doc.finishHistoryPreview(restore: "旧稿", previewed: "原文") }
        #expect(!doc.isComparing && doc.text.isEmpty)
    }

    @Test func 停笔记录和改写分开_冲突时放弃的本地内容也可找回() async throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        let file = env.dir.write("docs/a.md", "初稿")
        app.open(file)
        let window = try #require(app.windows.first), doc = window.docView
        defer { window.window?.close() }
        doc.setMode(.source, remember: false)
        try replace(window, with: "中间稿")
        try await Task.sleep(for: .milliseconds(2200))
        try replace(window, with: "改写前")
        let target = try #require(doc.beginRewrite())
        #expect(doc.applyRewrite("改写后", to: target, truncated: false))
        doc.endRewrite()
        #expect(try versions(window) == ["改写前", "中间稿", "初稿"])
        try replace(window, with: "刚刚输入")
        env.dir.write("docs/a.md", "外部")
        doc.promptForLeaving = { _, answer in answer(.discard) }
        doc.confirmLeaving { ok in #expect(ok) }
        #expect(doc.text == "外部")
        #expect(try versions(window) == ["刚刚输入", "改写后", "改写前", "中间稿", "初稿"])
    }

    @Test func 空白回退仍保留草稿_另存后历史跟随正式文件() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        app.newDraft(nil)
        let draft = try #require(app.windows.first), doc = draft.docView
        defer { app.windows.forEach { $0.window?.close() } }
        try replace(draft, with: "值得保留")
        draft.saveIfNeeded()
        doc.beginComparing()
        try doc.finishHistoryPreview(restore: "", previewed: "值得保留")
        draft.saveIfNeeded()
        #expect(!draft.draftIsEmpty)
        #expect(!DraftStore.isEmpty(try #require(doc.fileURL)))
        app.open(env.dir.write("other/test.md", "B"))
        #expect(app.windows.contains { $0 === draft })
        try replace(draft, with: "正式稿")
        let file = env.dir.url.appending(path: "新文档.md")
        draft.chooseSaveLocation = { _, done in done(file) }
        draft.saveDraftAs()
        let saved = try #require(app.windows.first { $0.docView.fileURL == file })
        #expect(try versions(saved).contains("值得保留"))
        #expect(env.drafts.all().isEmpty)
    }

    @Test func 只改变字符表示也能原样存回_外部改变则阻止写入() throws {
        let dir = TempDir(), first = "e\u{301}", second = "é"
        let file = dir.write("note.md", first)
        let session = try DocumentSession(url: file)
        #expect(session.save(second) == .saved)
        #expect(try Data(contentsOf: file) == Data(second.utf8))
        dir.write("note.md", first)
        #expect(session.save("修改") == .conflict(.modified(first)))
    }

    @Test func 真实路径共享历史_内容去重限量并可单独清空() throws {
        let dir = TempDir(), root = dir.url.appending(path: "history")
        let file = dir.write("notes/a.md", "0"), link = dir.url.appending(path: "link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let history = EditHistory(file: file, root: root, text: "0")
        for i in 1...35 { history.checkpoint(String(i), as: .saved) }
        history.checkpoint("35", as: .edit)
        let alias = EditHistory(file: link, root: root, text: "35")
        let entries = try alias.available()
        #expect(entries.count == 30)
        #expect(try entries.map(alias.read) == (5...34).reversed().map(String.init))
        alias.checkpoint("34", as: .edit)
        alias.checkpoint("35", as: .edit)
        #expect(try alias.available().map(alias.read).filter { $0 == "34" }.count == 1)
        let other = EditHistory(file: dir.write("elsewhere/a.md", "x"), root: root, text: "x")
        other.checkpoint("y", as: .edit)
        #expect(throws: (any Error).self) { _ = try other.read(entries[0]) }
        try history.clear()
        #expect(try alias.available().isEmpty)
        #expect(try other.available().map(other.read) == ["x"])
    }
}
