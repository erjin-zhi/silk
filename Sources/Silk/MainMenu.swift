import AppKit

@MainActor
enum MainMenu {
    private enum Entry { case i(String, Selector?, String = "", NSEvent.ModifierFlags = .command, Int = 0, id: String), sep, sub(NSMenu) }
    private typealias A = AppDelegate; private typealias W = WorkspaceWindowController; private typealias T = MarkdownTextView

    static func make(recentMenu: NSMenu) -> NSMenu {
        let main = NSMenu(), services = NSMenu(title: "服务"); NSApp.servicesMenu = services
        let act = #selector(NSResponder.performTextFinderAction(_:))
        let app = build("Silk", [
            .i("关于 Silk", #selector(A.showAbout(_:)), id: "about"), .i("检查更新…", #selector(A.checkForUpdates(_:)), id: "check-updates"), .sep,
            .i("打开配置文件", #selector(A.openConfig(_:)), ",", id: "open-config"), .i("重新载入配置", #selector(A.reloadConfig(_:)), "<", id: "reload-config"),
            .i("查看默认配置", #selector(A.viewDefaults(_:)), id: "view-defaults"), .i("配置问题…", #selector(A.configIssues(_:)), id: "config-issues"), .sep,
            .i("设为默认 Markdown 打开方式", #selector(A.makeDefaultMarkdownApp(_:)), id: "set-default-app"), .sep, .sub(services), .sep,
            .i("隐藏 Silk", #selector(NSApplication.hide(_:)), "h", id: "hide"), .i("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], id: "hide-others"),
            .i("全部显示", #selector(NSApplication.unhideAllApplications(_:)), id: "show-all"), .sep, .i("退出 Silk", #selector(NSApplication.terminate(_:)), "q", id: "quit"),
        ]); app.item(withTitle: "配置问题…")?.isHidden = true
        let file = build("文件", [
            .i("新建草稿", #selector(A.newDraft(_:)), "n", id: "new-draft"), .i("打开…", #selector(A.openDocument(_:)), "o", id: "open"), .sub(recentMenu),
            .i("快速打开…", #selector(W.quickOpen(_:)), "o", [.command, .shift], id: "quick-open"), .sep,
            .i("存储", #selector(W.saveDocument(_:)), "s", id: "save"), .i("与磁盘版本比较…", #selector(W.compareWithDisk(_:)), id: "compare-with-disk"),
            .i("在 Finder 中显示", #selector(W.revealInFinder(_:)), "r", [.command, .option], id: "reveal-in-finder"), .sep,
            .i("关闭窗口", #selector(NSWindow.performClose(_:)), "w", id: "close-window"), .sep,
            .sub(build("导出", [.i("PDF…", #selector(W.exportPDF(_:)), "e", [.command, .shift], id: "export-pdf"), .i("图片…", #selector(W.exportImage(_:)), "e", [.command, .option], id: "export-image"), .i("Word…", #selector(W.exportWord(_:)), "e", [.command, .control, .option], id: "export-word"), .i("HTML…", #selector(W.exportHTML(_:)), id: "export-html")])),
            .i("打印…", #selector(W.printDocument(_:)), "p", id: "print"),
        ])
        let edit = build("编辑", [
            .i("撤销", Selector(("undo:")), "z", id: "undo"), .i("重做", Selector(("redo:")), "z", [.command, .shift], id: "redo"), .sep,
            .i("剪切", #selector(NSText.cut(_:)), "x", id: "cut"), .i("拷贝", #selector(NSText.copy(_:)), "c", id: "copy"),
            .i("粘贴", #selector(NSText.paste(_:)), "v", id: "paste"), .i("粘贴并匹配样式", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift], id: "paste-plain"),
            .i("全选", #selector(NSText.selectAll(_:)), "a", id: "select-all"), .sep,
            .sub(build("查找", [
                .i("查找…", act, "f", .command, NSTextFinder.Action.showFindInterface.rawValue, id: "find"),
                .i("查找并替换…", act, "f", [.command, .option], NSTextFinder.Action.showReplaceInterface.rawValue, id: "replace"),
                .i("查找下一个", act, "g", .command, NSTextFinder.Action.nextMatch.rawValue, id: "find-next"),
                .i("查找上一个", act, "g", [.command, .shift], NSTextFinder.Action.previousMatch.rawValue, id: "find-previous"),
                .i("用所选内容查找", act, "e", .command, NSTextFinder.Action.setSearchString.rawValue, id: "find-selection"), .sep,
                .i("在文件夹中搜索…", #selector(W.findInFolder(_:)), "f", [.command, .shift], id: "find-in-folder"),
            ])),
        ])
        let ai = build("AI", [.i("AI 改写…", #selector(W.aiRewrite(_:)), "a", [.control, .command], id: "ai-rewrite"), .sep, .i("打开配置文件", #selector(A.openConfig(_:)), ",", id: "open-config")])
        let view = build("显示", [
            .i("阅读", #selector(W.showReadMode(_:)), "1", [.command, .control], id: "mode-read"), .i("对照", #selector(W.showSplitMode(_:)), "2", [.command, .control], id: "mode-split"),
            .i("源码", #selector(W.showSourceMode(_:)), "3", [.command, .control], id: "mode-source"), .sep,
            .i("显示侧栏", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control], id: "toggle-sidebar"), .sep,
            .i("放大", #selector(W.zoomIn(_:)), "+", id: "zoom-in"), .i("缩小", #selector(W.zoomOut(_:)), "_", id: "zoom-out"), .i("实际大小", #selector(W.zoomReset(_:)), ")", id: "zoom-reset"),
            .sub(build("编辑器字号", [.i("增大", #selector(W.editorFontBigger(_:)), "=", [.command, .option], id: "editor-font-bigger"), .i("减小", #selector(W.editorFontSmaller(_:)), "-", [.command, .option], id: "editor-font-smaller"), .i("恢复默认", #selector(W.editorFontReset(_:)), id: "editor-font-reset")])),
            .sep, .i("进入全屏幕", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], id: "toggle-full-screen"),
        ])
        let win = build("窗口", [
            .i("最小化", #selector(NSWindow.performMiniaturize(_:)), "m", id: "minimize"), .i("缩放", #selector(NSWindow.performZoom(_:)), id: "zoom-window"),
            .sep, .i("前置全部窗口", #selector(NSApplication.arrangeInFront(_:)), id: "bring-all-to-front"),
        ])
        for m in [app, file, edit, formatMenu(), ai, view, win] { main.addItem(subItem(m)) }
        return main
    }

    static func aiRewriteItem() -> NSMenuItem {
        item("AI 改写…", #selector(W.aiRewrite(_:)), "a", [.control, .command], id: "ai-rewrite")
    }

    static func formatMenu() -> NSMenu {
        build("格式", (1...6).map { .i("标题 \($0)", #selector(T.formatHeading(_:)), "\($0)", .command, $0, id: "heading-\($0)") } + [
            .i("正文", #selector(T.formatHeading(_:)), "0", id: "paragraph"), .i("提升标题级别", #selector(T.formatPromoteHeading(_:)), "=", id: "promote-heading"),
            .i("降低标题级别", #selector(T.formatDemoteHeading(_:)), "-", id: "demote-heading"), .sep,
            .i("粗体", #selector(T.formatBold(_:)), "b", id: "bold"), .i("斜体", #selector(T.formatItalic(_:)), "i", id: "italic"),
            .i("下划线", #selector(T.formatUnderline(_:)), "u", id: "underline"), .i("删除线", #selector(T.formatStrikethrough(_:)), "~", .control, id: "strikethrough"),
            .i("行内代码", #selector(T.formatInlineCode(_:)), "`", .control, id: "inline-code"), .i("链接", #selector(T.formatLink(_:)), "k", id: "link"),
            .i("图片", #selector(T.formatImage(_:)), "i", [.command, .control], id: "image"), .sep,
            .i("引用", #selector(T.formatQuote(_:)), "q", [.command, .option], id: "quote"), .i("有序列表", #selector(T.formatOrderedList(_:)), "o", [.command, .option], id: "ordered-list"),
            .i("无序列表", #selector(T.formatBulletList(_:)), "u", [.command, .option], id: "bullet-list"), .i("任务列表", #selector(T.formatTaskList(_:)), "x", [.command, .option], id: "task-list"),
            .i("代码块", #selector(T.formatCodeBlock(_:)), "c", [.command, .option], id: "code-block"), .i("表格", #selector(T.formatTable(_:)), "t", [.command, .option], id: "table"),
            .i("分隔线", #selector(T.formatHorizontalRule(_:)), id: "horizontal-rule"),
        ])
    }

    private static func subItem(_ menu: NSMenu) -> NSMenuItem { let i = NSMenuItem(title: menu.title, action: nil, keyEquivalent: ""); i.submenu = menu; return i }
    private static func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0, id: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key); i.keyEquivalentModifierMask = mods; i.tag = tag; i.identifier = .init(id); return i
    }
    private static func build(_ title: String, _ entries: [Entry]) -> NSMenu {
        let m = NSMenu(title: title)
        for e in entries {
            switch e {
            case .sep: m.addItem(.separator())
            case .sub(let s): m.addItem(subItem(s))
            case .i(let t, let a, let k, let mod, let tag, let id): m.addItem(item(t, a, k, mod, tag: tag, id: id))
            }
        }
        return m
    }
}
