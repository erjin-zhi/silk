import Foundation

struct TextFile: Equatable {
    var text: String, encoding: String.Encoding, bom: Data
    static func read(_ url: URL) throws -> TextFile { decode(try Data(contentsOf: url, options: .mappedIfSafe)) }
    private static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    private static let boms: [(Data, String.Encoding)] = [(Data([0xEF, 0xBB, 0xBF]), .utf8), (Data([0xFF, 0xFE]), .utf16LittleEndian), (Data([0xFE, 0xFF]), .utf16BigEndian)]

    static func decode(_ data: Data) -> TextFile {
        for (bom, enc) in boms where data.starts(with: bom) { if let t = String(data: data.dropFirst(bom.count), encoding: enc) { return TextFile(text: t, encoding: enc, bom: bom) } }
        if let enc = utf16WithoutBOM(data), let t = String(data: data, encoding: enc) { return TextFile(text: t, encoding: enc, bom: Data()) }
        if let t = String(data: data, encoding: .utf8) { return TextFile(text: t, encoding: .utf8, bom: Data()) }
        if looksLikeGB(data), let t = String(data: data, encoding: gb18030) { return TextFile(text: t, encoding: gb18030, bom: Data()) }
        for enc in [String.Encoding.windowsCP1252, .isoLatin1] { if let t = String(data: data, encoding: enc) { return TextFile(text: t, encoding: enc, bom: Data()) } }
        return TextFile(text: String(decoding: data, as: UTF8.self), encoding: .utf8, bom: Data())
    }

    private static func utf16WithoutBOM(_ data: Data) -> String.Encoding? {
        guard data.count >= 4, data.count & 1 == 0 else { return nil }
        return data.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self), count = min(b.count, 4096), pairs = count >> 1
            var even = 0, odd = 0
            for i in 0..<count where b[i] == 0 { if i & 1 == 0 { even += 1 } else { odd += 1 } }
            return (odd * 10 >= pairs * 4 && even * 20 < pairs) ? .utf16LittleEndian : (even * 10 >= pairs * 4 && odd * 20 < pairs) ? .utf16BigEndian : nil
        }
    }

    private static func looksLikeGB(_ data: Data) -> Bool {
        let valid = data.withUnsafeBytes { raw -> Bool in
            let b = raw.bindMemory(to: UInt8.self); var pairs = 0, high = 0, quads = 0, runs = 0, inRun = false, i = 0
            while i < b.count {
                let c = b[i]; if c < 0x80 { inRun = false; i += 1; continue }
                if !inRun { runs += 1; inRun = true }
                guard c >= 0x81 && c <= 0xFE, i + 1 < b.count else { return false }; let t = b[i + 1]
                if t >= 0x30 && t <= 0x39 { guard i + 3 < b.count, b[i + 2] >= 0x81 && b[i + 2] <= 0xFE, b[i + 3] >= 0x30 && b[i + 3] <= 0x39 else { return false }; quads += 1; i += 4 }
                else if (t >= 0x40 && t <= 0x7E) || (t >= 0x80 && t <= 0xFE) { pairs += 1; if t >= 0x80 { high += 1 }; i += 2 }
                else { return false }
            }
            let chars = pairs + quads; return chars > 0 && (quads > 0 || chars * 2 >= runs * 3 || high * 10 >= pairs * 8)
        }
        guard valid, let text = String(data: data, encoding: gb18030) else { return false }
        var nonASCII = 0, cjk = 0
        for s in text.unicodeScalars where s.value >= 0x80 {
            nonASCII += 1
            switch s.value {
            case 0x2E80...0x2FDF, 0x3000...0x30FF, 0x3100...0x31BF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xAC00...0xD7AF,
                 0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x2000...0x206F, 0x2100...0x27BF, 0x00B7, 0x00D7, 0x00F7, 0x1F000...0x1FAFF, 0x20000...0x3134F: cjk += 1
            default: break
            }
        }
        return nonASCII > 0 && cjk * 10 >= nonASCII * 9
    }

    @discardableResult
    func write(_ text: String, to url: URL) throws -> TextFile {
        var format = self; format.text = text
        var body = text.data(using: encoding)
        if body == nil { format.encoding = .utf8; format.bom = bom == Data([0xEF, 0xBB, 0xBF]) ? bom : Data(); body = Data(text.utf8) }
        let target = url.resolvingSymlinksInPath(), perms = try? FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
        try (format.bom + body!).write(to: target, options: .atomic)
        if let perms { try? FileManager.default.setAttributes([.posixPermissions: perms], ofItemAtPath: target.path) }
        return format
    }
}
