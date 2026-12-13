import AppKit

struct RecentConfig: Equatable, Sendable { var folders = 5; var files = 10 }
struct ImageExportConfig: Equatable, Sendable { var template = ""; var format = "png"; var builtinTemplates = true }
struct PDFExportConfig: Equatable, Sendable { static let standardTemplate = "标准"; var template = ""; var page = "long" }

struct LinkConfig: Equatable, Sendable {
    enum Destination: Equatable { case silk, system, finder, browser(URL) }
    var markdown = "silk", file = "system", browser: URL?

    @MainActor static func application(named name: String) -> URL? {
        let lower = name.lowercased(), target = lower.hasSuffix(".app") ? String(lower.dropLast(4)) : lower
        return NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).first { url in
            let b = Bundle(url: url)
            return [b?.bundleIdentifier, b?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                    url.deletingPathExtension().lastPathComponent, FileManager.default.displayName(atPath: url.path)]
                .compactMap { $0?.lowercased() }.contains { $0 == target || $0 == target + ".app" }
        }
    }

    func destination(for url: URL, directory: Bool = false) -> Destination {
        if url.isFileURL || url.scheme == "silk-file" {
            if directory { return .finder }
            return MarkdownFiles.isMarkdown(url) ? (markdown == "silk" ? .silk : .system) : (file == "finder" ? .finder : .system)
        }
        return browser.flatMap { ["http", "https"].contains(url.scheme?.lowercased()) ? .browser($0) : nil } ?? .system
    }
}

struct SilkConfig: Equatable, Sendable {
    static let zoomLevels = [0.75, 0.85, 0.92, 1, 1.1, 1.2, 1.35, 1.5, 1.75, 2]
    var mode = "last", appearance = "system", zoom = 1.0, editorFontSize = 15, editorFont = ""
    var ai = AIConfig(), recent = RecentConfig(), link = LinkConfig()
    var templates: [ImageTemplate] = [], imageExport = ImageExportConfig(), pdfExport = PDFExportConfig()

    @MainActor static func load(builtins: ParsedConfig, user: ParsedConfig, issues: inout [ConfigIssue]) -> SilkConfig {
        var c = SilkConfig(), pdfLoc: ConfigLocation?
        for table in builtins.tables + user.tables {
            let r = ConfigReader(table)
            switch (table.name, table.array) {
            case ("", false):
                c.mode = r.string("mode", choices: ["last", "read", "split", "source"]) ?? c.mode
                c.appearance = r.string("appearance", choices: ["system", "light", "dark"]) ?? c.appearance
                if let v = r.number("zoom") { c.zoom = zoomLevels.min { abs($0 - v) < abs($1 - v) } ?? 1; if c.zoom != v { r.problem("zoom", "zoom 不在可选档位中，已使用 \(c.zoom)") } }
                c.editorFontSize = r.integer("editor-font-size", in: 11...28) ?? c.editorFontSize
                if let name = r.string("editor-font") { if name.isEmpty || NSFont(name: name, size: 15) != nil { c.editorFont = name } else { r.problem("editor-font", "找不到指定的字体，已使用系统等宽字体") } }
            case ("recent", false):
                c.recent.files = r.integer("files", in: 0...30) ?? c.recent.files; c.recent.folders = r.integer("folders", in: 0...30) ?? c.recent.folders
            case ("link", false):
                c.link.markdown = r.string("markdown", choices: ["silk", "system"]) ?? c.link.markdown
                c.link.file = r.string("file", choices: ["system", "finder"]) ?? c.link.file
                if let name = r.string("browser"), !name.isEmpty { c.link.browser = LinkConfig.application(named: name); if c.link.browser == nil { r.problem("browser", "找不到指定的浏览器，已使用系统默认浏览器") } }
            case ("image-export", false):
                c.imageExport.template = r.string("template") ?? c.imageExport.template
                c.imageExport.format = r.string("format", choices: ["png", "jpeg"]) ?? c.imageExport.format
                c.imageExport.builtinTemplates = r.bool("builtin-templates") ?? c.imageExport.builtinTemplates
            case ("pdf-export", false):
                if let name = r.string("template") { c.pdfExport.template = name; pdfLoc = table.fields["template"]?.location }
                c.pdfExport.page = r.string("page", choices: ["long", "a4"]) ?? c.pdfExport.page
            case ("ai", false):
                c.ai.defaultProvider = r.string("default-provider") ?? c.ai.defaultProvider
                if let p = r.string("system-prompt") { let t = p.trimmingCharacters(in: .whitespacesAndNewlines); c.ai.systemPrompt = t.isEmpty ? AIPrompt.defaultSystemPrompt : t }
                c.ai.contextLimit = r.integer("context-limit", in: 0...1_000_000) ?? c.ai.contextLimit
                _ = r.value("builtin-actions"); _ = r.value("builtin-styles")
            case ("image-template", true), ("ai.provider", true), ("ai.action", true), ("ai.style", true): continue
            case ("keybind", false): issues.append(table.location.issue("[keybind] 将在之后的版本支持，目前已忽略")); continue
            default: issues.append(table.location.issue("未知配置表 \(table.name)")); continue
            }
            issues += r.finish()
        }
        c.templates = merge("image-template", builtins: c.imageExport.builtinTemplates ? builtins : ParsedConfig(), user: user, issues: &issues, decode: ImageTemplate.init)
        let pdfName = c.pdfExport.template
        if let pdfLoc, !pdfName.isEmpty, pdfName != PDFExportConfig.standardTemplate, !c.templates.contains(where: { $0.name == pdfName }) {
            issues.append(pdfLoc.issue("找不到 [pdf-export] template 指定的模板，已改用「标准」")); c.pdfExport.template = PDFExportConfig.standardTemplate
        }
        c.ai.load(user: user, issues: &issues); return c
    }

