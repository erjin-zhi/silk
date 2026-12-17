import AppKit
import Testing
@testable import Silk

@MainActor
@Suite struct OpenDocumentsTests {
    @Test func 标签悬停显示完整文件名和所在目录() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let name = "项目阶段性验收报告（含修订记录）最终版 2.md"
        let a = env.dir.write("项目一/\(name)", "A"), b = env.dir.write("项目二/\(name)", "B")
        app.open(a.deletingLastPathComponent())
        let folder = try #require(app.windows.first)
        folder.openFile(a)
        app.open(b)

        for file in [a, b] {
            let window = try #require(app.windowDisplaying(file)?.window)
            let directory = (file.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            #expect(window.tab.toolTip == "\(name)\n\(directory)")
        }
    }

    @Test func 标签悬停显示侧栏的草稿名并跟随编号变化() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        app.newDraft(nil)
        app.newDraft(nil)
        let second = try #require(app.windows.last?.window)
        #expect(second.tab.toolTip == "未命名草稿 2")
        app.windows.first?.window?.close()
        #expect(second.tab.toolTip == "未命名草稿")
    }

    @Test func 同目录逐个打开后可来回切换_保留各自的模式和选区() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("notes/a.md", "第一份"), b = env.dir.write("notes/b.md", "第二份")
        app.open(a)
        let first = try #require(app.windows.first)
        first.docView.setMode(.source, remember: false)
        first.docView.reveal(line: 0, range: NSRange(location: 0, length: 2))

        app.open(b)
        let second = try #require(app.windows.last)
        second.docView.setMode(.split, remember: false)
        app.open(a)
        app.open(b, fragment: "第二份")

        #expect(app.windows.map { $0.docView.fileURL } == [a, b])
        #expect(app.windows.first === first)
        #expect(app.windows.last === second)
        #expect(first.workspace === second.workspace)
        #expect(first.docView.mode == .source)
        #expect(first.docView.selectedText == "第一")
        #expect(second.docView.mode == .split)
        #expect(second.docView.lastFragment == "第二份")
    }

    @Test func 访达多选保留同目录文件和跨目录同名文件_只关闭指定的一份() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("one/README.md", "A"), b = env.dir.write("one/b.md", "B")
        let c = env.dir.write("two/README.md", "C")
        app.application(NSApplication.shared, open: [a, b, c])
        #expect(app.windows.map { $0.docView.fileURL } == [a, b, c])
        let first = try #require(app.windows.first)
        first.window?.close()
        #expect(app.windows.map { $0.docView.fileURL } == [b, c])
        #expect(app.windows.last?.docView.text == "C")
        #expect(app.recentItems.makeMenu().items.contains { ($0.representedObject as? URL) == a })
    }

    @Test func 从文件树连续打开深层文件_保留原工作区并复用已打开的文档() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("notes/sub/a.md", "A"), b = env.dir.write("notes/sub/b.md", "B")
        let root = env.dir.url.appending(path: "notes")
        app.open(root)
        let folder = try #require(app.windows.first)
        folder.openFile(a)
        folder.openFile(b)
        let second = try #require(app.windows.last)
        second.openFile(a, fragment: "A")
        app.open(root)

        #expect(app.windows.map { $0.docView.fileURL } == [a, b])
        #expect(app.windows.allSatisfy { $0.workspace.root.path == root.path })
        #expect(folder.docView.lastFragment == "A")
        #expect(second.docView.fileURL == b)
    }

    @Test func 先单开深层文件再打开上级目录_复用原文件并接入目录树() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("notes/docs/a.md", "A"), b = env.dir.write("notes/docs/b.md", "B")
        app.open(a)
        app.open(b)
        let first = try #require(app.windows.first)
        let root = env.dir.url.appending(path: "notes")
        app.open(root)
        #expect(app.windows.map { $0.docView.fileURL } == [a, b])
        #expect(app.windows.first === first)
        #expect(first.workspace.root.path == root.path)
        #expect(first.workspace.showsFolder)
        #expect(app.windows.last?.workspace === first.workspace)
    }

    @Test func 读取失败或比较期间打开其他文件_保留已有标签和历史() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("notes/a.md", "A"), b = env.dir.write("notes/b.md", "B")
        let unreadable = env.dir.write("notes/denied.md", "C")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        app.open(a.deletingLastPathComponent())
        let first = try #require(app.windows.first)
        first.openFile(a)
        first.openFile(b)
        first.openFile(unreadable)
        #expect(app.windows.map { $0.docView.fileURL } == [a, b])
        first.docView.beginComparing()
        first.openFile(b, fragment: "禁止跳转")
        #expect(app.windows.last?.docView.lastFragment == nil)
        #expect(!app.recentItems.makeMenu().items.contains { ($0.representedObject as? URL) == unreadable })
        first.docView.finishComparing(.close)
    }

    @Test func 软链接与原文件共用编辑器_最近打开保留最新路径() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let file = env.dir.write("notes/plan.md", "正文"), alias = env.dir.url.appending(path: "link.md")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        app.open(alias)
        app.open(file)
        #expect(app.windows.count == 1)
        #expect(app.recentItems.makeMenu().items.compactMap { $0.representedObject as? URL } == [file])
    }

    @Test func 文件夹搜索跳转到已打开文档_只选中目标文档的匹配内容() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("notes/a.md", "保留这段选区"), b = env.dir.write("notes/b.md", "找到关键词")
        app.open(a)
        app.open(b)
        let first = try #require(app.windows.first), second = try #require(app.windows.last)
        first.docView.setMode(.source, remember: false)
        second.docView.setMode(.source, remember: false)
        first.docView.reveal(line: 0, range: NSRange(location: 0, length: 2))
        let match = try #require(FolderSearch.search("关键词", in: [b]).matches.first)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        first.openSearchResult(match, query: "关键词", board: board)

        #expect(board.string(forType: .string) == "关键词")
        #expect(app.windows.map { $0.docView.fileURL } == [a, b])
        #expect(first.docView.selectedText == "保留")
        #expect(second.docView.selectedText == "关键词")
    }

    @Test func 退出恢复同目录的多份文档和草稿_不恢复已关闭文件也不重复打开() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        let draft = try env.drafts.create()
        try "未完成的草稿".write(to: draft, atomically: true, encoding: .utf8)
        app.restoreLastSession()
        let a = env.dir.write("notes/a.md", "A"), b = env.dir.write("notes/b.md", "B")
        let c = env.dir.write("notes/c.md", "C")
        app.open(a)
        app.open(b)
        app.open(c)
        app.windows.first { $0.docView.fileURL == b }?.window?.close()
        #expect(app.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        app.windows.forEach { $0.window?.close() }

        let restored = env.app()
        defer { restored.windows.forEach { $0.window?.close() } }
        restored.restoreLastSession()
        let expected = [draft, a, c].map { $0.resolvingSymlinksInPath() }
        #expect(restored.windows.map { $0.docView.fileURL?.resolvingSymlinksInPath() } == expected)
        #expect(restored.windows.first?.isDraft == true)
        #expect(restored.windows.first?.docView.text == "未完成的草稿")
        restored.open(a)
        restored.open(c)
        #expect(restored.windows.map { $0.docView.fileURL?.resolvingSymlinksInPath() } == expected)
    }
}

