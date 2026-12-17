import Foundation

struct DraftStore {
    let directory: URL
    var historyRoot: URL { directory.deletingLastPathComponent().appending(path: "History", directoryHint: .isDirectory) }
    static let fileName = "未命名.md"
    static let standard = DraftStore(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Silk/Drafts", directoryHint: .isDirectory))

    func create() throws -> URL {
        let folder = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: Self.fileName); try Data().write(to: file); return file
    }

    func contains(_ url: URL) -> Bool {
        url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(directory.standardizedFileURL.resolvingSymlinksInPath().path + "/")
    }
    func delete(_ url: URL) { if contains(url) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }

    func all() -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        let created: (URL) -> Date = { (try? $0.deletingLastPathComponent().resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast }
        return folders.map { $0.appending(path: Self.fileName) }.filter { FileManager.default.fileExists(atPath: $0.path) }.sorted { created($0) < created($1) }
    }

    static func isEmpty(_ url: URL) -> Bool {
        let history = url.deletingLastPathComponent().appending(path: ".history")
        guard !EditHistory(file: url, root: history, text: "").hasVersions else { return false }
        return (try? TextFile.read(url).text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ?? false
    }

    static func suggestedName(for text: String) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }, title: String?
        if lines.first == "---" || lines.first == "+++", let close = lines.dropFirst().firstIndex(of: lines[0]) {
            for line in lines[1..<close] { if let m = line.firstMatch(of: /^title\s*[:=]\s*(.+)$/) { title = String(m.1).trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) } }
            lines.removeSubrange(0...close)
        }
        let heading = lines.first { $0.hasPrefix("#") }.map { $0.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
        var name = (title ?? heading ?? lines.first ?? "").replacingOccurrences(of: #"[/:\\\x00-\x1F*?"<>|`]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        if name.count > 60 { name = String(name.prefix(60)).trimmingCharacters(in: .whitespaces) }
        return (name.isEmpty ? "未命名" : name) + ".md"
    }
}
