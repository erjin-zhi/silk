import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 模板只提供排版选项和受限的 CSS 变量。导出配置使用已解析的贴纸绝对路径。
struct ImageTemplate: Equatable, Sendable {
    let name, layout, decoration, font: String
    let sticker, headerSticker: URL?
    let variables: [String: String]
    let toml: String

    init(name: String, reader: ConfigReader) {
        self.name = name
        layout = reader.string("layout", choices: ["plain", "card", "report"]) ?? "plain"
        decoration = reader.string("decoration", choices: ["none", "mist", "hills", "band"]) ?? "none"
        font = reader.string("font", choices: ["sans", "serif"]) ?? "sans"
        var lines = ["[[image-template]]", "name = \(ConfigParser.quoted(name))", "layout = \"\(layout)\"",
                     "decoration = \"\(decoration)\"", "font = \"\(font)\""]
        var css: [String: String] = [:]
        for (key, range) in [("font-size", 14.0...24), ("line-height", 1.4...2.2), ("padding", 24...80)] {
            guard let n = reader.number(key, in: range) else { continue }
            let value = n.rounded() == n ? String(Int(n)) : String(n)
            css["--" + key] = value + (key == "line-height" ? "" : "px")
            lines.append("\(key) = \(value)")
        }
        for color in ["text", "secondary", "heading", "accent", "link", "line", "fill", "highlight",
                      "paper", "frame-start", "frame-middle", "frame-end"] {
            let key = color + "-color"
            guard let value = reader.string(key) else { continue }
            guard value.wholeMatch(of: /#[a-fA-F0-9]{6}/) != nil else {
                reader.problem(key, "\(key) 要填写 #RRGGBB 格式的颜色")
                continue
            }
            css[color == "secondary" ? "--text-2" : "--" + color] = value
            lines.append("\(key) = \"\(value)\"")
        }
        variables = css

        func asset(_ key: String) -> URL? {
            guard let path = reader.string(key), !path.isEmpty else { return nil }
            let folder = reader.table.fields[key]?.location.file?.deletingLastPathComponent()
            let url = Self.resolve(path, relativeTo: folder)
            guard !path.utf8.contains(0), (try? Self.assetData(url)) != nil else {
                reader.problem(key, "\(key) 需要可读取的 PNG 普通文件，最大 16 MiB")
                return nil
            }
            lines.append("\(key) = \(ConfigParser.quoted(url.path))")
            return url
        }
        sticker = asset("sticker")
        headerSticker = asset("header-sticker")
        toml = lines.joined(separator: "\n") + "\n"
    }

    static func resolve(_ path: String, relativeTo folder: URL?, home: URL = .homeDirectory) -> URL {
        if path.hasPrefix("~/") { return home.appending(path: String(path.dropFirst(2))).standardizedFileURL }
        return URL(filePath: path, relativeTo: folder).absoluteURL.standardizedFileURL
    }

    static func assetData(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard url.pathExtension.lowercased() == "png", values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size <= 16 << 20 else { throw CocoaError(.fileReadUnsupportedScheme) }
        let data = try Data(contentsOf: url)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil
        else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
}