    static func merge<Item>(_ section: String, builtins: ParsedConfig, user: ParsedConfig, issues: inout [ConfigIssue], decode: (String, ConfigReader) -> Item) -> [Item] {
        var names: [String] = [], byName: [String: ConfigTable] = [:]
        for source in [builtins, user] {
            var seen = Set<String>()
            for table in source.tables where table.array && table.name == section {
                let loc = table.fields["name"]?.location ?? table.location
                guard case .string(let name) = table.fields["name"]?.value, name.contains(where: { !$0.isWhitespace }) else { issues.append(loc.issue("[[\(section)]] 必须填写 name")); continue }
                guard seen.insert(name).inserted else { issues.append(loc.issue("[[\(section)]] 名称重复，已保留第一项")); continue }
                if byName[name] == nil { names.append(name) }
                var merged = table; merged.fields = (byName[name]?.fields ?? [:]).merging(table.fields) { _, new in new }; byName[name] = merged
            }
        }
        return names.compactMap { name in
            guard let table = byName[name] else { return nil }
            let r = ConfigReader(table); _ = r.value("name"); if r.bool("enabled") == false { return nil }
            let item = decode(name, r), errors = r.finish(); issues += errors; return errors.isEmpty ? item : nil
        }
    }
}

final class ConfigReader {
    let table: ConfigTable
    private var keys = Set<String>()
    private(set) var issues: [ConfigIssue] = []
    init(_ table: ConfigTable) { self.table = table }
    func problem(_ key: String, _ msg: String) { issues.append((table.fields[key]?.location ?? table.location).issue(msg)) }
    func value(_ key: String) -> ConfigValue? { keys.insert(key); return table.fields[key]?.value }

    func string(_ key: String, choices: [String]? = nil) -> String? {
        guard let f = value(key) else { return nil }
        guard case .string(let t) = f else { problem(key, "\(key) 要填写文字"); return nil }
        if let choices, !choices.contains(t) { problem(key, "\(key) 只能是 " + choices.joined(separator: "、")); return nil }
        return t
    }
    func required(_ key: String) -> String {
        if table.fields[key] == nil { problem(key, "[[\(table.name)]] 必须填写 \(key)") }
        else if let v = string(key) { if v.contains(where: { !$0.isWhitespace }) { return v }; problem(key, "\(key) 不能为空白") }
        return ""
    }
    func bool(_ key: String) -> Bool? {
        guard let f = value(key) else { return nil }
        guard case .bool(let b) = f else { problem(key, "\(key) 只能是 true 或 false"); return nil }; return b
    }
    func integer(_ key: String, in range: ClosedRange<Int>) -> Int? {
        guard let f = value(key) else { return nil }
        guard case .integer(let n) = f, range.contains(n) else { problem(key, "\(key) 只能是 \(range.lowerBound)–\(range.upperBound) 的整数"); return nil }; return n
    }
    func number(_ key: String, in range: ClosedRange<Double>? = nil) -> Double? {
        guard let f = value(key) else { return nil }
        let n: Double
        switch f { case .integer(let v): n = Double(v); case .decimal(let v): n = v; default: problem(key, "\(key) 要填写数字"); return nil }
        if let range, !range.contains(n) { problem(key, "\(key) 取值范围是 \(range.lowerBound)–\(range.upperBound)"); return nil }; return n
    }
    func finish() -> [ConfigIssue] {
        issues + table.fields.filter { !keys.contains($0.key) }.sorted { $0.value.location.line < $1.value.location.line }.map { $0.value.location.issue("未知配置项 \($0.key)") }
    }
}

