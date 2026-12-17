import Foundation

final class DocumentSession {
    enum Conflict: Equatable { case modified(String), deleted }
    enum SaveResult: Equatable { case saved, unchanged, conflict(Conflict), failed(String); var isDone: Bool { self == .saved || self == .unchanged } }
    enum DiskChange: Equatable { case none, reloaded(String), conflict(Conflict) }

    let url: URL
    private(set) var format: TextFile, diskText: String, conflict: Conflict?
    var text: String { diskText }

    init(url: URL) throws { self.url = url; format = try TextFile.read(url); diskText = format.text }

    func save(_ text: String) -> SaveResult {
        if let conflict { return .conflict(conflict) }
        guard !text.utf8.elementsEqual(diskText.utf8) else { return .unchanged }
        guard FileManager.default.fileExists(atPath: url.path) else { conflict = .deleted; return .conflict(.deleted) }
        do {
            let disk = try TextFile.read(url)
            guard disk.text.utf8.elementsEqual(diskText.utf8) else { let c = Conflict.modified(disk.text); conflict = c; return .conflict(c) }
            return write(text)
        } catch { return .failed("读不到磁盘上的文件，为了不覆盖别人的修改，先不存储（\(error.localizedDescription)）") }
    }

    func overwrite(with text: String) -> SaveResult { let r = write(text); if r == .saved { conflict = nil }; return r }
    func takeDiskVersion() -> String? { guard let d = try? TextFile.read(url) else { return nil }; format = d; diskText = d.text; conflict = nil; return d.text }
    func discardChanges() -> String { conflict = nil; if let d = try? TextFile.read(url) { format = d; diskText = d.text }; return diskText }

    func diskDidChange(editorText: String, isDirty: Bool) -> DiskChange {
        guard let disk = try? TextFile.read(url), !disk.text.utf8.elementsEqual(diskText.utf8) else { return .none }
        if disk.text.utf8.elementsEqual(editorText.utf8) { format = disk; diskText = disk.text; conflict = nil; return .none }
        if !isDirty { format = disk; diskText = disk.text; return .reloaded(disk.text) }
        let c = Conflict.modified(disk.text); conflict = c; return .conflict(c)
    }

    private func write(_ text: String) -> SaveResult {
        do { format = try format.write(text, to: url); diskText = text; return .saved } catch { return .failed(error.localizedDescription) }
    }
}
