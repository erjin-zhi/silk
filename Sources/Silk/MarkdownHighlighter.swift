import AppKit

@MainActor
final class MarkdownHighlighter {
    private(set) var fontSize: CGFloat, fontName: String
    struct Fence: Equatable { var start: Int; var close: Int?; var end: Int }
    private var fences: [Fence] = [], fullPassGeneration = 0, lineBuf = [unichar](repeating: 0, count: 512)
    private var font = NSFont(), headingFont = NSFont(), boldFont = NSFont(), italicFont = NSFont()
    private(set) var baseAttributes: [NSAttributedString.Key: Any] = [:]
    let paragraphStyle: NSParagraphStyle = { let s = NSMutableParagraphStyle(); s.lineHeightMultiple = 1.18; s.paragraphSpacing = 2; return s }()

    init(fontSize: CGFloat, fontName: String = "") { self.fontSize = fontSize; self.fontName = fontName; makeFonts() }
    func setFont(size: CGFloat, name: String) { fontSize = size; fontName = name; makeFonts() }

    private static let textColor = NSColor(name: nil) { appearance in
        guard appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) == .aqua else { return .labelColor }
        return NSColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1)
    }

    private func makeFonts() {
        let m = NSFontManager.shared
        if !fontName.isEmpty, let c = NSFont(name: fontName, size: fontSize) {
            font = c; boldFont = m.convert(c, toHaveTrait: .boldFontMask); headingFont = boldFont
        } else {
            font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
            headingFont = .monospacedSystemFont(ofSize: fontSize, weight: .medium)
            boldFont = .monospacedSystemFont(ofSize: fontSize, weight: .bold)
        }
        italicFont = m.convert(font, toHaveTrait: .italicFontMask)
        baseAttributes = [.font: font, .foregroundColor: Self.textColor, .paragraphStyle: paragraphStyle]
    }

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.anchorsMatchLines]) }
    private static let listMarker = re(#"^[ \t]*([-*+]|\d{1,9}[.)])[ \t]+(\[[ xX]\][ \t])?"#), bold = re(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let italic = re(#"(?<![*_\w])([*_])(?=[^\s*_])(.+?)(?<=[^\s*_])\1(?![*_\w])"#), strike = re(#"~~(?=\S)(.+?)(?<=\S)~~"#)
    private static let code = re(#"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#), link = re(#"(!?\[)([^\]\n]*)(\]\([^)\n]*\))"#)
    private static let tableDivider = re(#"^\|(?:[ \t]*:?-+:?[ \t]*\|)+$"#)
    private static let wiki = re(#"!?\[\[[^\]\n]+\]\]"#), autolink = re(#"<?https?://[^\s<>)]+>?"#), html = re(#"</?[A-Za-z][^>\n]*>"#), math = re(#"\$[^$\n]+\$|\\\(.+?\\\)"#)

    func highlightAll(_ storage: NSTextStorage, insideEdit: Bool = false) {
        fences = Self.findFences(in: storage.mutableString as NSString); fullPassGeneration += 1; let gen = fullPassGeneration
        if storage.length == 0 { if !insideEdit { storage.setAttributes(baseAttributes, range: NSRange(location: 0, length: 0)) }; return }
        func pass(from start: Int, limit: Int, wrapEdit: Bool, resetBase: Bool) {
            guard gen == fullPassGeneration, start < storage.length else { return }
            let range = (storage.mutableString as NSString).paragraphRange(for: NSRange(location: start, length: min(storage.length, start + limit) - start))
            if wrapEdit { storage.beginEditing() }; apply(storage, in: range, resetBase: resetBase); if wrapEdit { storage.endEditing() }
            if NSMaxRange(range) < storage.length { DispatchQueue.main.async { MainActor.assumeIsolated { pass(from: NSMaxRange(range), limit: 48_000, wrapEdit: true, resetBase: true) } } }
        }
        pass(from: 0, limit: 4_000, wrapEdit: !insideEdit, resetBase: !insideEdit)
    }

    func textDidEdit(_ storage: NSTextStorage, editedRange: NSRange, delta: Int) -> NSRange {
        let text = storage.mutableString as NSString, oldEnd = editedRange.location + editedRange.length - delta, para = text.paragraphRange(for: editedRange)
        let edit = NSRange(location: editedRange.location, length: max(1, oldEnd - editedRange.location))
        let touches = fences.contains { NSIntersectionRange(edit, NSRange(location: $0.start, length: 8)).length > 0 || $0.close.map { NSIntersectionRange(edit, NSRange(location: $0, length: 8)).length > 0 } ?? false }
        if touches || hasFenceLine(in: text, range: para) {
            let old = fences; fences = Self.findFences(in: text)
            if old.count != fences.count || zip(old, fences).contains(where: { $0.start != $1.start || ($0.close == nil) != ($1.close == nil) }) {
                let s = text.paragraphRange(for: NSRange(location: min(editedRange.location, text.length), length: 0)).location
                return NSRange(location: s, length: text.length - s)
            }
        } else {
            for idx in fences.indices {
                if fences[idx].start >= oldEnd { fences[idx].start += delta }
                if let c = fences[idx].close, c >= oldEnd { fences[idx].close = c + delta }
                if fences[idx].end >= oldEnd { fences[idx].end += delta }
            }
        }
        return para
    }

    private func hasFenceLine(in text: NSString, range: NSRange) -> Bool {
        var indent = 0, atHead = true, fChar: unichar = 0, fCount = 0
        if range.length > lineBuf.count { lineBuf = [unichar](repeating: 0, count: range.length) }
        text.getCharacters(&lineBuf, range: range)
        for i in 0..<range.length {
            let c = lineBuf[i]
            if c == 0x0A { if fCount >= 3 { return true }; indent = 0; atHead = true; fChar = 0; fCount = 0; continue }
            if atHead {
                if c == 0x20 && fCount == 0 && indent < 4 { indent += 1 }
                else if indent < 4 && (c == 0x60 || c == 0x7E) && (fCount == 0 || c == fChar) { fChar = c; fCount += 1; if fCount >= 3 { return true } }
                else { atHead = false }
            }
        }
        return fCount >= 3
    }

    func restyle(_ storage: NSTextStorage, in range: NSRange) {
        let len = storage.length; guard len > 0 else { return }
        let s = min(range.location, len), para = (storage.mutableString as NSString).paragraphRange(for: NSRange(location: s, length: min(NSMaxRange(range), len) - s))
        storage.beginEditing(); apply(storage, in: para, resetBase: true); storage.endEditing()
    }

    private func apply(_ storage: NSTextStorage, in range: NSRange, resetBase: Bool) {
        guard range.length > 0 else { return }
        if resetBase { storage.setAttributes(baseAttributes, range: range) }
        let ns = storage.mutableString as NSString; var loc = range.location, end = NSMaxRange(range)
        while loc < end {
            let line = ns.lineRange(for: NSRange(location: loc, length: 0)); var len = line.length
            while len > 0 { let c = ns.character(at: line.location + len - 1); if c == 0x0A || c == 0x0D { len -= 1 } else { break } }
            let content = NSRange(location: line.location, length: len)
            if let f = fence(containing: line.location) {
                storage.addAttribute(.foregroundColor, value: (line.location == f.start || line.location == f.close) ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor, range: content)
            } else if len > 0 {
                if len > lineBuf.count { lineBuf = [unichar](repeating: 0, count: len) }
                ns.getCharacters(&lineBuf, range: content); styleLine(storage, ns, content, len: len)
            }
            loc = NSMaxRange(line); if line.length == 0 { break }
        }
    }

    private func styleLine(_ storage: NSTextStorage, _ ns: NSString, _ content: NSRange, len: Int) {
        let base = content.location, marker = NSColor.tertiaryLabelColor
        if lineBuf[0] == 0x23 {
            var h = 1; while h < len && h < 6 && lineBuf[h] == 0x23 { h += 1 }
            if h < len && (lineBuf[h] == 0x20 || lineBuf[h] == 0x09) {
                storage.addAttribute(.font, value: headingFont, range: content); storage.addAttribute(.foregroundColor, value: marker, range: NSRange(location: base, length: h)); return
            }
        }
        var mask: UInt16 = 0, first: unichar = 0, firstIdx = 0
        for i in 0..<len {
            let c = lineBuf[i]; if first == 0 && c != 0x20 && c != 0x09 { first = c; firstIdx = i }
            switch c { case 0x2A, 0x5F: mask |= 1; case 0x7E: mask |= 2; case 0x60: mask |= 4; case 0x5B: mask |= 8; case 0x3C: mask |= 16; case 0x3A: mask |= 32; case 0x24, 0x5C: mask |= 64; default: break }
        }
        if first == 0x7C && firstIdx <= 3 { styleTableRow(storage, ns, base: base, start: firstIdx, len: len) }
        if (first == 0x2D || first == 0x2A || first == 0x5F) && firstIdx <= 3 && len >= 3 {
            var cnt = 0, ok = true
            for i in firstIdx..<len { let c = lineBuf[i]; if c == first { cnt += 1 } else if c != 0x20 && c != 0x09 { ok = false; break } }
            if ok && cnt >= 3 { storage.addAttribute(.foregroundColor, value: marker, range: content); return }
        }
        if first == 0x3E && firstIdx <= 3 {
            var q = firstIdx + 1; while q < len && (lineBuf[q] == 0x3E || lineBuf[q] == 0x20) { q += 1 }
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: content)
            storage.addAttribute(.foregroundColor, value: marker, range: NSRange(location: base + firstIdx, length: q - firstIdx))
        }
        let maybeList = first == 0x2D || first == 0x2A || first == 0x2B || (first >= 0x30 && first <= 0x39)
        guard mask != 0 || maybeList else { return }
        let s = ns.substring(with: content), r = NSRange(location: 0, length: len)
        func off(_ x: NSRange) -> NSRange { NSRange(location: x.location + base, length: x.length) }
        if maybeList, let m = Self.listMarker.firstMatch(in: s, range: r) {
            storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: off(m.range(at: 1)))
            if m.range(at: 2).location != NSNotFound { storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: off(m.range(at: 2))) }
        }
        guard mask != 0 else { return }
        if mask & 1 != 0 {
            for m in Self.bold.matches(in: s, range: r) {
                storage.addAttribute(.font, value: boldFont, range: off(m.range)); let d = m.range(at: 1).length
                storage.addAttribute(.foregroundColor, value: marker, range: off(m.range(at: 1)))
                storage.addAttribute(.foregroundColor, value: marker, range: NSRange(location: base + NSMaxRange(m.range) - d, length: d))
            }
            for m in Self.italic.matches(in: s, range: r) { storage.addAttribute(.font, value: italicFont, range: off(m.range(at: 2))) }
        }
        if mask & 2 != 0 { for m in Self.strike.matches(in: s, range: r) { storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: off(m.range(at: 1))); storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: off(m.range)) } }
        if mask & 16 != 0 { for m in Self.html.matches(in: s, range: r) { storage.addAttribute(.foregroundColor, value: NSColor.systemTeal, range: off(m.range)) } }
        if mask & 8 != 0 {
            for m in Self.link.matches(in: s, range: r) {
                storage.addAttribute(.foregroundColor, value: marker, range: off(m.range(at: 1))); storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: off(m.range(at: 2))); storage.addAttribute(.foregroundColor, value: marker, range: off(m.range(at: 3)))
            }
            for m in Self.wiki.matches(in: s, range: r) { storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: off(m.range)) }
        }
        if mask & 32 != 0 { for m in Self.autolink.matches(in: s, range: r) { storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: off(m.range)) } }
        if mask & 64 != 0 { for m in Self.math.matches(in: s, range: r) { storage.addAttribute(.foregroundColor, value: NSColor.systemPurple, range: off(m.range)) } }
        if mask & 4 != 0 { for m in Self.code.matches(in: s, range: r) { let mr = off(m.range); storage.addAttributes([.font: font, .foregroundColor: NSColor.systemPink], range: mr); storage.removeAttribute(.strikethroughStyle, range: mr) } }
    }

    // 只处理有首尾竖线的行，避免把正文中的管道符当成表格。行内代码、链接等稍后覆盖。
    private func styleTableRow(_ storage: NSTextStorage, _ ns: NSString, base: Int, start: Int, len: Int) {
        var last = len - 1
        while last > start && (lineBuf[last] == 0x20 || lineBuf[last] == 0x09) { last -= 1 }
        guard last > start + 1, lineBuf[last] == 0x7C else { return }
        func escaped(_ i: Int) -> Bool {
            var j = i
            while j > start && lineBuf[j - 1] == 0x5C { j -= 1 }
            return (i - j) % 2 == 1
        }
        guard !escaped(last) else { return }
        let row = NSRange(location: base + start, length: last - start + 1)
        var first = start + 1
        while first < last && (lineBuf[first] == 0x20 || lineBuf[first] == 0x09) { first += 1 }
        if (lineBuf[first] == 0x2D || lineBuf[first] == 0x3A),
           Self.tableDivider.firstMatch(in: ns.substring(with: row), range: NSRange(location: 0, length: row.length)) != nil {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: row)
            return
        }
        for i in start...last where lineBuf[i] == 0x7C && !escaped(i) {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: base + i, length: 1))
        }
    }

    private func fence(containing loc: Int) -> Fence? {
        var lo = 0, hi = fences.count - 1
        while lo <= hi { let mid = (lo + hi) >> 1, f = fences[mid]; if loc < f.start { hi = mid - 1 } else if loc >= f.end { lo = mid + 1 } else { return f } }
        return nil
    }

    static func findFences(in text: NSString) -> [Fence] {
        let length = text.length; guard length >= 3 else { return [] }
        var result: [Fence] = [], open: (start: Int, char: unichar, count: Int)?
        var pos = 0, lineStart = 0, indent = 0, atHead = true, fChar: unichar = 0, fCount = 0
        func endLine(_ lineEnd: Int) {
            if fCount >= 3 {
                if let o = open { if fChar == o.char && fCount >= o.count { result.append(Fence(start: o.start, close: lineStart, end: lineEnd)); open = nil } }
                else { open = (lineStart, fChar, fCount) }
            }
            lineStart = lineEnd; indent = 0; atHead = true; fChar = 0; fCount = 0
        }
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: min(length, 1 << 14)) { p in
            while pos < length {
                let n = min(p.count, length - pos); text.getCharacters(p.baseAddress!, range: NSRange(location: pos, length: n))
                for i in 0..<n {
                    let c = p[i]; if c == 0x0A { endLine(pos + i + 1); continue }
                    if atHead {
                        if c == 0x20 && fCount == 0 && indent < 4 { indent += 1 }
                        else if indent < 4 && (c == 0x60 || c == 0x7E) && (fCount == 0 || c == fChar) { fChar = c; fCount += 1 }
                        else { atHead = false }
                    }
                }
                pos += n
            }
        }
        if lineStart < length { endLine(length) }; if let o = open { result.append(Fence(start: o.start, close: nil, end: length)) }; return result
    }
}
