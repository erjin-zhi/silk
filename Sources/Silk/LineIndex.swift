import Foundation

struct LineIndex {
    private(set) var starts: [Int] = [0], length = 0
    init() {}
    init(_ string: NSString) {
        length = string.length; var out = [0]; out.reserveCapacity(length / 32 + 1)
        Self.scanNewlines(in: string, range: NSRange(location: 0, length: length), into: &out); starts = out
    }

    private static func scanNewlines(in string: NSString, range: NSRange, into out: inout [Int]) {
        guard range.length > 0 else { return }
        if let ptr = CFStringGetCharactersPtr(string as CFString) {
            for i in range.location..<NSMaxRange(range) where ptr[i] == 0x0A { out.append(i + 1) }; return
        }
        if let cptr = CFStringGetCStringPtr(string as CFString, CFStringBuiltInEncodings.macRoman.rawValue) {
            var cur = range.location, end = NSMaxRange(range)
            while cur < end, let hit = memchr(cptr.advanced(by: cur), 0x0A, end - cur) {
                let idx = UnsafeRawPointer(hit) - UnsafeRawPointer(cptr); out.append(idx + 1); cur = idx + 1
            }
            return
        }
        let chunk = min(1 << 14, range.length)
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: chunk) { p in
            var loc = range.location, end = NSMaxRange(range)
            while loc < end {
                let n = min(chunk, end - loc); string.getCharacters(p.baseAddress!, range: NSRange(location: loc, length: n))
                for i in 0..<n where p[i] == 0x0A { out.append(loc + i + 1) }; loc += n
            }
        }
    }

    mutating func update(editedRange: NSRange, delta: Int, in string: NSString) {
        let oldEnd = NSMaxRange(editedRange) - delta, first = line(at: editedRange.location) + 1
        var last = first; while last < starts.count && starts[last] <= oldEnd { last += 1 }
        var inserted: [Int] = []; Self.scanNewlines(in: string, range: editedRange, into: &inserted)
        starts.replaceSubrange(first..<last, with: inserted)
        if delta != 0 { for i in (first + inserted.count)..<starts.count { starts[i] += delta } }
        length = string.length
    }

    var lineCount: Int { starts.count }
    func line(at offset: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi { let mid = (lo + hi + 1) >> 1; if starts[mid] <= offset { lo = mid } else { hi = mid - 1 } }
        return lo
    }
    func range(ofLine line: Int) -> NSRange {
        let line = max(0, min(line, starts.count - 1)), start = starts[line]
        return NSRange(location: start, length: max(0, (line + 1 < starts.count ? starts[line + 1] - 1 : length) - start))
    }
}