extension ConfigParser {
    static func quoted(_ text: String) -> String {
        var out = "\""
        for s in text.unicodeScalars {
            switch s {
            case "\"": out += "\\\""; case "\\": out += "\\\\"; case "\n": out += "\\n"; case "\r": out += "\\r"; case "\t": out += "\\t"
            case "\u{0}"..."\u{1f}", "\u{7f}": out += String(format: "\\u%04X", s.value)
            default: out.unicodeScalars.append(s)
            }
        }
        return out + "\""
    }
}

struct AIProvider: Equatable, Sendable {
    enum ProtocolKind: String, Sendable { case openai, anthropic }
    var name: String, kind: ProtocolKind, baseURL: String, apiKey = "", model: String, maxTokens = 16000, temperature: Double? = nil, timeout = 180
    var host: String { AIClient.endpoint(baseURL, protocol: kind)?.host ?? "" }
}

struct AIConfig: Equatable, Sendable {
    var defaultProvider = "", systemPrompt = AIPrompt.defaultSystemPrompt, contextLimit = 20000, providers: [AIProvider] = []
    func providerIndex(preferred name: String?) -> Int? { providers.firstIndex { $0.name == name } ?? providers.firstIndex { $0.name == defaultProvider } ?? providers.indices.first }

    mutating func load(user: ParsedConfig, issues: inout [ConfigIssue]) {
        var seen = Set<String>()
        for table in user.tables where table.name == "ai.provider" && table.array {
            let r = ConfigReader(table), name = r.required("name")
            if !name.isEmpty && !seen.insert(name).inserted { r.problem("name", "模型名称重复，已保留第一项") }
            let raw = r.required("protocol"), kind = AIProvider.ProtocolKind(rawValue: raw)
            if kind == nil && !raw.isEmpty { r.problem("protocol", "protocol 只能是 openai、anthropic") }
            let base = r.required("base-url")
            if !base.isEmpty, let kind, AIClient.endpoint(base, protocol: kind) == nil { r.problem("base-url", "base-url 必须以 https:// 开头（本机地址除外）") }
            let model = r.required("model"), key = r.string("api-key") ?? ""
            if key.hasPrefix("env:"), !EnvironmentValue.isValidName(String(key.dropFirst(4))) { r.problem("api-key", "env: 后请填写合法的环境变量名") }
            else if key.contains(where: \.isNewline) { r.problem("api-key", "api-key 不能换行") }
            let tokens = r.integer("max-tokens", in: 256...200000) ?? 16000, timeout = r.integer("timeout", in: 10...1800) ?? 180
            var temp: Double?
            if kind == .anthropic, let f = table.fields["temperature"] { _ = r.value("temperature"); issues.append(f.location.issue("anthropic 协议不支持 temperature，已忽略")) }
            else { temp = r.number("temperature", in: 0...2) }
            let errors = r.finish(); issues += errors
            guard errors.isEmpty, let kind else { continue }
            providers.append(AIProvider(name: name, kind: kind, baseURL: base, apiKey: key, model: model, maxTokens: tokens, temperature: temp, timeout: timeout))
        }
        if !defaultProvider.isEmpty && !providers.contains(where: { $0.name == defaultProvider }) {
            if let f = user.tables.first(where: { $0.name == "ai" })?.fields["default-provider"] { issues.append(f.location.issue("找不到 default-provider 指定的模型，已改用第一个模型")) }
            defaultProvider = providers.first?.name ?? ""
        }
    }
}
