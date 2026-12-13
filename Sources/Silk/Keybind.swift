import AppKit

struct Keybind: Hashable, Sendable {
    let key: String
    private let mask: UInt
    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: mask) }
    private static let symbols = ["comma": ",", "period": ".", "equal": "=", "minus": "-", "slash": "/"]
    private static let shifted = [",": "<", ".": ">", "=": "+", "-": "_", "/": "?", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")"]

    private init(_ key: String, _ modifiers: NSEvent.ModifierFlags) {
        var flags = modifiers.intersection([.command, .control, .option, .shift])
        if key != key.lowercased() { flags.insert(.shift) }
        if flags.contains(.shift), let sym = Self.shifted[key] { self.key = sym; flags.remove(.shift) }
        else { self.key = key.lowercased(); if Self.shifted.values.contains(key) { flags.remove(.shift) } }
        mask = flags.rawValue
    }

    static func parse(_ text: String) -> Keybind? {
        let parts = text.lowercased().components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for name in parts.dropLast() {
            let f: NSEvent.ModifierFlags = switch name { case "cmd": .command; case "shift": .shift; case "opt", "alt": .option; case "ctrl": .control; default: [] }
            guard !f.isEmpty, flags.insert(f).inserted else { return nil }
        }
        guard !flags.isEmpty, flags != .shift else { return nil }
        if key.count == 1, let c = key.first, c.isASCII, c.isLetter || c.isNumber { return Keybind(key, flags) }
        if let sym = symbols[key] { return Keybind(sym, flags) }
        if key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...12).contains(n), key == "f\(n)", let s = Unicode.Scalar(NSEvent.SpecialKey.f1.rawValue + n - 1) { return Keybind(String(s), flags) }
        return nil
    }

    @MainActor func apply(to item: NSMenuItem) { item.keyEquivalent = key; item.keyEquivalentModifierMask = modifiers }

    @MainActor static func resolve(_ requests: [(name: String, text: String, location: ConfigLocation)], in menu: NSMenu?, issues: inout [ConfigIssue]) -> [String: Keybind] {
        var occupied: [Keybind: String] = [:], result: [String: Keybind] = [:]
        func collect(_ menu: NSMenu) {
            for item in menu.items {
                if let child = item.submenu { collect(child) }
                guard !item.keyEquivalent.isEmpty, item.identifier?.rawValue.hasPrefix("ai-action:") != true else { continue }
                let b = Keybind(item.keyEquivalent, item.keyEquivalentModifierMask); if occupied[b] == nil { occupied[b] = item.title }
            }
        }
        if let menu { collect(menu) }
        for (name, text, loc) in requests {
            guard let b = parse(text) else { issues.append(loc.issue("快捷键写法不正确，例如 ctrl+opt+1，至少要有 cmd、ctrl、opt 中的一个")); continue }
            if let title = occupied[b] { issues.append(loc.issue("\(text) 已被「\(title)」占用")); continue }
            occupied[b] = name; result[name] = b
        }
        return result
    }
}
