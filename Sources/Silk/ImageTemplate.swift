import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 模板只提供排版选项和受限的 CSS 变量。文件路径不参与序列化。
struct ImageTemplate: Decodable, Sendable {
    fileprivate struct Configuration: Codable, Sendable {
        var id, name: String
        let order: Int?
        let layout, decoration, font: String?
        let fontSize, lineHeight, padding: Double?
        let colors: [String: String]?
        var sticker, headerSticker: String?
    }

    fileprivate let configuration: Configuration
    fileprivate(set) var directory = ImageTemplateLibrary.standard.directory
    var id: String { configuration.id }
    var name: String { configuration.name }
    var order: Int? { configuration.order }
    var layout: String { configuration.layout ?? "plain" }
    var decoration: String { configuration.decoration ?? "none" }
    var font: String { configuration.font ?? "sans" }
    var sticker: String? { configuration.sticker }
    var headerSticker: String? { configuration.headerSticker }
    var assets: [String] { [sticker, headerSticker].compactMap(\.self) }
    let variables: [String: String]

    private static let colorKeys = [
        "text": "--text", "secondary": "--text-2", "heading": "--heading", "accent": "--accent",
        "link": "--link", "line": "--line", "fill": "--fill", "highlight": "--highlight",
        "paper": "--paper", "frameStart": "--frame-start", "frameMiddle": "--frame-middle", "frameEnd": "--frame-end",
    ]

    init(from decoder: any Decoder) throws {
        let config = try Configuration(from: decoder)
        func check(_ valid: Bool, _ field: String) throws {
            if !valid { throw TemplateError("请检查 \(field) 字段") }
        }
        try check(config.id.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil, "id")
        try check(config.name.contains { !$0.isWhitespace }, "name")
        if let value = config.layout { try check(["plain", "card", "report"].contains(value), "layout") }
        if let value = config.decoration { try check(["none", "mist", "hills", "band"].contains(value), "decoration") }
        if let value = config.font { try check(["sans", "serif"].contains(value), "font") }
        if let value = config.sticker { try check(ImageTemplateLibrary.isPNGName(value), "sticker") }
        if let value = config.headerSticker { try check(ImageTemplateLibrary.isPNGName(value), "headerSticker") }

        var css: [String: String] = [:]
        for (key, value) in config.colors ?? [:] {
            guard let variable = Self.colorKeys[key] else { throw TemplateError("未知颜色字段 colors.\(key)") }
            try check(value.wholeMatch(of: /#[a-fA-F0-9]{6}/) != nil, "colors.\(key)")
            css[variable] = value
        }
        if let size = config.fontSize {
            try check((14...24).contains(size), "fontSize")
            css["--font-size"] = String(format: "%gpx", size)
        }
        if let lineHeight = config.lineHeight {
            try check((1.4...2.2).contains(lineHeight), "lineHeight")
            css["--line-height"] = String(lineHeight)
        }
        if let padding = config.padding {
            try check((24...80).contains(padding), "padding")
            css["--padding"] = String(format: "%gpx", padding)
        }
        configuration = config
        variables = css
    }
}

private struct TemplateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct ImageTemplateLibrary: Sendable {
    let bundled: URL
    let directory: URL

    static let standard = ImageTemplateLibrary(
        bundled: Bundle.main.url(forResource: "Templates", withExtension: nil)
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: "Templates", directoryHint: .isDirectory),
        directory: URL.applicationSupportDirectory.appending(path: "Silk/Templates", directoryHint: .isDirectory)
    )

    /// 相同 id 的个人模板覆盖内置模板。同一目录的重复项按文件名取第一份，列出其余文件。
    func load() -> (templates: [ImageTemplate], issues: [String]) {
        var templates: [String: ImageTemplate] = [:]
        var issues: [String] = []
        for folder in [bundled, directory] {
            var ids = Set<String>()
            let files: [URL]
            do {
                files = try FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: .skipsHiddenFiles
                )
            } catch {
                let failure = error as NSError
                if folder == directory, failure.domain == NSCocoaErrorDomain, failure.code == NSFileReadNoSuchFileError { continue }
                issues.append("\(folder.lastPathComponent) · \(error.localizedDescription)")
                continue
            }
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension.lowercased() == "json" {
                do {
                    let data = try Self.read(file, limit: 128 << 10)
                    var template = try JSONDecoder().decode(ImageTemplate.self, from: data)
                    template.directory = folder
                    for asset in template.assets { _ = try Self.assetData(asset, in: folder) }
                    guard ids.insert(template.id).inserted else { throw TemplateError("重复的 id · \(template.id)") }
                    templates[template.id] = template
                } catch {
                    issues.append("\(file.lastPathComponent) · \(error.localizedDescription)")
                }
            }
        }
        return (templates.values.sorted {
            ($0.order ?? 100, $0.name, $0.id) < ($1.order ?? 100, $1.name, $1.id)
        }, issues)
    }

    fileprivate static func isPNGName(_ name: String) -> Bool {
        name.wholeMatch(of: /[^\/\\:\p{Cc}]+\.[pP][nN][gG]/) != nil && !name.contains("..")
    }

    static func assetData(_ filename: String, in directory: URL) throws -> Data {
        guard isPNGName(filename) else { throw TemplateError("贴纸必须是同目录的 PNG 文件") }
        let data = try read(directory.appending(path: filename), limit: 16 << 20)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil
        else { throw TemplateError("无效的 PNG · \(filename)") }
        return data
    }

    private static func read(_ file: URL, limit: Int) throws -> Data {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size <= limit else { throw TemplateError("文件过大或不是普通文件 · \(file.lastPathComponent)") }
        return try Data(contentsOf: file)
    }

    /// 副本用独立 id 和贴纸。写入失败时只撤回本次创建的贴纸。
    func makeCopy(of template: ImageTemplate) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let existing = load().templates
        var copy = template.configuration
        var number = 1
        var file: URL
        var png: URL
        var headerPNG: URL
        repeat {
            copy.id = "\(template.id.prefix(80))-copy" + (number == 1 ? "" : "-\(number)")
            copy.name = template.name + " 副本" + (number == 1 ? "" : " \(number)")
            file = directory.appending(path: copy.id + ".json")
            png = directory.appending(path: copy.id + ".png")
            headerPNG = directory.appending(path: copy.id + "-header.png")
            number += 1
        } while existing.contains { $0.id == copy.id || $0.name == copy.name }
            || [file, png, headerPNG].contains { manager.fileExists(atPath: $0.path) }

        var written: [URL] = []
        do {
            for (name, target, keyPath) in [(template.sticker, png, \ImageTemplate.Configuration.sticker),
                                            (template.headerSticker, headerPNG, \ImageTemplate.Configuration.headerSticker)] {
                guard let name else { continue }
                let data = try Self.assetData(name, in: template.directory)
                try data.write(to: target, options: .withoutOverwriting)
                written.append(target)
                copy[keyPath: keyPath] = target.lastPathComponent
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(copy).write(to: file, options: .withoutOverwriting)
            return file
        } catch {
            for url in written { try? manager.removeItem(at: url) }
            throw error
        }
    }
}
