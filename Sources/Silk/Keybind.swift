import AppKit

/// 按 NSMenuItem 的表示方式保存。⇧ 与符号键合用时，快捷键是按出来的字符。
struct Keybind: Hashable, Sendable {
    let key: String
    private let mask: UInt
    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: mask) }

    private static let symbols = ["comma": ",", "period": ".", "equal": "=", "minus": "-", "slash": "/"]
    private static let shifted = [
        ",": "<", ".": ">", "=": "+", "-": "_", "/": "?",
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
    ]

    private init(_ key: String, _ modifiers: NSEvent.ModifierFlags) {
        var flags = modifiers.intersection([.command, .control, .option, .shift])
        if key != key.lowercased() { flags.insert(.shift) }
        if flags.contains(.shift), let symbol = Self.shifted[key] {
            self.key = symbol
            flags.remove(.shift)
        } else {
            self.key = key.lowercased()
            if Self.shifted.values.contains(key) { flags.remove(.shift) }
        }
        mask = flags.rawValue
    }

    static func parse(_ text: String) -> Keybind? {
        let parts = text.lowercased().components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for name in parts.dropLast() {
            let flag: NSEvent.ModifierFlags
            switch name {
            case "cmd": flag = .command
            case "shift": flag = .shift
            case "opt", "alt": flag = .option
            case "ctrl": flag = .control
            default: return nil
            }
            guard flags.insert(flag).inserted else { return nil }
        }
        guard !flags.isEmpty, flags != .shift else { return nil }
        if key.wholeMatch(of: /[a-z0-9]/) != nil { return Keybind(key, flags) }
        if let symbol = symbols[key] { return Keybind(symbol, flags) }
        if key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...12).contains(n), key == "f\(n)",
           let scalar = Unicode.Scalar(NSEvent.SpecialKey.f1.rawValue + n - 1) {
            return Keybind(String(scalar), flags)
        }
        return nil
    }

    @MainActor
    func apply(to item: NSMenuItem) {
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = modifiers
    }

    /// 每次重新载入时从菜单收集已有绑定，排除上一轮生成的方向。冲突只取消快捷键。
    @MainActor
    static func resolve(
        _ requests: [(name: String, text: String, location: ConfigLocation)],
        in menu: NSMenu?, issues: inout [ConfigIssue]
    ) -> [String: Keybind] {
        var occupied: [Keybind: String] = [:]
        func collect(_ menu: NSMenu) {
            for item in menu.items {
                if let child = item.submenu { collect(child) }
                guard !item.keyEquivalent.isEmpty, item.identifier?.rawValue.hasPrefix("ai-action:") != true else { continue }
                let binding = Keybind(item.keyEquivalent, item.keyEquivalentModifierMask)
                if occupied[binding] == nil { occupied[binding] = item.title }
            }
        }
        if let menu { collect(menu) }

        var result: [String: Keybind] = [:]
        for (name, text, location) in requests {
            guard let binding = parse(text) else {
                issues.append(location.issue("快捷键写法不正确，例如 ctrl+opt+1，至少要有 cmd、ctrl、opt 中的一个"))
                continue
            }
            if let title = occupied[binding] {
                issues.append(location.issue("\(text) 已被「\(title)」占用"))
                continue
            }
            occupied[binding] = name
            result[name] = binding
        }
        return result
    }
}