@MainActor
@Suite struct OpenDocumentsSidebarTests {
    private func lists(_ controller: WorkspaceWindowController) throws -> (NSTableView, NSOutlineView) {
        controller.window?.layoutIfNeeded()
        let sidebar = try #require(controller.contentViewController?.children.first as? SidebarViewController)
        let tables = sidebar.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }
        return (try #require(tables.first { $0.identifier?.rawValue == "openDocuments" }),
                try #require(tables.compactMap { $0 as? NSOutlineView }.first))
    }

    private func cell(_ table: NSTableView, row: Int) throws -> NSTableCellView {
        try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)
    }

    private func closeButton(_ table: NSTableView, row: Int) throws -> NSButton {
        let view = try cell(table, row: row)
        return try #require(view.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "closeDocument" })
    }

    @Test func 隐藏文件夹树时已打开列表填满侧栏_底部按钮保持自然高度() throws {
        let sidebar = SidebarViewController()
        let view = sidebar.view
        let create = try #require(view.subviews.compactMap { $0 as? NSButton }.first { $0.title == "新建" })
        let recent = try #require(view.subviews.compactMap { $0 as? NSGlassEffectView }.first { $0.contentView is NSPopUpButton })
        let lists = view.subviews.compactMap { $0 as? NSScrollView }
        let files = try #require(lists.first { $0.documentView?.identifier?.rawValue == "openDocuments" })
        let folder = try #require(lists.first { $0.documentView is NSOutlineView })
        let items = (0..<4).map { _ in NSObject() }
        let documents = items.enumerated().map { index, item in
            SidebarViewController.OpenDocument(id: ObjectIdentifier(item), title: "文档\(index)", url: nil, isDraft: index < 2)
        }
        for size in [NSSize(width: 420, height: 1050), NSSize(width: 180, height: 360)] {
            view.setFrameSize(size)
            for showFolder in [false, true, false] {
                sidebar.setOpenDocuments(documents, current: documents.last?.id, showFolder: showFolder)
                view.layoutSubtreeIfNeeded()
                #expect(abs(create.frame.height - create.intrinsicContentSize.height) <= 1)
                #expect(abs(recent.frame.height - create.intrinsicContentSize.height) <= 1)
                if showFolder {
                    #expect(files.frame.height <= size.height * 0.4)
                    #expect(folder.frame.height > 0)
                } else {
                    #expect(files.frame.height > size.height / 2)
                    #expect(folder.frame.height == 0)
                }
            }
        }
    }

    @Test func 从侧栏切换会展开目标侧栏并高亮对应文件_关闭一份后两边同步() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("notes/计划.md", "A"), b = env.dir.write("notes/周报.md", "B")
        app.open(a)
        app.open(b)
        let first = try #require(app.windows.first), second = try #require(app.windows.last)
        #expect(first.isSidebarCollapsed)
        second.activate(expandSidebar: true)
        let (table, tree) = try lists(second)
        #expect(tree.enclosingScrollView?.isHidden == true)
        #expect(table.numberOfRows == 2)
        #expect(table.selectedRow == 1)
        #expect(try cell(table, row: 0).textField?.stringValue == "计划.md")
        #expect(try cell(table, row: 1).textField?.stringValue == "周报.md")
        table.selectRowIndexes([0], byExtendingSelection: false)
        let (other, _) = try lists(first)
        #expect(!first.isSidebarCollapsed)
        if let group = second.window?.tabGroup, group === first.window?.tabGroup {
            #expect(group.selectedWindow === first.window)
        }
        #expect(other.selectedRow == 0)
        #expect(table.selectedRow == 1)
        let close = try closeButton(other, row: 0)
        #expect(!close.isHidden)
        close.performClick(nil)
        #expect(app.windows.map { $0.docView.fileURL } == [b])
        #expect(table.numberOfRows == 1)
        #expect(table.selectedRow == 0)
        #expect(try cell(table, row: 0).textField?.stringValue == "周报.md")
    }

    @Test func 显式打开目录才展示树_同名文件和未打开文件可区分() async throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let a = env.dir.write("项目一/README.md", "A"), b = env.dir.write("项目二/README.md", "B")
        let c = env.dir.write("项目二/会议记录.md", "C")
        app.application(NSApplication.shared, open: [a, b])
        let second = try #require(app.windows.last)
        let (table, tree) = try lists(second)
        #expect(tree.enclosingScrollView?.isHidden == true)
        app.open(b.deletingLastPathComponent())
        for _ in 0..<100 where !second.workspace.hasScanned { try await Task.sleep(for: .milliseconds(20)) }
        second.window?.layoutIfNeeded()
        #expect(tree.enclosingScrollView?.isHidden == false)
        #expect(table.numberOfRows == 2 && tree.numberOfRows == 2)
        #expect(try cell(table, row: 0).toolTip == a.path)
        #expect(try cell(table, row: 1).toolTip == b.path)
        #expect(table.rect(ofRow: 0).height >= 40)
        let row = try #require((0..<tree.numberOfRows).first { (tree.item(atRow: $0) as? FileNode)?.url == c })
        tree.selectRowIndexes([row], byExtendingSelection: false)
        #expect(app.windows.map { $0.docView.fileURL } == [a, b, c])
        #expect(table.numberOfRows == 3)
        #expect((tree.item(atRow: tree.selectedRow) as? FileNode)?.url == b)
        let third = try #require(app.windows.last)
        #expect(!third.isSidebarCollapsed)
        let (thirdTable, thirdTree) = try lists(third)
        #expect(thirdTree.enclosingScrollView?.isHidden == false)
        #expect(thirdTable.selectedRow == 2)
        #expect((thirdTree.item(atRow: thirdTree.selectedRow) as? FileNode)?.url == c)
    }

    @Test func 取消关闭草稿后保留原行_另存后各侧栏只显示正式文件() throws {
        let env = DraftAndLaunchTests.Env(), app = env.app()
        defer { app.windows.forEach { $0.window?.close() } }
        let file = try env.drafts.create()
        try "草稿内容".write(to: file, atomically: true, encoding: .utf8)
        app.restoreLastSession()
        let draft = try #require(app.windows.first)
        let a = env.dir.write("notes/之前的文件.md", "A")
        let b = a.deletingLastPathComponent().appending(path: "保存结果.md")
        app.open(a)
        let other = try #require(app.windows.last)
        other.activate(expandSidebar: true)
        let (table, _) = try lists(other)
        #expect(try cell(table, row: 0).textField?.stringValue == "未命名草稿")
        draft.promptForDraft = { callback in callback(.cancel) }
        let window = try #require(draft.window)
        #expect(!draft.windowShouldClose(window))
        #expect(table.numberOfRows == 2 && app.windows.first === draft)
        draft.chooseSaveLocation = { _, callback in callback(b) }
        draft.saveDraftAs()
        #expect(app.windows.map { $0.docView.fileURL } == [a, b])
        let saved = try #require(app.windows.last)
        #expect(saved.docView.text == "草稿内容")
        let (savedTable, _) = try lists(saved)
        for list in [table, savedTable] {
            #expect(list.numberOfRows == 2)
            #expect(try cell(list, row: 0).textField?.stringValue == "之前的文件.md")
            #expect(try cell(list, row: 1).textField?.stringValue == "保存结果.md")
        }
    }
}
