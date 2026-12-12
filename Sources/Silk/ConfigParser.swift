import Foundation

struct ConfigLocation: Equatable, Sendable {
    var file: URL?
    var line: Int

    func issue(_ message: String) -> ConfigIssue {
        ConfigIssue(location: self, message: message)
    }
}

struct ConfigIssue: Equatable, Sendable {
    var location: ConfigLocation
    var message: String
}

enum ConfigValue: Equatable, Sendable {
    case string(String), strings([String]), integer(Int), decimal(Double), bool(Bool)
}

struct ConfigField: Equatable, Sendable {
    var value: ConfigValue
    var location: ConfigLocation
}

struct ConfigTable: Equatable, Sendable {
    var name: String
    var array: Bool
    var location: ConfigLocation
    var fields: [String: ConfigField] = [:]
}

struct ParsedConfig: Equatable, Sendable {
    var tables: [ConfigTable] = []
    var issues: [ConfigIssue] = []
    var fatal = false
}

/// 只接受 Silk 用到的 TOML 子集。按 Unicode 标量扫描，避免组合字符影响引号和换行的判断。
struct ConfigParser {
    static func parse(_ text: String, file: URL? = nil) -> ParsedConfig {
        var parser = ConfigParser(input: ArraySlice(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars))
        return parser.read(file: file)
    }

    private var input: ArraySlice<Unicode.Scalar>
    private var line = 1

    private enum Problem: Error {
        case invalid(String)
        case unclosed
        static let unsupported = Problem.invalid("暂不支持这种写法")
    }

    private mutating func read(file: URL?) -> ParsedConfig {
        _ = take("\u{FEFF}")
        let root = ConfigTable(name: "", array: false, location: .init(file: file, line: 1))
        var result = ParsedConfig(tables: [root])
        var tables = Set<String>(), arrays = Set<String>(), values = Set<String>()
        var ignoring = false

        while !input.isEmpty {
            spaces()
            let location = ConfigLocation(file: file, line: line)
            do {
                if take("[") {
                    // 表头损坏时，后续键不能意外落入上一个表。
                    ignoring = true
                    let table = try header(at: location)
                    let name = table.name
                    let parent = String(name.prefix { $0 != "." })
                    if values.contains(parent) || values.contains(name) || tables.contains(name)
                        || (arrays.contains(name) && !table.array) {
                        throw Problem.invalid("表 \(name) 重复定义，已保留第一次的设置")
                    }
                    if parent != name && arrays.contains(parent) { throw Problem.unsupported }
                    if table.array {
                        guard !tables.union(arrays).contains(where: { $0.hasPrefix(name + ".") }) else {
                            throw Problem.unsupported
                        }
                        arrays.insert(name)
                    } else {
                        tables.insert(name)
                    }
                    result.tables.append(table)
                    ignoring = false
                } else if !ignoring && input.first != "#" && input.first != "\n" && !input.isEmpty {
                    let key = try bareKey()
                    spaces()
                    if input.first == "." { throw Problem.unsupported }
                    guard take("=") else { throw Problem.invalid("配置项缺少 =") }
                    spaces()
                    let value = try value(for: key)
                    try endOfLine()
                    let index = result.tables.count - 1
                    let name = result.tables[index].name
                    let path = name.isEmpty ? key : name + "." + key
                    guard result.tables[index].fields[key] == nil, !tables.contains(path), !arrays.contains(path) else {
                        throw Problem.invalid("配置项 \(key) 重复，已保留第一次的设置")
                    }
                    if !result.tables[index].array { values.insert(path) }
                    result.tables[index].fields[key] = ConfigField(value: value, location: location)
                } else if !ignoring {
                    try endOfLine()
                }
            } catch Problem.invalid(let message) {
                result.issues.append(location.issue(message))
            } catch {
                result.issues.append(location.issue("多行字符串没有闭合，请补上结尾的三个引号"))
                result.tables.removeAll()
                result.fatal = true
                return result
            }
            input = input.drop { $0 != "\n" }
            _ = take("\n")
        }
        return result
    }

    private mutating func header(at location: ConfigLocation) throws -> ConfigTable {
        let array = take("[")
        spaces()
        var name = try bareKey()
        spaces()
        if take(".") {
            spaces()
            name += "." + (try bareKey())
            spaces()
        }
        if input.first == "." { throw Problem.unsupported }
        guard take("]"), !array || take("]") else { throw Problem.invalid("表头缺少右方括号") }
        try endOfLine()
        return ConfigTable(name: name, array: array, location: location)
    }

