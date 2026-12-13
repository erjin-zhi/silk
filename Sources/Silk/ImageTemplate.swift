import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

struct ImageTemplate: Equatable, Sendable {
    let name, layout, decoration, font, toml: String
    let sticker, headerSticker: URL?
    let variables: [String: String]
    private struct CachedAsset: Sendable { let mtime: Date?; let size: Int; let inode: UInt64; let data: Data; var base64: String?; var tick: UInt64 }
    private static let cache = Mutex<(entries: [URL: CachedAsset], clock: UInt64)>(([:], 0))

    init(name: String, reader: ConfigReader) {
        self.name = name
        layout = reader.string("layout", choices: ["plain", "card", "report"]) ?? "plain"
        decoration = reader.string("decoration", choices: ["none", "mist", "hills", "band"]) ?? "none"
        font = reader.string("font", choices: ["sans", "serif"]) ?? "sans"
        var lines = ["[[image-template]]", "name = \(ConfigParser.quoted(name))", "layout = \"\(layout)\"", "decoration = \"\(decoration)\"", "font = \"\(font)\""], css: [String: String] = [:]
        for (key, range) in [("font-size", 14.0...24), ("line-height", 1.4...2.2), ("padding", 24...80)] {
            guard let n = reader.number(key, in: range) else { continue }
            let val = n.rounded() == n ? String(Int(n)) : String(n)
            css["--" + key] = val + (key == "line-height" ? "" : "px"); lines.append("\(key) = \(val)")
        }
        for color in ["text", "secondary", "heading", "accent", "link", "line", "fill", "highlight", "paper", "frame-start", "frame-middle", "frame-end"] {
            let key = color + "-color"; guard let val = reader.string(key) else { continue }
            guard val.count == 7, val.first == "#", val.dropFirst().allSatisfy(\.isHexDigit) else { reader.problem(key, "\(key) 要填写 #RRGGBB 格式的颜色"); continue }
            css[color == "secondary" ? "--text-2" : "--" + color] = val; lines.append("\(key) = \"\(val)\"")
        }
        variables = css
        func asset(_ key: String) -> URL? {
            guard let path = reader.string(key), !path.isEmpty else { return nil }
            let url = Self.resolve(path, relativeTo: reader.table.fields[key]?.location.file?.deletingLastPathComponent())
            guard !path.utf8.contains(0), (try? Self.assetData(url)) != nil else { reader.problem(key, "\(key) 需要可读取的 PNG 普通文件，最大 16 MiB"); return nil }
            lines.append("\(key) = \(ConfigParser.quoted(url.path))"); return url
        }
        sticker = asset("sticker"); headerSticker = asset("header-sticker"); toml = lines.joined(separator: "\n") + "\n"
    }

    static func resolve(_ path: String, relativeTo folder: URL?, home: URL = .homeDirectory) -> URL {
        (path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))) : URL(filePath: path, relativeTo: folder).absoluteURL).standardizedFileURL
    }

    private static func loadAsset(_ url: URL, needBase64: Bool) throws -> CachedAsset {
        let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard url.pathExtension.lowercased() == "png", v.isRegularFile == true, v.isSymbolicLink == false, let size = v.fileSize, size <= 16 << 20 else { throw CocoaError(.fileReadUnsupportedScheme) }
        var st = stat(); let inode: UInt64 = stat(url.path, &st) == 0 ? st.st_ino : 0
        if let hit: CachedAsset = cache.withLock({ c in
            guard var e = c.entries[url], e.size == size, e.mtime == v.contentModificationDate, e.inode == inode else { return nil }
            c.clock += 1; e.tick = c.clock
            if needBase64 && e.base64 == nil { e.base64 = e.data.base64EncodedString() }
            c.entries[url] = e; return e
        }) { return hit }
        let data = try Data(contentsOf: url)
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetType(src) as String? == UTType.png.identifier,
              CGImageSourceGetCount(src) > 0, CGImageSourceGetStatus(src) == .statusComplete, CGImageSourceCopyPropertiesAtIndex(src, 0, nil) != nil else { throw CocoaError(.fileReadCorruptFile) }
        let b64 = needBase64 ? data.base64EncodedString() : nil
        return cache.withLock { c in
            c.clock += 1
            let entry = CachedAsset(mtime: v.contentModificationDate, size: size, inode: inode, data: data, base64: b64, tick: c.clock)
            c.entries[url] = entry
            if c.entries.count > 16, let oldest = c.entries.min(by: { $0.value.tick < $1.value.tick })?.key { c.entries.removeValue(forKey: oldest) }
            return entry
        }
    }
    static func assetData(_ url: URL) throws -> Data { try loadAsset(url, needBase64: false).data }
    static func assetBase64(_ url: URL) throws -> String { try loadAsset(url, needBase64: true).base64! }
}
