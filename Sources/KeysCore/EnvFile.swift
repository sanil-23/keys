import Foundation

/// Reads `NAME=value` lines from `.env` files and shell startup files.
public struct EnvFile {
    public struct Entry: Equatable {
        public let variable: String
        public let value: String
        /// The bytes of the whole assignment, with its line break.
        public let range: Range<Int>
    }

    public let entries: [Entry]

    public static let shellFiles: Set = [".zshrc", ".zshenv", ".zprofile", ".zlogin", ".profile", ".bashrc", ".bash_profile"]

    public static func looksLikeOne(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env") || name == ".envrc" || shellFiles.contains(name)
    }

    public init(path: String) throws {
        guard let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int else { throw KeysError("Cannot read \(path).") }
        guard size < 4_000_000 else { throw KeysError("\(path) is too large to be a settings file.") }
        guard let data = FileManager.default.contents(atPath: path) else { throw KeysError("Cannot read \(path).") }
        self.init([UInt8](data))
    }

    public init(_ bytes: [UInt8]) {
        let newline = UInt8(10), quote = UInt8(34), tick = UInt8(39), slash = UInt8(92)
        var found: [Entry] = []
        var start = 0
        while start < bytes.count {
            var end = bytes[start...].firstIndex(of: newline) ?? bytes.count
            defer { start = end + 1 }
            var i = start
            func skipSpace() { while i < end, bytes[i] == 32 || bytes[i] == 9 { i += 1 } }
            skipSpace()
            if bytes[i..<end].starts(with: Array("export ".utf8)) { i += 7; skipSpace() }
            let nameStart = i
            while i < end, bytes[i] == 95 || (48...57).contains(bytes[i]) || (65...90).contains(bytes[i]) || (97...122).contains(bytes[i]) { i += 1 }
            guard i > nameStart, !(48...57).contains(bytes[nameStart]) else { continue }
            let name = String(decoding: bytes[nameStart..<i], as: UTF8.self)
            skipSpace()
            guard i < end, bytes[i] == 61 else { continue }
            i += 1
            skipSpace()
            var value: [UInt8]
            if i < end, bytes[i] == quote || bytes[i] == tick {
                let mark = bytes[i]
                var j = i + 1
                value = []
                while j < bytes.count, bytes[j] != mark {
                    if mark == quote, bytes[j] == slash, j + 1 < bytes.count {
                        j += 1
                        value.append(bytes[j] == UInt8(ascii: "n") ? newline : bytes[j])
                    } else { value.append(bytes[j]) }
                    j += 1
                }
                guard j < bytes.count else { continue }
                // A quoted value may run over several lines.
                end = bytes[j...].firstIndex(of: newline) ?? bytes.count
                let rest = bytes[(j + 1)..<end].drop { $0 == 32 || $0 == 9 || $0 == 13 }
                // Something else follows on the line, so it is not a plain assignment.
                guard rest.isEmpty || rest.first == 35 else { continue }
            } else {
                value = Array(bytes[i..<end])
                if let hash = value.indices.first(where: { $0 > 0 && value[$0] == 35 && (value[$0 - 1] == 32 || value[$0 - 1] == 9) }) {
                    value.removeSubrange(hash...)
                }
                while let last = value.last, last == 32 || last == 9 || last == 13 { value.removeLast() }
            }
            found.append(Entry(variable: name, value: String(decoding: value, as: UTF8.self), range: start..<min(end + 1, bytes.count)))
        }
        entries = found
    }

    /// The entries that look like keys: by their name, or because they are an address with a password.
    public var likelyKeys: [Entry] {
        entries.filter { e in
            guard !e.value.hasPrefix("$"), (try? Vault.check(value: e.value)) != nil, (try? Vault.check(variable: e.variable)) != nil else { return false }
            if e.value.range(of: "^[a-z][a-z0-9+.-]*://[^/@\\s]*:[^/@\\s]+@", options: [.regularExpression, .caseInsensitive]) != nil { return true }
            if e.value.hasPrefix("http://") || e.value.hasPrefix("https://") || e.value.hasPrefix("/") || e.value.hasPrefix("~/") {
                return e.variable.range(of: "WEBHOOK|DSN", options: [.regularExpression, .caseInsensitive]) != nil
            }
            return e.variable.range(of: "KEY|TOKEN|SECRET|PASSWORD|PASSWD|CREDENTIAL|_PAT$|DSN|WEBHOOK", options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
}
