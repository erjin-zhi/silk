import AppKit
import Synchronization

@MainActor
final class FolderSearchPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    private var ui: FloatingSearchPanel?, files: [URL] = [], matches: [FolderSearch.Match] = [], onPick: ((FolderSearch.Match, String) -> Void)?, searchTask: Task<Void, Never>?
    private weak var workspace: Workspace?
    private(set) var lastQuery = ""
    var isVisible: Bool { ui?.panel.isVisible ?? false }
    var results: [FolderSearch.Match] { matches }

    func show(over window: NSWindow, workspace: Workspace, query: String?, onPick: @escaping (FolderSearch.Match, String) -> Void) {
        self.workspace = workspace; files = workspace.files.map(\.url); self.onPick = onPick
        let ui = self.ui ?? FloatingSearchPanel(width: 640, height: 460, icon: "text.magnifyingglass", placeholder: "在文件夹中搜索",
                                                accessibility: "在文件夹中搜索", rowHeight: 44, columnId: "match", hasStatus: true, delegate: self, pickAction: #selector(pick))
        self.ui = ui; if let query, !query.isEmpty { ui.field.stringValue = query }
        ui.present(over: window, width: 640, height: 460, topOffset: 110); ui.field.currentEditor()?.selectAll(nil); search()
    }

    func setQuery(_ query: String) { ui?.field.stringValue = query; search() }
    func close() { searchTask?.cancel(); ui?.dismiss() }
    @objc private func pick() { guard let row = ui?.table.selectedRow, row >= 0, row < matches.count else { return }; let m = matches[row], q = lastQuery; close(); onPick?(m, q) }

    private func search() {
        searchTask?.cancel(); guard let ui else { return }
        let query = ui.field.stringValue
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { lastQuery = ""; show([], query: "", result: nil); return }
        let files = files; ui.status?.stringValue = "正在搜索…"
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120)); guard !Task.isCancelled else { return }
            let cancelled = Mutex(false)
            let work = Task.detached(priority: .userInitiated) { FolderSearch.search(query, in: files) { cancelled.withLock { $0 } } }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { cancelled.withLock { $0 = true }; work.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.lastQuery = query; self.show(result.matches, query: query, result: result)
        }
    }

    private func show(_ matches: [FolderSearch.Match], query: String, result: FolderSearch.Result?) {
        self.matches = matches; guard let ui else { return }
        ui.table.reloadData(); if !matches.isEmpty { ui.table.selectRowIndexes([0], byExtendingSelection: false); ui.table.scrollRowToVisible(0) }
        guard let result else { ui.status?.stringValue = files.isEmpty ? "这个文件夹里还没有 Markdown 文件" : "在 \(files.count) 个 Markdown 文件中搜索"; return }
        ui.status?.stringValue = matches.isEmpty ? "没有找到「\(query)」" : result.truncated ? "结果太多，只列出 \(result.fileCount) 个文件中的 \(matches.count) 处，换个更具体的词试试" : "\(result.fileCount) 个文件中共 \(matches.count) 处结果"
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("match"), cell = tableView.makeView(withIdentifier: id, owner: nil) as? TwoLineCell ?? TwoLineCell(id, titleBreak: .byTruncatingTail, spacing: 2)
        let m = matches[row], snippet = NSMutableAttributedString(string: m.snippet, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        if NSMaxRange(m.highlight) <= snippet.length { snippet.addAttributes([.font: NSFont.systemFont(ofSize: 13, weight: .bold), .backgroundColor: NSColor.findHighlightColor.withAlphaComponent(0.45)], range: m.highlight) }
        cell.title.attributedStringValue = snippet; cell.subtitle.stringValue = "\(workspace?.relativePath(of: m.url) ?? m.url.lastPathComponent) · 第 \(m.line + 1) 行"; return cell
    }
    func controlTextDidChange(_ obj: Notification) { search() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool { ui?.handleCommand(sel, count: matches.count, onPick: { self.pick() }, onClose: { self.close() }) ?? false }
    func windowDidResignKey(_ n: Notification) { close() }
}
