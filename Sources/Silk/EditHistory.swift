import CryptoKit
import Foundation

/// 每个文档一份本机历史。只在内容发生变化时归档上一版，单纯浏览不复制文件。
final class EditHistory {
    enum Kind: String {
        case original, edit, saved, rewrite, beforeRestore, restored
        var title: String {
            switch self {
            case .original: "编辑前原文"
            case .edit: "编辑记录"
            case .saved: "已存储"
            case .rewrite: "AI 改写"
            case .beforeRestore: "恢复前"
            case .restored: "已恢复"
            }
        }
    }

    struct Version {
        fileprivate let name: String, digest: String
        let date: Date, kind: Kind, bytes: Int
        var label: String { date.formatted(date: .abbreviated, time: .standard) }
    }

    let directory: URL
    private var current: String, kind = Kind.original, date = Date()
    private(set) var lastError: (any Error)?
    private static let limit = 30, byteLimit = 32 * 1024 * 1024

    init(file: URL, root: URL, text: String) {
        let path = MarkdownFiles.canonicalPath(of: file) ?? file.standardizedFileURL.path
        directory = root.appending(path: Self.digest(Data(path.utf8)), directoryHint: .isDirectory)
        current = text
    }

    var hasVersions: Bool { FileManager.default.fileExists(atPath: directory.path) }

    func copyVersions(to file: URL, root: URL) throws {
        guard hasVersions else { return }
        let destination = EditHistory(file: file, root: root, text: current)
        let fm = FileManager.default
        if !destination.hasVersions {
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.copyItem(at: directory, to: destination.directory)
        } else {
            for v in try versions().reversed() { try destination.archive(read(v), as: v.kind, at: v.date) }
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func versions() throws -> [Version] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]).compactMap { url in
            let parts = url.lastPathComponent.split(separator: ".")
            guard parts.count == 3, let time = Int64(parts[0]), let kind = Kind(rawValue: String(parts[1])), parts[2].count == 64 else { return nil }
            return Version(name: url.lastPathComponent, digest: String(parts[2]), date: Date(timeIntervalSince1970: Double(time) / 1_000_000),
                           kind: kind, bytes: try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }.sorted { $0.date > $1.date }
    }

    func available() throws -> [Version] {
        let versions = try versions()
        guard !versions.isEmpty else { return [] }
        let digest = Self.digest(Data(current.utf8))
        return versions.filter { $0.digest != digest }
    }

    func read(_ version: Version) throws -> String {
        let data = try Data(contentsOf: directory.appending(component: version.name))
        guard Self.digest(data) == version.digest, let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        return text
    }

    /// 连续按键只在暂停、保存或显式操作时形成一个版本。历史写入失败不阻止正常存储。
    func checkpoint(_ text: String, as next: Kind) {
        if current.utf8.elementsEqual(text.utf8) {
            if next == .saved && kind == .edit { kind = .saved }
            lastError = nil
            return
        }
        do {
            try archive(current, as: kind, at: date)
            current = text; kind = next; date = Date(); lastError = nil
        } catch { lastError = error }
    }

    /// 恢复时先保住正在看的内容，即使还没手动存储也能再回去。
    func prepareRestore(_ text: String) throws {
        checkpoint(text, as: .edit)
        if let lastError { throw lastError }
        try archive(text, as: .beforeRestore, at: Date())
    }

    func didRestore(_ text: String) { current = text; kind = .restored; date = Date() }

    private func archive(_ text: String, as kind: Kind, at date: Date) throws {
        let data = Data(text.utf8), digest = Self.digest(data), fm = FileManager.default
        let previous = try versions()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = "\(Int64(date.timeIntervalSince1970 * 1_000_000)).\(kind.rawValue).\(digest)"
        let file = directory.appending(component: name)
        try data.write(to: file, options: .atomic)
        // 同一内容只留一份，超大文档至少保留刚刚归档的版本。
        var count = 1, bytes = data.count
        for v in previous where v.name != name {
            if v.digest == digest || count >= Self.limit || bytes + v.bytes > Self.byteLimit {
                try fm.removeItem(at: directory.appending(component: v.name))
            } else { count += 1; bytes += v.bytes }
        }
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        lastError = nil
    }
}