    private mutating func bareKey() throws -> String {
        let key = input.prefix { scalar in
            switch scalar.value {
            case 65...90, 97...122, 48...57, 45, 95: true
            default: false
            }
        }
        guard !key.isEmpty else { throw Problem.unsupported }
        input.removeFirst(key.count)
        return String(String.UnicodeScalarView(key))
    }

    private mutating func value(for key: String) throws -> ConfigValue {
        if input.first == "\"" || input.first == "'" { return .string(try string()) }
        if take("[") {
            var values: [String] = []
            spaces()
            while !take("]") {
                guard input.first == "\"" || input.first == "'" else { throw Problem.unsupported }
                values.append(try string(inArray: true))
                spaces()
                if take("]") { break }
                guard take(",") else { throw Problem.unsupported }
                spaces()
            }
            return .strings(values)
        }
        let raw = input.prefix { $0 != " " && $0 != "\t" && $0 != "#" && $0 != "\n" }
        let token = String(String.UnicodeScalarView(raw))
        input.removeFirst(raw.count)
        switch token {
        case "true": return .bool(true)
        case "false": return .bool(false)
        case "": throw Problem.invalid("等号后面缺少配置值")
        default:
            if token.wholeMatch(of: /[+-]?(0|[1-9][0-9]*)/) != nil, let number = Int(token) {
                return .integer(number)
            }
            if token.wholeMatch(of: /[+-]?(0|[1-9][0-9]*)\.[0-9]+/) != nil, let number = Double(token), number.isFinite {
                return .decimal(number)
            }
            // 不在提示里回显原文，尤其是没有加引号的 API Key。
            if token.first?.isLetter == true && !["nan", "inf"].contains(token) {
                throw Problem.invalid(key == "mode" ? "文字要加引号，例如 mode = \"split\"" : "文字要加引号")
            }
            throw Problem.unsupported
        }
    }

    private mutating func string(inArray: Bool = false) throws -> String {
        let quote = input.removeFirst()
        let multi = input.starts(with: [quote, quote])
        if multi {
            guard !inArray else { throw Problem.unsupported }
            input.removeFirst(2)
            _ = take("\n")
        }
        var text = String.UnicodeScalarView()
        var invalid = false
        while let scalar = input.first {
            if take(quote) {
                if multi {
                    if !input.starts(with: [quote, quote]) {
                        text.append(quote)
                        continue
                    }
                    input.removeFirst(2)
                    // 多行字符串末尾允许额外的一到两个同种引号。
                    for _ in 0..<2 where take(quote) { text.append(quote) }
                }
                if invalid { throw Problem.unsupported }
                return String(text)
            }
            if scalar == "\n" && !multi { break }
            if quote == "\"" && take("\\") {
                if multi {
                    let start = input.startIndex
                    spaces()
                    if take("\n") {
                        spaces()
                        while take("\n") { spaces() }
                        continue
                    }
                    if input.startIndex != start { invalid = true; continue }
                }
                // 遇到不支持的转义也要先读到结尾，避免把多行内容当作配置。
                if let escaped = escape() { text.append(escaped) } else { invalid = true }
            } else {
                if isControl(scalar) && scalar != "\n" { invalid = true }
                text.append(scalar)
                _ = take(scalar)
            }
        }
        if multi { throw Problem.unclosed }
        throw Problem.invalid("字符串缺少结尾的引号")
    }

    private mutating func escape() -> Unicode.Scalar? {
        guard let next = input.first, next != "\n" else { return nil }
        input.removeFirst()
        switch next {
        case "\"", "\\": return next
        case "n": return "\n"
        case "r": return "\r"
        case "t": return "\t"
        case "u":
            let digits = String(String.UnicodeScalarView(input.prefix(4)))
            guard digits.wholeMatch(of: /[0-9A-Fa-f]{4}/) != nil, let code = UInt32(digits, radix: 16) else { return nil }
            input.removeFirst(4)
            return Unicode.Scalar(code)
        default: return nil
        }
    }

    private mutating func take(_ scalar: Unicode.Scalar) -> Bool {
        guard input.first == scalar else { return false }
        input.removeFirst()
        if scalar == "\n" { line += 1 }
        return true
    }

    private mutating func spaces() {
        input = input.drop { $0 == " " || $0 == "\t" }
    }

    private func isControl(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value < 32 && scalar != "\t") || scalar.value == 127
    }

    private mutating func endOfLine() throws {
        spaces()
        if take("#") {
            guard !input.prefix(while: { $0 != "\n" }).contains(where: isControl) else { throw Problem.unsupported }
        } else if !input.isEmpty && input.first != "\n" {
            throw Problem.invalid("这一行末尾有多余的内容")
        }
    }
}
