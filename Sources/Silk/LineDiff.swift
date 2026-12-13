import Foundation

enum LineDiff {
    enum Kind: Equatable { case same, removed, added }
    struct Line: Equatable { let kind: Kind; let text: String; let old: Int?; let new: Int? }
    struct Hunk: Equatable { let lines: [Line] }
    static func split(_ text: String) -> [Substring] { text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) }

    static func lines(old: String, new: String) -> [Line] {
        let a = split(old), b = split(new); var pre = 0, suf = 0
        while pre < a.count, pre < b.count, a[pre] == b[pre] { pre += 1 }
        while suf < a.count - pre, suf < b.count - pre, a[a.count - 1 - suf] == b[b.count - 1 - suf] { suf += 1 }
        let midA = Array(a[pre..<(a.count - suf)]), midB = Array(b[pre..<(b.count - suf)])
        var removed = Set<Int>(), inserted = Set<Int>()
        for c in midB.difference(from: midA) { switch c { case .remove(let o, _, _): removed.insert(o); case .insert(let o, _, _): inserted.insert(o) } }
        var out: [Line] = []; out.reserveCapacity(a.count + inserted.count)
        for k in 0..<pre { out.append(Line(kind: .same, text: String(a[k]), old: k + 1, new: k + 1)) }
        var i = 0, j = 0
        while i < midA.count || j < midB.count {
            if i < midA.count, removed.contains(i) { out.append(Line(kind: .removed, text: String(midA[i]), old: pre + i + 1, new: nil)); i += 1 }
            else if j < midB.count, inserted.contains(j) { out.append(Line(kind: .added, text: String(midB[j]), old: nil, new: pre + j + 1)); j += 1 }
            else { out.append(Line(kind: .same, text: String(midA[i]), old: pre + i + 1, new: pre + j + 1)); i += 1; j += 1 }
        }
        for k in 0..<suf { out.append(Line(kind: .same, text: String(a[a.count - suf + k]), old: a.count - suf + k + 1, new: b.count - suf + k + 1)) }
        return out
    }

    static func hunks(_ lines: [Line], context: Int = 3) -> [Hunk] {
        var keep = [Bool](repeating: false, count: lines.count), out: [Hunk] = [], cur: [Line] = []
        for (idx, l) in lines.enumerated() where l.kind != .same { for k in max(0, idx - context)...min(lines.count - 1, idx + context) { keep[k] = true } }
        for (idx, l) in lines.enumerated() { if keep[idx] { cur.append(l) } else if !cur.isEmpty { out.append(Hunk(lines: cur)); cur = [] } }
        if !cur.isEmpty { out.append(Hunk(lines: cur)) }; return out
    }
    static func stats(_ lines: [Line]) -> (added: Int, removed: Int) { lines.reduce(into: (0, 0)) { if $1.kind == .added { $0.0 += 1 } else if $1.kind == .removed { $0.1 += 1 } } }
}
