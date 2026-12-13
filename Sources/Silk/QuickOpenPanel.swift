import AppKit

@MainActor
final class QuickOpenPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    private var ui: FloatingSearchPanel?, items: [(node: FileNode, path: String, lower: String)] = [], results: [(node: FileNode, path: String)] = [], recent: [URL] = []
    private var onPick: ((URL) -> Void)?

    func noteOpened(_ url: URL) { recent.removeAll { $0 == url }; recent.insert(url, at: 0); if recent.count > 20 { recent.removeLast() } }

    func show(over window: NSWindow, files: [FileNode], workspace: Workspace, onPick: @escaping (URL) -> Void) {
        items = files.map { let p = workspace.relativePath(of: $0.url); return ($0, p, p.lowercased()) }; self.onPick = onPick
        let ui = self.ui ?? FloatingSearchPanel(width: 560, height: 380, icon: "magnifyingglass", placeholder: "按文件名或路径查找",
                                                accessibility: "快速打开", rowHeight: 40, columnId: "file", hasStatus: false, delegate: self, pickAction: #selector(pick))
        self.ui = ui; ui.field.stringValue = ""; filter(); ui.present(over: window, width: 560, height: 380, topOffset: 120)
    }

    private func close() { ui?.dismiss() }
    @objc private func pick() { guard let row = ui?.table.selectedRow, row >= 0, row < results.count else { return }; let url = results[row].node.url; close(); onPick?(url) }

    private func filter() {
        guard let ui else { return }
        let query = ui.field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        if query.isEmpty {
            let order = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($1, $0) })
            results = items.map { ($0.node, $0.path) }.sorted {
                let a = order[$0.node.url] ?? Int.max, b = order[$1.node.url] ?? Int.max
                return a != b ? a < b : $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }
        } else {
            results = items.compactMap { it in Self.score(query, it.lower).map { ((it.node, it.path), $0) } }.sorted { $0.1 > $1.1 }.prefix(80).map(\.0)
        }
        ui.table.reloadData(); if !results.isEmpty { ui.table.selectRowIndexes([0], byExtendingSelection: false) }; ui.table.scrollRowToVisible(0)
    }

    static func score(_ query: String, _ path: String) -> Int? {
        var q = query, p = path
        let fast: Int?? = q.withUTF8 { qb in
            p.withUTF8 { pb -> Int?? in
                let qn = qb.count, pn = pb.count
                for i in 0..<qn where qb[i] >= 0x80 { return nil }
                guard qn > 0 else { for i in 0..<pn where pb[i] >= 0x80 { return nil }; return .some(-pn) }
                var nameStart = 0, slashScan = pn - 1
                while slashScan >= 0 { let b = pb[slashScan]; if b >= 0x80 { return nil }; if b == 0x2F { nameStart = slashScan + 1; break }; slashScan -= 1 }
                var qi = 0, qTarget = qb[0], score = 0, last = -2, prev: UInt8 = 0x2F
                for i in 0..<pn {
                    let b = pb[i]; if b >= 0x80 { return nil }
                    if b == qTarget {
                        score += 1 + (i == last + 1 ? 6 : 0) + (i == 0 || prev == 0x2F || prev == 0x2D || prev == 0x5F || prev == 0x2E || prev == 0x20 ? 8 : 0) + (i >= nameStart ? 3 : 0)
                        last = i; qi += 1
                        if qi == qn {
                            var k = i + 1; while k <= slashScan { if pb[k] >= 0x80 { return nil }; k += 1 }
                            return .some(score * 100 - pn)
                        }
                        qTarget = qb[qi]
                    }
                    prev = b
                }
                return .some(nil)
            }
        }
        if let result = fast { return result }
        let qScalars = query.unicodeScalars; var qi = qScalars.startIndex
        guard qi < qScalars.endIndex else { return -path.unicodeScalars.count }
        var score = 0, idx = 0, last = -2, prev: Unicode.Scalar = "/", nameStart = 0
        for (i, c) in path.unicodeScalars.enumerated() where c == "/" { nameStart = i + 1 }
        for c in path.unicodeScalars {
            if qi < qScalars.endIndex, c == qScalars[qi] {
                score += 1 + (idx == last + 1 ? 6 : 0) + (idx == 0 || prev == "/" || prev == "-" || prev == "_" || prev == "." || prev == " " ? 8 : 0) + (idx >= nameStart ? 3 : 0)
                last = idx; qi = qScalars.index(after: qi)
            }
            prev = c; idx += 1
        }
        return qi == qScalars.endIndex ? score * 100 - idx : nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("result"), cell = tableView.makeView(withIdentifier: id, owner: nil) as? TwoLineCell ?? TwoLineCell(id, titleFont: .systemFont(ofSize: 13, weight: .medium))
        let item = results[row], folder = (item.path as NSString).deletingLastPathComponent
        cell.title.stringValue = item.node.name; cell.subtitle.stringValue = folder.isEmpty ? "/" : folder; return cell
    }
    func controlTextDidChange(_ obj: Notification) { filter() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool { ui?.handleCommand(sel, count: results.count, onPick: { self.pick() }, onClose: { self.close() }) ?? false }
    func windowDidResignKey(_ n: Notification) { close() }
}
