import AppKit

struct RecentConfig: Equatable, Sendable {
    var folders = 5
    var files = 10
}

struct LinkConfig: Equatable, Sendable {
    var markdown = "silk"
    var file = "system"
    var browser: URL?

    @MainActor static func application(named name: String) -> URL? {
        let target = name.lowercased().replacingOccurrences(of: #"\.app$"#, with: "", options: .regularExpression)
        return NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).first { url in
            let bundle = Bundle(url: url)
            let names = [bundle?.bundleIdentifier, bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                         url.deletingPathExtension().lastPathComponent, FileManager.default.displayName(atPath: url.path)]
            return names.compactMap { $0?.lowercased() }.contains { $0 == target || $0 == target + ".app" }
        }
    }
}

struct ImageExportConfig: Equatable, Sendable {
    var template = ""
    var format = "png"
    var builtinTemplates = true
}

struct SilkConfig: Equatable, Sendable {
    static let zoomLevels = [0.75, 0.85, 0.92, 1, 1.1, 1.2, 1.35, 1.5, 1.75, 2]
    var mode = "last"
    var appearance = "system"
    var zoom = 1.0
    var editorFontSize = 15
    var editorFont = ""
    var recent = RecentConfig()
    var link = LinkConfig()
    var imageExport = ImageExportConfig()

    @MainActor static func load(builtins: ParsedConfig, user: ParsedConfig, issues: inout [ConfigIssue]) -> SilkConfig {
        var config = SilkConfig()
        for table in builtins.tables + user.tables {
            let reader = ConfigReader(table)
            switch (table.name, table.array) {
            case ("", false):
                config.mode = reader.string("mode", choices: ["last", "read", "split", "source"]) ?? config.mode
                config.appearance = reader.string("appearance", choices: ["system", "light", "dark"]) ?? config.appearance
                if let value = reader.number("zoom") {
                    config.zoom = zoomLevels.min { abs($0 - value) < abs($1 - value) } ?? 1
                    if config.zoom != value { reader.problem("zoom", "zoom 不在可选档位中，已使用 \(config.zoom)") }
                }
                config.editorFontSize = reader.integer("editor-font-size", in: 11...28) ?? config.editorFontSize
                if let name = reader.string("editor-font") {
                    if name.isEmpty || NSFont(name: name, size: 15) != nil { config.editorFont = name }
                    else { reader.problem("editor-font", "找不到指定的字体，已使用系统等宽字体") }
                }
            case ("recent", false):
                config.recent.files = reader.integer("files", in: 0...30) ?? config.recent.files
                config.recent.folders = reader.integer("folders", in: 0...30) ?? config.recent.folders
            case ("link", false):
                config.link.markdown = reader.string("markdown", choices: ["silk", "system"]) ?? config.link.markdown
                config.link.file = reader.string("file", choices: ["system", "finder"]) ?? config.link.file
                if let name = reader.string("browser"), !name.isEmpty {
                    config.link.browser = LinkConfig.application(named: name)
                    if config.link.browser == nil { reader.problem("browser", "找不到指定的浏览器，已使用系统默认浏览器") }
                }
            case ("image-export", false):
                config.imageExport.template = reader.string("template") ?? config.imageExport.template
                config.imageExport.format = reader.string("format", choices: ["png", "jpeg"]) ?? config.imageExport.format
                config.imageExport.builtinTemplates = reader.bool("builtin-templates") ?? config.imageExport.builtinTemplates
            case ("keybind", false):
                issues.append(table.location.issue("[keybind] 将在之后的版本支持，目前已忽略"))
                continue
            default:
                issues.append(table.location.issue("未知配置表 \(table.name)"))
                continue
            }
            issues += reader.finish()
        }
        return config
    }
}

/// 每次只读一个表。未消费的键也要提示，以便发现拼写错误。诊断不回显字段值。
final class ConfigReader {
    let table: ConfigTable
    private var keys = Set<String>()
    private(set) var issues: [ConfigIssue] = []

    init(_ table: ConfigTable) { self.table = table }

    func problem(_ key: String, _ message: String) {
        issues.append((table.fields[key]?.location ?? table.location).issue(message))
    }

    func value(_ key: String) -> ConfigValue? {
        keys.insert(key)
        return table.fields[key]?.value
    }

    func string(_ key: String, choices: [String]? = nil) -> String? {
        guard let field = value(key) else { return nil }
        guard case .string(let text) = field else { problem(key, "\(key) 要填写文字"); return nil }
        if let choices, !choices.contains(text) {
            problem(key, "\(key) 只能是 " + choices.joined(separator: "、"))
            return nil
        }
        return text
    }

    func bool(_ key: String) -> Bool? {
        guard let field = value(key) else { return nil }
        guard case .bool(let result) = field else { problem(key, "\(key) 只能是 true 或 false"); return nil }
        return result
    }

    func integer(_ key: String, in range: ClosedRange<Int>) -> Int? {
        guard let field = value(key) else { return nil }
        guard case .integer(let n) = field, range.contains(n) else {
            problem(key, "\(key) 只能是 \(range.lowerBound)–\(range.upperBound) 的整数")
            return nil
        }
        return n
    }

    func number(_ key: String, in range: ClosedRange<Double>? = nil) -> Double? {
        guard let field = value(key) else { return nil }
        let result: Double
        switch field {
        case .integer(let n): result = Double(n)
        case .decimal(let n): result = n
        default: problem(key, "\(key) 要填写数字"); return nil
        }
        if let range, !range.contains(result) {
            problem(key, "\(key) 取值范围是 \(range.lowerBound)–\(range.upperBound)")
            return nil
        }
        return result
    }

    func finish() -> [ConfigIssue] {
        let unknown = table.fields.filter { !keys.contains($0.key) }.sorted { $0.value.location.line < $1.value.location.line }
        return issues + unknown.map { $0.value.location.issue("未知配置项 \($0.key)") }
    }
}
