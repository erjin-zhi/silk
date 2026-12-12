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

struct PDFExportConfig: Equatable, Sendable {
    static let standardTemplate = "标准"
    var template = ""
    var page = "long"
}

struct SilkConfig: Equatable, Sendable {
    static let zoomLevels = [0.75, 0.85, 0.92, 1, 1.1, 1.2, 1.35, 1.5, 1.75, 2]
    var mode = "last"
    var appearance = "system"
    var zoom = 1.0
    var editorFontSize = 15
    var editorFont = ""
    var ai = AIConfig()
    var recent = RecentConfig()
    var link = LinkConfig()
    var templates: [ImageTemplate] = []
    var imageExport = ImageExportConfig()
    var pdfExport = PDFExportConfig()

    @MainActor static func load(builtins: ParsedConfig, user: ParsedConfig, issues: inout [ConfigIssue]) -> SilkConfig {
        var config = SilkConfig()
        var pdfTemplateLocation: ConfigLocation?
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
            case ("pdf-export", false):
                if let name = reader.string("template") {
                    config.pdfExport.template = name
                    pdfTemplateLocation = table.fields["template"]?.location
                }
                config.pdfExport.page = reader.string("page", choices: ["long", "a4"]) ?? config.pdfExport.page
            case ("ai", false):
                config.ai.defaultProvider = reader.string("default-provider") ?? config.ai.defaultProvider
                config.ai.builtinActions = reader.bool("builtin-actions") ?? config.ai.builtinActions
                config.ai.builtinStyles = reader.bool("builtin-styles") ?? config.ai.builtinStyles
            case ("image-template", true), ("ai.provider", true), ("ai.action", true), ("ai.style", true): continue
            case ("keybind", false):
                issues.append(table.location.issue("[keybind] 将在之后的版本支持，目前已忽略"))
                continue
            default:
                issues.append(table.location.issue("未知配置表 \(table.name)"))
                continue
            }
            issues += reader.finish()
        }
        config.templates = merge("image-template", builtins: config.imageExport.builtinTemplates ? builtins : ParsedConfig(),
                                 user: user, issues: &issues, decode: ImageTemplate.init)
        let name = config.pdfExport.template
        if let pdfTemplateLocation, !name.isEmpty, name != PDFExportConfig.standardTemplate,
           !config.templates.contains(where: { $0.name == name }) {
            issues.append(pdfTemplateLocation.issue("找不到 [pdf-export] template 指定的模板，已改用「标准」"))
            config.pdfExport.template = PDFExportConfig.standardTemplate
        }
        config.ai.load(builtins: builtins, user: user, issues: &issues)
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

    func required(_ key: String) -> String {
        if table.fields[key] == nil {
            problem(key, "[[\(table.name)]] 必须填写 \(key)")
        } else if let value = string(key) {
            if value.contains(where: { !$0.isWhitespace }) { return value }
            problem(key, "\(key) 不能为空白")
        }
        return ""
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

extension SilkConfig {
    /// 按名称覆盖单个字段，字段位置随值一起保留，避免用户覆盖颜色时改变内置贴纸的相对路径。
    static func merge<Item>(_ section: String, builtins: ParsedConfig, user: ParsedConfig,
                            issues: inout [ConfigIssue], decode: (String, ConfigReader) -> Item) -> [Item] {
        var names: [String] = []
        var byName: [String: ConfigTable] = [:]
        for source in [builtins, user] {
            var seen = Set<String>()
            for table in source.tables where table.array && table.name == section {
                let location = table.fields["name"]?.location ?? table.location
                guard case .string(let name) = table.fields["name"]?.value, name.contains(where: { !$0.isWhitespace }) else {
                    issues.append(location.issue("[[\(section)]] 必须填写 name"))
                    continue
                }
                guard seen.insert(name).inserted else {
                    issues.append(location.issue("[[\(section)]] 名称重复，已保留第一项"))
                    continue
                }
                if byName[name] == nil { names.append(name) }
                var merged = table
                merged.fields = (byName[name]?.fields ?? [:]).merging(table.fields) { _, new in new }
                byName[name] = merged
            }
        }
        return names.compactMap { name in
            guard let table = byName[name] else { return nil }
            let reader = ConfigReader(table)
            _ = reader.value("name")
            if reader.bool("enabled") == false { return nil }
            let item = decode(name, reader)
            let errors = reader.finish()
            issues += errors
            return errors.isEmpty ? item : nil
        }
    }
}

extension ConfigParser {
    static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case "\u{0}"..."\u{1f}", "\u{7f}": result += String(format: "\\u%04X", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }
}

struct AIProvider: Equatable, Sendable {
    enum ProtocolKind: String, Sendable { case openai, anthropic }
    var name: String
    var kind: ProtocolKind
    var baseURL: String
    var apiKey = ""
    var model: String
    var maxTokens = 16000
    var temperature: Double?
    var timeout = 180

    var host: String { AIClient.endpoint(baseURL, protocol: kind)?.host ?? "" }
}

struct AIPreset: Equatable, Sendable {
    var name: String
    var prompt: String
    var hint = ""
    var keybind: String?
    var keyLocation: ConfigLocation?

    static func decode(_ name: String, _ reader: ConfigReader) -> AIPreset {
        let prompt = reader.required("prompt")
        if prompt.utf8.count > 64 * 1024 { reader.problem("prompt", "prompt 不能超过 64 KiB") }
        var preset = AIPreset(name: name, prompt: prompt, hint: reader.string("hint") ?? "")
        if reader.table.name == "ai.action" {
            preset.keybind = reader.string("keybind")
            preset.keyLocation = reader.table.fields["keybind"]?.location
        }
        return preset
    }
}

struct AIConfig: Equatable, Sendable {
    var defaultProvider = ""
    var builtinActions = true
    var builtinStyles = true
    var providers: [AIProvider] = []
    var actions: [AIPreset] = []
    var styles: [AIPreset] = []
    var bindings: [String: Keybind] = [:]
    // 也记录隐藏或校验失败的方向，避免「存为方向」追加一个会被忽略的重名段落。
    var actionNames = Set<String>()

    /// 菜单的发送提示和表单使用同一份选择顺序，避免记住的模型和配置默认值指向不同站点。
    func providerIndex(preferred name: String?) -> Int? {
        providers.firstIndex { $0.name == name }
            ?? providers.firstIndex { $0.name == defaultProvider }
            ?? providers.indices.first
    }

    @MainActor mutating func load(builtins: ParsedConfig, user: ParsedConfig, issues: inout [ConfigIssue]) {
        var seen = Set<String>()
        for table in user.tables where table.name == "ai.provider" && table.array {
            let reader = ConfigReader(table)
            let name = reader.required("name")
            if !name.isEmpty && !seen.insert(name).inserted {
                reader.problem("name", "模型名称重复，已保留第一项")
            }
            let rawProtocol = reader.required("protocol")
            let kind = AIProvider.ProtocolKind(rawValue: rawProtocol)
            if kind == nil && !rawProtocol.isEmpty {
                reader.problem("protocol", "protocol 只能是 openai、anthropic")
            }
            let base = reader.required("base-url")
            if !base.isEmpty, let kind, AIClient.endpoint(base, protocol: kind) == nil {
                reader.problem("base-url", "base-url 必须以 https:// 开头（本机地址除外）")
            }
            let model = reader.required("model")
            let key = reader.string("api-key") ?? ""
            if key.hasPrefix("env:"), !EnvironmentValue.isValidName(String(key.dropFirst(4))) {
                reader.problem("api-key", "env: 后请填写合法的环境变量名")
            } else if key.contains(where: \.isNewline) {
                reader.problem("api-key", "api-key 不能换行")
            }
            let tokens = reader.integer("max-tokens", in: 256...200000) ?? 16000
            let timeout = reader.integer("timeout", in: 10...1800) ?? 180
            var temperature: Double?
            if kind == .anthropic, let field = table.fields["temperature"] {
                _ = reader.value("temperature")
                issues.append(field.location.issue("anthropic 协议不支持 temperature，已忽略"))
            } else {
                temperature = reader.number("temperature", in: 0...2)
            }
            let errors = reader.finish()
            issues += errors
            guard errors.isEmpty, let kind else { continue }
            providers.append(AIProvider(name: name, kind: kind, baseURL: base, apiKey: key, model: model,
                                        maxTokens: tokens, temperature: temperature, timeout: timeout))
        }
        if !defaultProvider.isEmpty && !providers.contains(where: { $0.name == defaultProvider }) {
            if let field = user.tables.first(where: { $0.name == "ai" })?.fields["default-provider"] {
                issues.append(field.location.issue("找不到 default-provider 指定的模型，已改用第一个模型"))
            }
            defaultProvider = providers.first?.name ?? ""
        }
        actions = SilkConfig.merge("ai.action", builtins: builtinActions ? builtins : ParsedConfig(),
                                   user: user, issues: &issues, decode: AIPreset.decode)
        styles = SilkConfig.merge("ai.style", builtins: builtinStyles ? builtins : ParsedConfig(),
                                  user: user, issues: &issues, decode: AIPreset.decode)
        for table in (builtinActions ? builtins.tables : []) + user.tables where table.name == "ai.action" {
            if case .string(let name) = table.fields["name"]?.value { actionNames.insert(name) }
        }
        bindings = Keybind.resolve(actions.compactMap { preset in
            guard let key = preset.keybind, let location = preset.keyLocation else { return nil }
            return (preset.name, key, location)
        }, in: NSApp?.mainMenu, issues: &issues)
    }
}
