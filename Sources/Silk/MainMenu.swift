import AppKit

@MainActor
enum MainMenu {
    static func make(recentMenu: NSMenu) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu(recentMenu: recentMenu)))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(formatMenu()))
        let ai = NSMenu(title: "AI")
        ai.delegate = aiDelegate
        aiDelegate.menuNeedsUpdate(ai)
        main.addItem(submenu(ai))
        main.addItem(submenu(viewMenu()))
        main.addItem(submenu(windowMenu()))
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(
        _ title: String, _ action: Selector?, _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0, id: String
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        item.identifier = NSUserInterfaceItemIdentifier(id)
        return item
    }

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Silk")
        menu.addItem(item("关于 Silk", #selector(AppDelegate.showAbout(_:)), id: "about"))
        menu.addItem(item("检查更新…", #selector(AppDelegate.checkForUpdates(_:)), id: "check-updates"))
        menu.addItem(.separator())
        menu.addItem(item("打开配置文件", #selector(AppDelegate.openConfig(_:)), ",", id: "open-config"))
        menu.addItem(item("重新载入配置", #selector(AppDelegate.reloadConfig(_:)), "<", id: "reload-config"))
        menu.addItem(item("查看默认配置", #selector(AppDelegate.viewDefaults(_:)), id: "view-defaults"))
        let issues = item("配置问题…", #selector(AppDelegate.configIssues(_:)), id: "config-issues")
        issues.isHidden = true
        menu.addItem(issues)
        menu.addItem(.separator())
        menu.addItem(item("设为默认 Markdown 打开方式", #selector(AppDelegate.makeDefaultMarkdownApp(_:)), id: "set-default-app"))
        menu.addItem(.separator())
        let services = NSMenuItem(title: "服务", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "服务")
        NSApp.servicesMenu = services.submenu
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(item("隐藏 Silk", #selector(NSApplication.hide(_:)), "h", id: "hide"))
        menu.addItem(item("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], id: "hide-others"))
        menu.addItem(item("全部显示", #selector(NSApplication.unhideAllApplications(_:)), id: "show-all"))
        menu.addItem(.separator())
        menu.addItem(item("退出 Silk", #selector(NSApplication.terminate(_:)), "q", id: "quit"))
        return menu
    }

    private static func fileMenu(recentMenu: NSMenu) -> NSMenu {
        let menu = NSMenu(title: "文件")
        menu.addItem(item("新建草稿", #selector(AppDelegate.newDraft(_:)), "n", id: "new-draft"))
        menu.addItem(item("打开…", #selector(AppDelegate.openDocument(_:)), "o", id: "open"))
        menu.addItem(submenu(recentMenu))
        menu.addItem(item("快速打开…", #selector(WorkspaceWindowController.quickOpen(_:)), "o", [.command, .shift], id: "quick-open"))
        menu.addItem(.separator())
        menu.addItem(item("存储", #selector(WorkspaceWindowController.saveDocument(_:)), "s", id: "save"))
        menu.addItem(item("与磁盘版本比较…", #selector(WorkspaceWindowController.compareWithDisk(_:)), id: "compare-with-disk"))
        menu.addItem(item("在 Finder 中显示", #selector(WorkspaceWindowController.revealInFinder(_:)), "r", [.command, .option], id: "reveal-in-finder"))
        menu.addItem(.separator())
        menu.addItem(item("关闭窗口", #selector(NSWindow.performClose(_:)), "w", id: "close-window"))
        menu.addItem(.separator())
        let export = NSMenu(title: "导出")
        export.addItem(item("PDF…", #selector(WorkspaceWindowController.exportPDF(_:)), "e", [.command, .shift], id: "export-pdf"))
        export.addItem(item("图片…", #selector(WorkspaceWindowController.exportImage(_:)), "e", [.command, .option], id: "export-image"))
        export.addItem(item("HTML…", #selector(WorkspaceWindowController.exportHTML(_:)), id: "export-html"))
        let exportItem = NSMenuItem(title: "导出", action: nil, keyEquivalent: "")
        exportItem.submenu = export
        menu.addItem(exportItem)
        menu.addItem(item("打印…", #selector(WorkspaceWindowController.printDocument(_:)), "p", id: "print"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "编辑")
        menu.addItem(item("撤销", Selector(("undo:")), "z", id: "undo"))
        menu.addItem(item("重做", Selector(("redo:")), "z", [.command, .shift], id: "redo"))
        menu.addItem(.separator())
        menu.addItem(item("剪切", #selector(NSText.cut(_:)), "x", id: "cut"))
        menu.addItem(item("拷贝", #selector(NSText.copy(_:)), "c", id: "copy"))
        menu.addItem(item("粘贴", #selector(NSText.paste(_:)), "v", id: "paste"))
        menu.addItem(item("粘贴并匹配样式", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift], id: "paste-plain"))
        menu.addItem(item("全选", #selector(NSText.selectAll(_:)), "a", id: "select-all"))
        menu.addItem(.separator())

        let find = NSMenu(title: "查找")
        let action = #selector(NSResponder.performTextFinderAction(_:))
        find.addItem(item("查找…", action, "f", tag: NSTextFinder.Action.showFindInterface.rawValue, id: "find"))
        find.addItem(item("查找并替换…", action, "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue, id: "replace"))
        find.addItem(item("查找下一个", action, "g", tag: NSTextFinder.Action.nextMatch.rawValue, id: "find-next"))
        find.addItem(item("查找上一个", action, "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue, id: "find-previous"))
        find.addItem(item("用所选内容查找", action, "e", tag: NSTextFinder.Action.setSearchString.rawValue, id: "find-selection"))
        find.addItem(.separator())
        find.addItem(item("在文件夹中搜索…", #selector(WorkspaceWindowController.findInFolder(_:)), "f", [.command, .shift], id: "find-in-folder"))
        let findItem = NSMenuItem(title: "查找", action: nil, keyEquivalent: "")
        findItem.submenu = find
        menu.addItem(findItem)
        return menu
    }

    private final class AIMenuDelegate: NSObject, NSMenuDelegate {
        func menuNeedsUpdate(_ menu: NSMenu) {
            MainMenu.populateAI(menu, config: ConfigStore.shared.config.ai)
        }
    }

    private static let aiDelegate = AIMenuDelegate()

    /// 保存配置后立即更新快捷键，用户无需先展开菜单。
    static func refreshAI() {
        if let menu = NSApp.mainMenu?.item(withTitle: "AI")?.submenu {
            aiDelegate.menuNeedsUpdate(menu)
        }
    }

    static func aiContextItem(config: AIConfig = ConfigStore.shared.config.ai,
                              defaults: UserDefaults = ConfigStore.shared.defaults) -> NSMenuItem {
        let menu = NSMenu(title: "AI 改写")
        populateAI(menu, config: config, contextual: true, defaults: defaults)
        return submenu(menu)
    }

    static func populateAI(_ menu: NSMenu, config: AIConfig, contextual: Bool = false,
                           defaults: UserDefaults = ConfigStore.shared.defaults) {
        menu.removeAllItems()
        if !config.actions.isEmpty, let index = config.providerIndex(preferred: defaults.string(forKey: "aiProvider")) {
            let header = NSMenuItem.sectionHeader(title: "点选后立即发送到 \(config.providers[index].host)")
            header.isEnabled = false
            menu.addItem(header)
        }
        for action in config.actions {
            let direction = item(action.name, #selector(WorkspaceWindowController.aiQuickRewrite(_:)),
                                 id: "ai-action:\(action.name)")
            direction.representedObject = action.name
            direction.toolTip = action.hint.isEmpty ? nil : action.hint
            config.bindings[action.name]?.apply(to: direction)
            menu.addItem(direction)
        }
        if !config.actions.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item("整理与改写…", #selector(WorkspaceWindowController.aiRewrite(_:)),
                          "a", [.control, .command], id: "ai-rewrite"))
        if !contextual {
            menu.addItem(.separator())
            menu.addItem(item("打开配置文件", #selector(AppDelegate.openConfig(_:)), ",", id: "open-config"))
        }
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "显示")
        // ⌘1–⌘6 留给标题（同 Typora），模式切换用 ⌃⌘。
        menu.addItem(item("阅读", #selector(WorkspaceWindowController.showReadMode(_:)), "1", [.command, .control], id: "mode-read"))
        menu.addItem(item("对照", #selector(WorkspaceWindowController.showSplitMode(_:)), "2", [.command, .control], id: "mode-split"))
        menu.addItem(item("源码", #selector(WorkspaceWindowController.showSourceMode(_:)), "3", [.command, .control], id: "mode-source"))
        menu.addItem(.separator())
        menu.addItem(item("显示侧栏", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control], id: "toggle-sidebar"))
        menu.addItem(.separator())
        // ⌘= / ⌘- / ⌘0 留给标题级别和正文（同 Typora），整体缩放用 ⇧⌘= / ⇧⌘- / ⇧⌘0。
        // 带 ⇧ 的符号键要写成按出来的字符（+ _ )），写成 "=" 加 ⇧ 对不上键盘事件。
        menu.addItem(item("放大", #selector(WorkspaceWindowController.zoomIn(_:)), "+", id: "zoom-in"))
        menu.addItem(item("缩小", #selector(WorkspaceWindowController.zoomOut(_:)), "_", id: "zoom-out"))
        menu.addItem(item("实际大小", #selector(WorkspaceWindowController.zoomReset(_:)), ")", id: "zoom-reset"))

        let font = NSMenu(title: "编辑器字号")
        font.addItem(item("增大", #selector(WorkspaceWindowController.editorFontBigger(_:)), "=", [.command, .option], id: "editor-font-bigger"))
        font.addItem(item("减小", #selector(WorkspaceWindowController.editorFontSmaller(_:)), "-", [.command, .option], id: "editor-font-smaller"))
        font.addItem(item("恢复默认", #selector(WorkspaceWindowController.editorFontReset(_:)), id: "editor-font-reset"))
        let fontItem = NSMenuItem(title: "编辑器字号", action: nil, keyEquivalent: "")
        fontItem.submenu = font
        menu.addItem(fontItem)
        menu.addItem(.separator())
        menu.addItem(item("进入全屏幕", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control], id: "toggle-full-screen"))
        return menu
    }

    /// 格式菜单，菜单栏和编辑器右键菜单共用。快捷键沿用 Typora。
    static func formatMenu() -> NSMenu {
        typealias T = MarkdownTextView
        let menu = NSMenu(title: "格式")
        for level in 1...6 {
            menu.addItem(item("标题 \(level)", #selector(T.formatHeading(_:)), "\(level)", tag: level, id: "heading-\(level)"))
        }
        menu.addItem(item("正文", #selector(T.formatHeading(_:)), "0", tag: 0, id: "paragraph"))
        menu.addItem(item("提升标题级别", #selector(T.formatPromoteHeading(_:)), "=", id: "promote-heading"))
        menu.addItem(item("降低标题级别", #selector(T.formatDemoteHeading(_:)), "-", id: "demote-heading"))
        menu.addItem(.separator())
        menu.addItem(item("粗体", #selector(T.formatBold(_:)), "b", id: "bold"))
        menu.addItem(item("斜体", #selector(T.formatItalic(_:)), "i", id: "italic"))
        menu.addItem(item("下划线", #selector(T.formatUnderline(_:)), "u", id: "underline"))
        // ⌃⇧`：写成 "`" 加 ⇧ 会连 ⌃` 一起吞掉，要写成按出来的 ~。
        menu.addItem(item("删除线", #selector(T.formatStrikethrough(_:)), "~", .control, id: "strikethrough"))
        menu.addItem(item("行内代码", #selector(T.formatInlineCode(_:)), "`", .control, id: "inline-code"))
        menu.addItem(item("链接", #selector(T.formatLink(_:)), "k", id: "link"))
        menu.addItem(item("图片", #selector(T.formatImage(_:)), "i", [.command, .control], id: "image"))
        menu.addItem(.separator())
        menu.addItem(item("引用", #selector(T.formatQuote(_:)), "q", [.command, .option], id: "quote"))
        menu.addItem(item("有序列表", #selector(T.formatOrderedList(_:)), "o", [.command, .option], id: "ordered-list"))
        menu.addItem(item("无序列表", #selector(T.formatBulletList(_:)), "u", [.command, .option], id: "bullet-list"))
        menu.addItem(item("任务列表", #selector(T.formatTaskList(_:)), "x", [.command, .option], id: "task-list"))
        menu.addItem(item("代码块", #selector(T.formatCodeBlock(_:)), "c", [.command, .option], id: "code-block"))
        menu.addItem(item("表格", #selector(T.formatTable(_:)), "t", [.command, .option], id: "table"))
        menu.addItem(item("分隔线", #selector(T.formatHorizontalRule(_:)), id: "horizontal-rule"))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "窗口")
        menu.addItem(item("最小化", #selector(NSWindow.performMiniaturize(_:)), "m", id: "minimize"))
        menu.addItem(item("缩放", #selector(NSWindow.performZoom(_:)), id: "zoom-window"))
        menu.addItem(.separator())
        menu.addItem(item("前置全部窗口", #selector(NSApplication.arrangeInFront(_:)), id: "bring-all-to-front"))
        return menu
    }
}
