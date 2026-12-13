import Foundation

struct ConfigLocation: Equatable, Sendable { var file: URL?; var line: Int; func issue(_ m: String) -> ConfigIssue { ConfigIssue(location: self, message: m) } }
struct ConfigIssue: Equatable, Sendable { var location: ConfigLocation; var message: String }
enum ConfigValue: Equatable, Sendable { case string(String), strings([String]), integer(Int), decimal(Double), bool(Bool) }
struct ConfigField: Equatable, Sendable { var value: ConfigValue; var location: ConfigLocation }
struct ConfigTable: Equatable, Sendable { var name: String; var array: Bool; var location: ConfigLocation; var fields: [String: ConfigField] = [:] }
struct ParsedConfig: Equatable, Sendable { var tables: [ConfigTable] = []; var issues: [ConfigIssue] = []; var fatal = false }

struct ConfigParser {
    static func parse(_ text: String, file: URL? = nil) -> ParsedConfig { var p = ConfigParser(src: text.unicodeScalars); return p.read(file: file) }
    private let src: String.UnicodeScalarView
    private var i: String.UnicodeScalarView.Index, line = 1
    private init(src: String.UnicodeScalarView) { self.src = src; self.i = src.startIndex }
    private var cur: Unicode.Scalar? { i < src.endIndex ? src[i] : nil }
    private var isCRLF: Bool { cur == "\r" && { let n = src.index(after: i); return n < src.endIndex && src[n] == "\n" }() }
    private var atNewline: Bool { cur == "\n" || isCRLF }
    private enum Problem: Error { case invalid(String), unclosed; static let unsupported = Problem.invalid("暂不支持这种写法") }

    private mutating func takeNewline() -> Bool {
        if isCRLF { i = src.index(after: src.index(after: i)); line += 1; return true }
        if cur == "\n" { i = src.index(after: i); line += 1; return true }
        return false
    }
    private mutating func take(_ s: Unicode.Scalar) -> Bool {
        if s == "\n" { return takeNewline() }
        guard cur == s else { return false }; i = src.index(after: i); return true
    }
    private mutating func takeDouble(_ q: Unicode.Scalar) -> Bool {
        guard cur == q else { return false }; let n = src.index(after: i)
        guard n < src.endIndex && src[n] == q else { return false }; i = src.index(after: n); return true
    }
    private mutating func spaces() { while cur == " " || cur == "\t" { i = src.index(after: i) } }
    private func isControl(_ s: Unicode.Scalar) -> Bool { (s.value < 32 && s != "\t") || s.value == 127 }

    private mutating func read(file: URL?) -> ParsedConfig {
        _ = take("\u{FEFF}")
        var res = ParsedConfig(tables: [ConfigTable(name: "", array: false, location: .init(file: file, line: 1))])
        var tables = Set<String>(), arrays = Set<String>(), values = Set<String>(), ignoring = false
        while i < src.endIndex {
            spaces(); let loc = ConfigLocation(file: file, line: line)
            do {
                if take("[") {
                    ignoring = true
                    let tbl = try header(at: loc), name = tbl.name, parent = String(name.prefix { $0 != "." })
                    if values.contains(parent) || values.contains(name) || tables.contains(name) || (arrays.contains(name) && !tbl.array) {
                        throw Problem.invalid("表 \(name) 重复定义，已保留第一次的设置")
                    }
                    if parent != name && arrays.contains(parent) { throw Problem.unsupported }
                    if tbl.array { guard !tables.union(arrays).contains(where: { $0.hasPrefix(name + ".") }) else { throw Problem.unsupported }; arrays.insert(name) }
                    else { tables.insert(name) }
                    res.tables.append(tbl); ignoring = false
                } else if !ignoring && cur != "#" && !atNewline && cur != nil {
                    let key = try bareKey(); spaces(); if cur == "." { throw Problem.unsupported }
                    guard take("=") else { throw Problem.invalid("配置项缺少 =") }; spaces()
                    let val = try value(for: key); try endOfLine()
                    let idx = res.tables.count - 1, name = res.tables[idx].name, path = name.isEmpty ? key : "\(name).\(key)"
                    guard res.tables[idx].fields[key] == nil, !tables.contains(path), !arrays.contains(path) else { throw Problem.invalid("配置项 \(key) 重复，已保留第一次的设置") }
                    if !res.tables[idx].array { values.insert(path) }
                    res.tables[idx].fields[key] = ConfigField(value: val, location: loc)
                } else if !ignoring { try endOfLine() }
            } catch Problem.invalid(let msg) { res.issues.append(loc.issue(msg)) }
            catch { res.issues.append(loc.issue("多行字符串没有闭合，请补上结尾的三个引号")); res.tables.removeAll(); res.fatal = true; return res }
            while i < src.endIndex && !atNewline { i = src.index(after: i) }; _ = takeNewline()
        }
        return res
    }

