import Foundation

enum FolderSearch {
    struct Match: Sendable, Equatable { let url: URL, line: Int, range: NSRange, snippet: String, highlight: NSRange }
    struct Result: Sendable { var matches: [Match] = [], fileCount = 0, truncated = false }
    static let options: NSString.CompareOptions = [.caseInsensitive, .widthInsensitive]
    private struct Box<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

    static func search(_ query: String, in files: [URL], limit: Int = 1000, perFile: Int = 200, isCancelled: @Sendable () -> Bool = { false }) -> Result {
        var result = Result(); let query = query.trimmingCharacters(in: .newlines)
        guard !query.isEmpty, !files.isEmpty else { return result }
        let asciiNeedle: [UInt8]? = query.utf8.allSatisfy { $0 < 0x80 } ? query.utf8.map { ($0 >= 0x41 && $0 <= 0x5A) ? $0 | 0x20 : $0 } : nil
        let perCap = min(perFile, limit) + 1
        let searchOne: @Sendable (URL, Int) -> [Match] = { url, cap in
            guard ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) <= 20 << 20, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [] }
            if let needle = asciiNeedle, !mightMatchASCII(data, needle: needle) { return [] }
            return matches(of: query, in: TextFile.decode(data).text, url: url, max: cap)
        }
        let batchSize = 16
        for start in stride(from: 0, to: files.count, by: batchSize) {
            if isCancelled() { break }
            let end = min(start + batchSize, files.count), count = end - start, cap = result.matches.count >= limit ? 1 : perCap
            let batchHits: [[Match]]
            if count >= 4 {
                let slots = UnsafeMutableBufferPointer<[Match]>.allocate(capacity: count); slots.initialize(repeating: [])
                defer { slots.deinitialize(); slots.deallocate() }
                let box = Box(slots)
                DispatchQueue.concurrentPerform(iterations: count) { i in if !isCancelled() { box.value[i] = searchOne(files[start + i], cap) } }
                batchHits = Array(slots)
            } else { batchHits = (start..<end).map { isCancelled() ? [] : searchOne(files[$0], cap) } }

            for found in batchHits {
                if isCancelled() { return result }
                let wanted = min(perFile, limit - result.matches.count)
                if found.count > wanted { result.truncated = true }
                let kept = found.prefix(wanted); if !kept.isEmpty { result.fileCount += 1; result.matches += kept }
                if result.truncated, result.matches.count >= limit { return result }
            }
        }
        return result
    }

    private static func mightMatchASCII(_ data: Data, needle: [UInt8]) -> Bool {
        let m = needle.count; guard m > 0, data.count >= m else { return false }
        return data.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self), n = b.count, first = needle[0]
            for i in 0..<n {
                let c = b[i]; if c >= 0x80 || c == 0 { return true }
                if ((c >= 0x41 && c <= 0x5A) ? c | 0x20 : c) == first && i + m <= n {
                    var ok = true
                    for j in 1..<m {
                        let d = b[i + j]; if d >= 0x80 || d == 0 { return true }
                        if ((d >= 0x41 && d <= 0x5A) ? d | 0x20 : d) != needle[j] { ok = false; break }
                    }
                    if ok { return true }
                }
            }
            return false
        }
    }

    static func matches(of query: String, in text: String, url: URL, max: Int = .max) -> [Match] {
        let ns = text as NSString; var lines: LineIndex?, found: [Match] = [], loc = 0
        while loc < ns.length, found.count < max {
            let range = ns.range(of: query, options: options, range: NSRange(location: loc, length: ns.length - loc))
            guard range.location != NSNotFound, range.length > 0 else { break }
            if lines == nil { lines = LineIndex(ns) }
            let line = lines!.line(at: range.location), (snippet, highlight) = makeSnippet(ns, line: lines!.range(ofLine: line), match: range)
            found.append(Match(url: url, line: line, range: range, snippet: snippet, highlight: highlight)); loc = NSMaxRange(range)
        }
        return found
    }

    private static func makeSnippet(_ text: NSString, line: NSRange, match: NSRange) -> (String, NSRange) {
        var start = line.location, prefix = ""; let end = NSMaxRange(line)
        while start < match.location, let s = UnicodeScalar(text.character(at: start)), CharacterSet.whitespaces.contains(s) { start += 1 }
        if match.location - start > 24 { start = match.location - 24; if CFStringIsSurrogateLowCharacter(text.character(at: start)) { start -= 1 }; prefix = "…" }
        var snippet = (prefix + text.substring(with: NSRange(location: start, length: max(0, min(end - start, 400))))).replacingOccurrences(of: "\t", with: " ")
        if snippet.hasSuffix("\r") { snippet.removeLast() }
        let offset = (prefix as NSString).length + match.location - start
        return (snippet, NSRange(location: offset, length: max(0, min(match.length, (snippet as NSString).length - offset))))
    }
}
