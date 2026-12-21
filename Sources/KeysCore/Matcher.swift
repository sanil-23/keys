import Foundation

/// Finds many values in a large amount of data in one pass (the Wu-Manber method): it looks at two
/// bytes at a time, and skips ahead by as much as no value could start in.
public final class Matcher {
    struct Pattern { let bytes: [UInt8]; let key: UUID }
    let patterns: [Pattern]
    let window: Int
    let longest: Int
    private let shift: [UInt8]
    private var buckets: [UInt16: [Int]] = [:]

    public init(_ keys: [Key]) {
        patterns = keys.flatMap { key in Matcher.spellings(of: key.value).map { Pattern(bytes: $0, key: key.id) } }
        window = min(patterns.map(\.bytes.count).min() ?? 8, 200)
        longest = patterns.map(\.bytes.count).max() ?? 0
        var shift = [UInt8](repeating: UInt8(window - 1), count: 65536)
        for (n, p) in patterns.enumerated() {
            for j in 1..<window {
                let h = UInt16(p.bytes[j - 1]) | UInt16(p.bytes[j]) << 8
                shift[Int(h)] = min(shift[Int(h)], UInt8(window - 1 - j))
                if j == window - 1 { buckets[h, default: []].append(n) }
            }
        }
        self.shift = shift
    }

    /// A value as it is, as JSON-escaped, as URL-encoded, as Base64, and as lowercase hex.
    static func spellings(of value: String) -> [[UInt8]] {
        let raw = Data(value.utf8)
        var out = [Array(raw)]
        for options in [JSONSerialization.WritingOptions.fragmentsAllowed, [.fragmentsAllowed, .withoutEscapingSlashes]] {
            if let json = try? JSONSerialization.data(withJSONObject: value, options: options) { out.append(Array(json.dropFirst().dropLast())) }
        }
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if let web = value.addingPercentEncoding(withAllowedCharacters: plain) { out.append(Array(web.utf8)) }
        out.append(Array(raw.base64EncodedString().utf8))
        out.append(Array(raw.map { String(format: "%02x", $0) }.joined().utf8))
        var seen = Set<[UInt8]>()
        return out.filter { seen.insert($0).inserted }
    }

    /// Calls `body` with the place, length and key of each value found.
    func each(in data: UnsafeRawBufferPointer, _ body: (Int, Int, UUID) -> Void) {
        guard !patterns.isEmpty, data.count >= window, let base = data.baseAddress else { return }
        shift.withUnsafeBufferPointer { shift in
            let p = base.assumingMemoryBound(to: UInt8.self)
            var i = window - 1
            while i < data.count {
                let h = UInt16(p[i - 1]) | UInt16(p[i]) << 8
                let s = shift[Int(h)]
                if s > 0 { i += Int(s); continue }
                let start = i - window + 1
                for n in buckets[h] ?? [] {
                    let bytes = patterns[n].bytes
                    if start + bytes.count <= data.count, memcmp(p + start, bytes, bytes.count) == 0 { body(start, bytes.count, patterns[n].key) }
                }
                i += 1
            }
        }
    }

    /// Reads a file in pieces that overlap, so that nothing is missed between two of them.
    func places(inFile fd: Int32) throws -> [(offset: Int, length: Int, key: UUID)] {
        guard !patterns.isEmpty else { return [] }
        let piece = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: piece + longest, alignment: 16)
        defer { buffer.deallocate() }
        var out: [(offset: Int, length: Int, key: UUID)] = []
        var kept = 0, from = 0
        while true {
            let n = pread(fd, buffer + kept, piece, off_t(from + kept))
            if n < 0 { throw KeysError(String(cString: strerror(errno))) }
            if n == 0 { break }
            let total = kept + n
            let keep = min(total, longest - 1)
            each(in: UnsafeRawBufferPointer(start: buffer, count: total)) { at, length, key in
                // What ends inside the part kept from before was already seen.
                if at + length > kept || from == 0 { out.append((from + at, length, key)) }
            }
            memmove(buffer, buffer + total - keep, keep)
            from += total - keep
            kept = keep
        }
        return out
    }
}

/// Hides values in a program's output as it streams by.
public final class Masker {
    private let matcher: Matcher
    private let names: [UUID: String]
    private var held: [UInt8] = []

    public init(_ keys: [Key]) {
        matcher = Matcher(keys)
        names = Dictionary(uniqueKeysWithValues: keys.map { ($0.id, $0.name) })
    }

    public func pass(_ data: Data, last: Bool = false) -> Data {
        held += data
        guard !matcher.patterns.isEmpty else { defer { held = [] }; return Data(held) }
        var hits: [(Int, Int, UUID)] = []
        held.withUnsafeBytes { matcher.each(in: $0) { hits.append(($0, $1, $2)) } }
        hits.sort { ($0.0, -$0.1) < ($1.0, -$1.1) }
        // Hold back an end that may be the start of a value. Let everything else through at once.
        var stop = held.count
        if !last {
            let first = max(0, held.count - matcher.longest + 1)
            search: for i in first..<max(first, held.count) {
                for p in matcher.patterns where held.count - i < p.bytes.count && held[i...].elementsEqual(p.bytes.prefix(held.count - i)) {
                    stop = i
                    break search
                }
            }
        }
        var out = Data(), at = 0
        for (start, length, key) in hits where start >= at && start < stop {
            out += held[at..<start]
            out += Data("[hidden: \(names[key] ?? "key")]".utf8)
            at = start + length
        }
        if at < stop { out += held[at..<stop] }
        held.removeFirst(max(at, stop))
        return out
    }

    public static func mask(_ text: String, _ keys: [Key]) -> String {
        String(decoding: Masker(keys).pass(Data(text.utf8), last: true), as: UTF8.self)
    }
}