    private mutating func header(at loc: ConfigLocation) throws -> ConfigTable {
        let array = take("["); spaces(); var name = try bareKey(); spaces()
        if take(".") { spaces(); name += "." + (try bareKey()); spaces() }
        if cur == "." { throw Problem.unsupported }
        guard take("]"), !array || take("]") else { throw Problem.invalid("表头缺少右方括号") }
        try endOfLine(); return ConfigTable(name: name, array: array, location: loc)
    }

    private mutating func bareKey() throws -> String {
        let start = i
        while let v = cur?.value, (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 45 || v == 95 { i = src.index(after: i) }
        guard i > start else { throw Problem.unsupported }; return String(src[start..<i])
    }

    private mutating func value(for key: String) throws -> ConfigValue {
        if cur == "\"" || cur == "'" { return .string(try string()) }
        if take("[") {
            var vals: [String] = []; spaces()
            while !take("]") {
                guard cur == "\"" || cur == "'" else { throw Problem.unsupported }
                vals.append(try string(inArray: true)); spaces()
                if take("]") { break }; guard take(",") else { throw Problem.unsupported }; spaces()
            }
            return .strings(vals)
        }
        let start = i; while let s = cur, s != " " && s != "\t" && s != "#" && !atNewline { i = src.index(after: i) }
        let token = String(src[start..<i])
        switch token {
        case "true": return .bool(true); case "false": return .bool(false); case "": throw Problem.invalid("等号后面缺少配置值")
        default:
            if let num = Self.parseNumber(token) { return num }
            if token.first?.isLetter == true && token != "nan" && token != "inf" { throw Problem.invalid(key == "mode" ? "文字要加引号，例如 mode = \"split\"" : "文字要加引号") }
            throw Problem.unsupported
        }
    }

    private static func parseNumber(_ s: String) -> ConfigValue? {
        var idx = s.startIndex, end = s.endIndex; guard idx < end else { return nil }
        if s[idx] == "+" || s[idx] == "-" { idx = s.index(after: idx) }; guard idx < end else { return nil }
        if s[idx] == "0" { idx = s.index(after: idx) }
        else if s[idx] >= "1" && s[idx] <= "9" { while idx < end && s[idx] >= "0" && s[idx] <= "9" { idx = s.index(after: idx) } }
        else { return nil }
        if idx == end { return Int(s).map(ConfigValue.integer) }
        guard s[idx] == "." else { return nil }; idx = s.index(after: idx); let frac = idx
        while idx < end && s[idx] >= "0" && s[idx] <= "9" { idx = s.index(after: idx) }
        guard idx == end, idx > frac, let d = Double(s), d.isFinite else { return nil }
        return .decimal(d)
    }

    private mutating func string(inArray: Bool = false) throws -> String {
        let q = cur!; i = src.index(after: i); let multi = takeDouble(q)
        if multi { guard !inArray else { throw Problem.unsupported }; _ = takeNewline() }
        var out = String.UnicodeScalarView(), invalid = false
        while let s = cur {
            if take(q) {
                if multi { if !takeDouble(q) { out.append(q); continue }; for _ in 0..<2 where take(q) { out.append(q) } }
                if invalid { throw Problem.unsupported }; return String(out)
            }
            if atNewline && !multi { break }
            if q == "\"" && take("\\") {
                if multi {
                    let start = i; spaces()
                    if takeNewline() { spaces(); while takeNewline() { spaces() }; continue }
                    if i != start { invalid = true; continue }
                }
                if let e = escape() { out.append(e) } else { invalid = true }
            } else if takeNewline() { out.append("\n") }
            else { if isControl(s) { invalid = true }; out.append(s); i = src.index(after: i) }
        }
        throw multi ? Problem.unclosed : Problem.invalid("字符串缺少结尾的引号")
    }

    private mutating func escape() -> Unicode.Scalar? {
        guard let next = cur, !atNewline else { return nil }; i = src.index(after: i)
        switch next {
        case "\"", "\\": return next; case "n": return "\n"; case "r": return "\r"; case "t": return "\t"
        case "u":
            var code: UInt32 = 0, k = i
            for _ in 0..<4 {
                guard k < src.endIndex else { return nil }; let v = src[k].value
                let d: UInt32 = v >= 48 && v <= 57 ? v - 48 : v >= 65 && v <= 70 ? v - 55 : v >= 97 && v <= 102 ? v - 87 : 99
                guard d < 16 else { return nil }; code = (code << 4) | d; k = src.index(after: k)
            }
            i = k; return Unicode.Scalar(code)
        default: return nil
        }
    }

    private mutating func endOfLine() throws {
        spaces()
        if take("#") {
            var k = i
            while k < src.endIndex && src[k] != "\n" && !(src[k] == "\r" && src.index(after: k) < src.endIndex && src[src.index(after: k)] == "\n") {
                if isControl(src[k]) { throw Problem.unsupported }; k = src.index(after: k)
            }
        } else if cur != nil && !atNewline { throw Problem.invalid("这一行末尾有多余的内容") }
    }
}
