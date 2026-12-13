import AppKit
import WebKit

@MainActor
enum DebugHooks {
    static var sinceLaunch: Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()], now = timeval()
        sysctl(&mib, 4, &info, &size, nil, 0); gettimeofday(&now, nil)
        return Double(now.tv_sec - info.kp_proc.p_starttime.tv_sec) + Double(now.tv_usec - info.kp_proc.p_starttime.tv_usec) / 1e6
    }
    static var enabled: Bool { ProcessInfo.processInfo.environment["SILK_DEBUG"] == "1" }
    static func log(_ msg: String) {
        guard enabled else { return }
        let line = String(format: "[%.3f] %@\n", sinceLaunch, msg)
        if let h = FileHandle(forWritingAtPath: "/tmp/silk-debug.log") { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() } else { try? line.write(toFile: "/tmp/silk-debug.log", atomically: true, encoding: .utf8) }
    }
    static func installIfNeeded() {
        guard enabled else { return }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.erjinzhi.silk.debug"), object: nil, queue: .main) { note in
            let info = (note.userInfo as? [String: String]) ?? [:]; MainActor.assumeIsolated { handle(info) }
        }
    }

    private static func findView<T: NSView>(_ type: T.Type, in view: NSView?, where match: (T) -> Bool = { _ in true }) -> T? {
        guard let view else { return nil }; if let v = view as? T, match(v) { return v }
        for sub in view.subviews { if let hit = findView(type, in: sub, where: match) { return hit } }; return nil
    }
    private static func visibleWebView(in view: NSView?) -> WKWebView? { findView(WKWebView.self, in: view) { !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 } }
    private static func savePNG(_ view: NSView, to path: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static func handle(_ info: [String: String]) {
        let window = ([NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 } + NSApp.orderedWindows).first { $0.windowController is WorkspaceWindowController && $0.isVisible && (info["window"] == nil || $0.title == info["window"]) }
        let ctrl = window?.windowController as? WorkspaceWindowController, root = window?.contentView
        let editor = findView(EditorView.self, in: root), tv = editor?.textView

        switch info["action"] {
        case "snapshot": if let window, let p = info["path"] { Task { await snapshot(window, to: p) } }
        case "open": if let p = info["path"] { (NSApp.delegate as? AppDelegate)?.open(URL(fileURLWithPath: p)) }
        case "aiRewrite":
            SiriGlowView.debugHoldTime = info["glowAt"].flatMap(Double.init); ctrl?.presentRewrite(instruction: info["instruction"] ?? "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { SiriGlowView.debugHoldTime = nil }
        case "popoverPrimary": (ctrl?.rewritePanel?.contentViewController as? AIRewritePopover)?.primary.performClick(nil)
        case "closePopover": ctrl?.rewritePanel?.close()
        case "previewSelect":
            guard let t = info["text"], let web = visibleWebView(in: root), let d = try? JSONEncoder().encode(t), let json = String(data: d, encoding: .utf8) else { return }
            web.evaluateJavaScript("(() => { const t = \(json), w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT); for (let n; (n = w.nextNode());) { const i = n.data.indexOf(t); if (i < 0) continue; const r = document.createRange(); r.setStart(n, i); r.setEnd(n, i + t.length); const s = getSelection(); s.removeAllRanges(); setTimeout(() => s.addRange(r), 100); return true; } return false; })()")
        case "select": if let t = info["text"], let tv { let r = (tv.string as NSString).range(of: t); if r.location != NSNotFound { window?.makeFirstResponder(tv); tv.setSelectedRange(r); tv.scrollRangeToVisible(r) } }
        case "mode": if info["mode"] == "read" { ctrl?.showReadMode(nil) } else if info["mode"] == "split" { ctrl?.showSplitMode(nil) } else if info["mode"] == "source" { ctrl?.showSourceMode(nil) }
        case "previewScroll": if let y = info["y"] { visibleWebView(in: root)?.evaluateJavaScript("window.scrollTo(0, \(Double(y) ?? 0))") }
        case "editorScroll": if let y = info["y"], let editor { editor.contentView.scroll(to: NSPoint(x: 0, y: Double(y) ?? 0)); editor.reflectScrolledClipView(editor.contentView) }
        case "type":
            if let t = info["text"], let tv {
                let s = CACurrentMediaTime(); tv.insertText(t, replacementRange: tv.selectedRange()); tv.layoutManager?.ensureLayout(forCharacterRange: tv.selectedRange()); tv.displayIfNeeded()
                log(String(format: "原生按键处理：%.2f ms", (CACurrentMediaTime() - s) * 1000))
            }
        case "key":
            guard let chars = info["chars"] else { return }
            let names = (info["flags"] ?? "cmd").split(separator: " "); var flags: NSEvent.ModifierFlags = []
            for (k, f) in [("cmd", NSEvent.ModifierFlags.command), ("ctrl", .control), ("opt", .option), ("shift", .shift)] where names.contains(Substring(k)) { flags.insert(f) }
            func find(_ m: NSMenu?) -> NSMenuItem? { for i in m?.items ?? [] { if let h = find(i.submenu) { return h }; if i.keyEquivalent == chars, i.keyEquivalentModifierMask == flags { return i } }; return nil }
            guard let item = find(NSApp.mainMenu), let action = item.action else { return log("快捷键 \(chars)：没对上") }
            if let tv, tv.responds(to: action) { window?.makeFirstResponder(tv) }
            let done = window?.firstResponder?.tryToPerform(action, with: item) == true || ctrl?.tryToPerform(action, with: item) == true || NSApp.sendAction(action, to: nil, from: item)
            log("快捷键 \(chars)（\(item.title)）：\(done ? "已处理" : "没人接")")
        case "sidebarSnapshot": if let p = info["path"], let s = findView(NSOutlineView.self, in: root)?.enclosingScrollView { savePNG(s, to: p) }
        case "autosave": ctrl?.saveIfNeeded()
        case "quickopen": NSApp.activate(); window?.makeKeyAndOrderFront(nil); ctrl?.quickOpen(nil)
        case "ime":
            guard let tv else { return }; let py = info["pinyin"] ?? "nihao"
            for i in 1...py.count { tv.setMarkedText(String(py.prefix(i)), selectedRange: NSRange(location: i, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            tv.insertText(info["text"] ?? "你好", replacementRange: NSRange(location: NSNotFound, length: 0))
        case "editorState":
            guard let path = info["path"], let editor, let tv else { return }
            tv.layoutManager?.ensureLayout(for: tv.textContainer!); let used = tv.layoutManager.map { $0.usedRect(for: tv.textContainer!) } ?? .zero
            let color = (tv.textStorage!.length > 0 ? tv.textStorage!.attributes(at: 0, effectiveRange: nil)[.foregroundColor] as? NSColor : nil).map { "\($0)" } ?? "nil"
            if let shot = info["shot"] { savePNG(editor, to: shot) }
            try? "string=[\(tv.string)] visible=\(editor.contentView.bounds) used=\(used) frame=\(tv.frame) topLine=\(editor.topLine) firstResponder=\(window?.firstResponder === tv) glyphs=\(tv.layoutManager?.numberOfGlyphs ?? -1) color=\(color) container=\(tv.textContainer?.size ?? .zero) marked=\(tv.markedRange())".write(toFile: path, atomically: true, encoding: .utf8)
        case "appearance": NSApp.appearance = NSAppearance(named: info["mode"] == "dark" ? .darkAqua : .aqua)
        case "toggleSidebar": (window?.contentViewController as? NSSplitViewController)?.toggleSidebar(nil)
        case "sidebarNew": findView(NSButton.self, in: root) { $0.title == "新建" }?.performClick(nil)
        case "toolbarClick": if let item = window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == info["item"] }), let a = item.action { NSApp.sendAction(a, to: item.target, from: item) }
        case "terminate": NSApp.terminate(nil)
        case "search":
            guard let ctrl, let window else { return }; NSApp.activate(); window.makeKeyAndOrderFront(nil); ctrl.findInFolder(nil); ctrl.searchPanel.setQuery(info["query"] ?? "")
            if let pick = info["pick"].flatMap(Int.init) {
                let r = FolderSearch.search(info["query"] ?? "", in: ctrl.workspace.files.map(\.url))
                guard pick >= 1, pick <= r.matches.count else { return log("搜索：没有第 \(pick) 处结果") }
                ctrl.searchPanel.close(); ctrl.openSearchResult(r.matches[pick - 1], query: info["query"] ?? "")
            }
        case "export":
            guard let ctrl, let path = info["path"] else { return }; let url = URL(fileURLWithPath: path)
            if info["format"] == "pdf", let window {
                let name = info["template"] ?? PDFExportConfig.standardTemplate, tpl = name == PDFExportConfig.standardTemplate ? nil : ConfigStore.shared.config.templates.first { $0.name == name }
                guard tpl != nil || name == PDFExportConfig.standardTemplate, let page = PDFExport.Page(rawValue: info["page"] ?? "long") else { return }
                ctrl.docView.exportHTML { res in Task { do { try await PDFExport.render(html: res.get(), template: tpl, page: page, for: window) { log("文档太长，已切换到 A4 分页") }.write(to: url, options: .atomic); log("导出 PDF \(name)") } catch { log("导出 PDF 失败：\(error)") } } }; return
            }
            if let fmt = ImageExport.Format(rawValue: info["format"] ?? ""), let tpl = ConfigStore.shared.config.templates.first(where: { $0.name == (info["template"] ?? "雾蓝") }) {
                ctrl.docView.exportHTML { res in Task { do { let img = try await ImageExport.render(html: res.get(), template: tpl); try await ImageExport.encode(img, format: fmt).write(to: url, options: .atomic); log("导出图片 \(img.width) × \(img.height)") } catch { log("导出图片失败：\(error)") } } }; return
            }
            let choose = ctrl.chooseExportLocation; defer { ctrl.chooseExportLocation = choose }; ctrl.chooseExportLocation = { _, done in done(url) }; ctrl.exportHTML(nil)
        case "compare": ctrl?.compareWithDisk(nil)
        case "about": AboutWindowController.shared.show()
        case "checkForUpdates":
            if let a = info["autoDownload"] { Updater.shared.automaticallyDownloads = a == "1" }
            if info["background"] == "1" { Updater.shared.checkInBackground() } else { Updater.shared.checkForUpdates() }
        case "windowSnapshot":
            guard let path = info["path"] else { return }
            let target: NSWindow? = switch info["which"] {
            case "sheet": window?.attachedSheet; case "popover": ctrl?.rewritePanel; case "about": AboutWindowController.shared.window
            case "front": NSApp.orderedWindows.first { $0.isVisible && !($0.windowController is WorkspaceWindowController) }
            default: NSApp.windows.first { $0 is NSPanel && $0.isVisible }
            }
            if let v = target?.contentView?.superview ?? target?.contentView { savePNG(v, to: path) }
        case "quickopenLayout":
            guard let path = info["path"], let panel = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }), let r = panel.contentView else { return }
            var lines: [String] = []
            func walk(_ v: NSView) { if v is NSImageView || v is NSTextField { let f = v.convert(v.bounds, to: nil); if f.maxY > r.bounds.height - 70 { lines.append("\(type(of: v)) \(f) \((v as? NSTextField).map { "text=\($0.stringValue) placeholder=\($0.placeholderString ?? "")" } ?? "image")") } }; v.subviews.forEach(walk) }
            walk(r); try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        case "quickopenType":
            if let p = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }), let f = p.firstResponder as? NSTextView {
                f.insertText(info["text"] ?? "", replacementRange: f.selectedRange()); if info["enter"] == "1" { f.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
            }
        case "windows":
            if let p = info["path"] {
                try? (["app hidden=\(NSApp.isHidden) active=\(NSApp.isActive)"] + NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) key=\($0.isKeyWindow) title=\($0.title) frame=\($0.frame) mini=\($0.isMiniaturized) onScreen=\($0.isOnActiveSpace)" }).joined(separator: "\n").write(toFile: p, atomically: true, encoding: .utf8)
            }
        case "dump": if let window, let p = info["path"] { dump(window, js: info["js"], to: p) }
        default: break
        }
    }

    private static func dump(_ window: NSWindow, js: String?, to path: String) {
        var lines = ["title: \(window.title) | subtitle: \(window.subtitle) | edited: \(window.isDocumentEdited)", "frame: \(window.frame) safeTop: \(window.contentView?.safeAreaInsets.top ?? -1)"]
        if let sp = window.contentViewController as? NSSplitViewController { lines.append("split items collapsed: \(sp.splitViewItems.map(\.isCollapsed)) widths: \(sp.splitViewItems.map { Int($0.viewController.view.frame.width) })") }
        for i in window.toolbar?.items ?? [] { lines.append("toolbar: \(i.itemIdentifier.rawValue) label=\(i.label) visible=\(i.isVisible)" + ((i as? NSToolbarItemGroup).map { " selected=\($0.selectedIndex)" } ?? "")) }
        func walk(_ v: NSView) {
            if let o = v as? NSOutlineView {
                lines.append("sidebar rows: \(o.numberOfRows)")
                for r in 0..<min(o.numberOfRows, 40) where o.item(atRow: r) is FileNode { lines.append("  \(String(repeating: "  ", count: o.level(forRow: r)))\((o.view(atColumn: 0, row: r, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue ?? "")\(o.selectedRow == r ? "  ← 选中" : "")") }
            }
            if let ed = v as? EditorView { lines.append("editor: hidden=\(ed.isHiddenOrHasHiddenAncestor) width=\(Int(ed.frame.width)) chars=\(ed.string.count) topLine=\(String(format: "%.2f", ed.topLine))") }
            if let b = v as? ChangeBanner { lines.append("banner: hidden=\(b.isHidden)") }
            if let w = v as? WKWebView { lines.append("preview: hidden=\(w.isHiddenOrHasHiddenAncestor) width=\(Int(w.frame.width)) obscuredTop=\(w.obscuredContentInsets.top) underPageBrightness=\(w.underPageBackgroundColor.usingColorSpace(.sRGB).map { String(format: "%.2f", $0.brightnessComponent) } ?? "?")") }
            v.subviews.forEach(walk)
        }
        if let root = window.contentView { walk(root) }
        let finish: (String) -> Void = { try? (lines + [$0]).joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8) }
        guard let web = visibleWebView(in: window.contentView) else { return finish("") }
        web.evaluateJavaScript(js ?? "JSON.stringify({scrollY, blocks: document.querySelectorAll('.blk').length, topLine: silk.topLine(), firstTop: document.querySelector('.blk')?.getBoundingClientRect().top})") { r, e in MainActor.assumeIsolated { finish("js: \(r.map { "\($0)" } ?? "nil") \(e.map { "error: \($0)" } ?? "")") } }
    }

    private static func snapshot(_ window: NSWindow, to path: String) async {
        guard let fv = window.contentView?.superview, let rep = fv.bitmapImageRepForCachingDisplay(in: fv.bounds) else { return }
        fv.cacheDisplay(in: fv.bounds, to: rep); var overlays: [(NSImage, NSRect)] = []
        if let web = visibleWebView(in: window.contentView), let img = try? await web.takeSnapshot(configuration: nil) { overlays.append((img, web.convert(web.bounds, to: fv))) }
        for ch in window.childWindows ?? [] where ch.isVisible {
            guard let v = ch.contentView?.superview ?? ch.contentView, let cr = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: cr); let ci = NSImage(size: v.bounds.size); ci.addRepresentation(cr); let origin = ch.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY); overlays.append((ci, origin))
            // cacheDisplay 画不出网页，子窗口里的 WKWebView 单独截图叠上去。
            if let web = visibleWebView(in: v), let wi = try? await web.takeSnapshot(configuration: nil) { overlays.append((wi, web.convert(web.bounds, to: v).offsetBy(dx: origin.minX, dy: origin.minY))) }
        }
        let img = NSImage(size: fv.bounds.size); img.lockFocusFlipped(false); rep.draw(in: fv.bounds); for (s, r) in overlays { s.draw(in: r) }; img.unlockFocus()
        if let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
    }
}
