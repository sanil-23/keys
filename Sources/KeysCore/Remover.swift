import Foundation

/// Takes a key's value out of files.
public struct Remover {
    public enum Action: Equatable {
        /// Delete whole `NAME=value` lines, and hide the value wherever else it stands in the file.
        case edit(lines: Int, hidden: Int)
        case leave(String)
    }

    public struct Step: Equatable, Identifiable {
        public let path: String
        public let kind: PlaceKind
        public let action: Action
        public var id: String { path }
        public var willChange: Bool { if case .edit = action { true } else { false } }
    }

    public struct Outcome {
        public var changed: [Step] = []
        public var left: [(path: String, why: String)] = []
    }

    let key: Key
    let home: String
    private let matcher: Matcher

    public init(_ key: Key, home: String) {
        self.key = key
        self.home = home
        matcher = Matcher([key])
    }

    public func plan(_ paths: [String]) -> [Step] {
        paths.compactMap { path in
            let kind = Scanner.kind(path, home: home)
            do {
                guard let work = try look(path, kind, flags: O_RDONLY, { $1 }) else { return nil }
                return Step(path: path, kind: kind, action: work.why.map(Action.leave) ?? .edit(lines: work.lines.count, hidden: work.hide.count))
            } catch { return Step(path: path, kind: kind, action: .leave(error.localizedDescription)) }
        }
    }

    public func apply(_ steps: [Step]) -> Outcome {
        var out = Outcome()
        for step in steps {
            if case .leave(let why) = step.action { out.left.append((step.path, why)); continue }
            do {
                let done: Step? = try look(step.path, step.kind, flags: O_RDWR) { fd, work in
                    if let why = work.why { throw KeysError(why) }
                    try change(fd, work)
                    guard try matcher.places(inFile: fd).isEmpty else { throw KeysError("The value is still there, so something else may be writing to this file.") }
                    return Step(path: step.path, kind: step.kind, action: .edit(lines: work.lines.count, hidden: work.hide.count))
                }
                if let done { out.changed.append(done) }
            } catch { out.left.append((step.path, error.localizedDescription)) }
        }
        return out
    }

    private struct Work {
        var lines: [Range<Int>] = []
        var hide: [Range<Int>] = []
        var why: String?
    }

    /// Opens the file, works out what to do, and hands both to `body`. Nil if the value is not there.
    private func look<T>(_ path: String, _ kind: PlaceKind, flags: Int32, _ body: (Int32, Work) throws -> T) throws -> T? {
        let fd = open(path, flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw KeysError("Cannot open it: \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw KeysError("It is not an ordinary file.") }
        let found = try matcher.places(inFile: fd)
        guard !found.isEmpty else { return nil }

        var work = Work()
        var head = [UInt8](repeating: 0, count: 8192)
        let n = max(0, pread(fd, &head, head.count, 0))
        if head.starts(with: Array("SQLite format 3\0".utf8)) || path.hasSuffix("-wal") || path.hasSuffix("-journal") {
            work.why = "It is a database. Changing it from outside could damage it."
        } else if head[..<n].contains(0), kind != .build {
            work.why = "It is not a text file. Changing it could damage it."
        }
        if EnvFile.looksLikeOne(path), info.st_size < 4_000_000 {
            var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
            if pread(fd, &bytes, bytes.count, 0) == bytes.count { work.lines = EnvFile(bytes).entries.filter { $0.value == key.value }.map(\.range) }
        }
        // Spellings of one value can overlap. Join them, so that each byte is hidden once.
        for place in found.map({ $0.offset..<($0.offset + $0.length) }).sorted(by: { $0.lowerBound < $1.lowerBound })
        where !work.lines.contains(where: { $0.contains(place.lowerBound) }) {
            if let last = work.hide.last, place.lowerBound < last.upperBound {
                work.hide[work.hide.count - 1] = last.lowerBound..<max(last.upperBound, place.upperBound)
            } else { work.hide.append(place) }
        }
        return try body(fd, work)
    }

    private func change(_ fd: Int32, _ work: Work) throws {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw KeysError(String(cString: strerror(errno))) }
        // Stars of the same length, written in place. An agent may be adding to this file right
        // now, so it must stay the same file with everything else in the same position.
        for range in work.hide {
            let stars = [UInt8](repeating: 42, count: range.count)
            guard pwrite(fd, stars, stars.count, off_t(range.lowerBound)) == stars.count else { throw KeysError(String(cString: strerror(errno))) }
        }
        if !work.lines.isEmpty {
            var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
            guard pread(fd, &bytes, bytes.count, 0) == bytes.count else { throw KeysError("It changed while being read.") }
            for range in work.lines.reversed() { bytes.removeSubrange(range) }
            guard pwrite(fd, bytes, bytes.count, 0) == bytes.count, ftruncate(fd, off_t(bytes.count)) == 0 else { throw KeysError(String(cString: strerror(errno))) }
        } else {
            // Agents list their sessions by time, so a hidden value should not reorder them.
            futimens(fd, [info.st_atimespec, info.st_mtimespec])
        }
        fsync(fd)
    }
}

/// Looks for values in everything git has kept. It only reports: taking something out of history
/// means rewriting it, for everyone who has a copy.
public struct History {
    public struct Find: Equatable {
        public let key: UUID
        public let commit: String
        /// Branches on a server that hold this commit, as far as this copy knows.
        public let remotes: [String]
    }

    public static func search(_ root: String, _ keys: [Key]) throws -> [Find] {
        // Stands before each commit. It is random, so nothing inside a commit can look like it.
        let mark = Data(UUID().uuidString.utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = git(root) + ["log", "--all", "-p", "-m", "--no-color", "--no-ext-diff", "--no-textconv", "--text", "--format=\(String(decoding: mark, as: UTF8.self))%H%n%an%n%ae%n%B"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let matcher = Matcher(keys)
        var seen = Set<String>(), found: [(UUID, String)] = []
        var commit = "", buffer = Data()
        func use(_ record: Data) {
            record.withUnsafeBytes { matcher.each(in: $0) { _, _, key in if seen.insert("\(key)\(commit)").inserted { found.append((key, commit)) } } }
        }
        while true {
            let more = pipe.fileHandleForReading.availableData
            buffer += more
            while let at = buffer.range(of: mark), buffer.endIndex - at.upperBound >= 64 {
                use(buffer[..<at.lowerBound])
                commit = String(decoding: buffer[at.upperBound...].prefix { $0 != 10 }, as: UTF8.self)
                buffer = Data(buffer[at.upperBound...])
            }
            if more.isEmpty { use(buffer); break }
            if buffer.count > 32 << 20 {
                use(buffer)
                buffer = Data(buffer.suffix(max(matcher.longest, 110)))
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw KeysError("git could not read the history of \(root).") }
        return try found.map { Find(key: $0, commit: $1, remotes: try remotes(root, $1)) }
    }

    private static func git(_ root: String) -> [String] { ["-C", root, "-c", "core.fsmonitor=false", "-c", "log.showSignature=false"] }

    private static func remotes(_ root: String, _ commit: String) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = git(root) + ["branch", "-r", "--contains", commit, "--format=%(refname:short)"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }
}
