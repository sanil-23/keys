import Foundation

public enum PlaceKind: String, Codable, CaseIterable {
    case settings = "settings files"
    case agents = "agent records"
    case build = "build leftovers"
    case git = "git's own files"
    case other = "other files"
}

public struct Hit: Codable, Equatable, Identifiable {
    public var path: String
    public var keys: [UUID]
    public var kind: PlaceKind
    public var id: String { path }
}

public struct ScanState: Codable, Equatable {
    public var started: Date?
    public var lastFull: Date?
    public var finished: Date?
    public var files = 0
    public var unreadable = 0
    /// Which keys were looked for, and since when each has had its value. No values.
    public var looked: [UUID: Date] = [:]
    public var roots: [String] = []
    public var hits: [Hit] = []
    public init() {}
}

public struct Config: Codable, Equatable {
    public var roots: [String]
    public var skip: [String]
    public var mcpEnabled: Bool
    public var mcpPort: UInt16

    public init(roots: [String], skip: [String], mcpEnabled: Bool = true, mcpPort: UInt16 = 27182) {
        self.roots = roots
        self.skip = skip
        self.mcpEnabled = mcpEnabled
        self.mcpPort = mcpPort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roots = try c.decodeIfPresent([String].self, forKey: .roots) ?? Self.standard.roots
        skip = try c.decodeIfPresent([String].self, forKey: .skip) ?? Self.standard.skip
        mcpEnabled = try c.decodeIfPresent(Bool.self, forKey: .mcpEnabled) ?? true
        mcpPort = try c.decodeIfPresent(UInt16.self, forKey: .mcpPort) ?? 27182
    }

    public static let standard = Config(
        roots: ["~/Projects", "~/.claude", "~/.codex", "~/.hermes", "~/.config", "~/Library/LaunchAgents", "~/Library/Developer/Xcode/DerivedData"],
        skip: ["node_modules", "target", ".venv", "venv", ".cargo", ".rustup"],
        mcpEnabled: true,
        mcpPort: 27182)

    public static func read(_ places: Places) -> Config {
        FileManager.default.contents(atPath: places.config).flatMap { try? jsonDecoder.decode(Config.self, from: $0) } ?? standard
    }

    public func save(_ places: Places) throws {
        try places.prepare()
        try writePrivate(try jsonEncoder.encode(self), to: places.config)
    }
}

/// Finds the files that hold a key's value, and remembers them. After the first time it opens only
/// the files that changed.
public struct Scanner {
    let places: Places
    let config: Config

    public init(_ places: Places) {
        self.places = places
        config = Config.read(places)
    }

    public func state() -> ScanState {
        FileManager.default.contents(atPath: places.scan).flatMap { try? jsonDecoder.decode(ScanState.self, from: $0) } ?? ScanState()
    }

    public static func kind(_ path: String, home: String) -> PlaceKind {
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains(".git") { return .git }
        if [".claude", ".codex", ".hermes"].contains(where: { path.hasPrefix(home + "/" + $0 + "/") }) { return .agents }
        if !Set(parts.dropLast()).isDisjoint(with: ["build", "dist", "DerivedData", "Intermediates.noindex", ".next", ".turbo", ".expo", ".cache"]) { return .build }
        return EnvFile.looksLikeOne(path) ? .settings : .other
    }

    private struct File { let path: String; let check: Bool }

    @discardableResult
    public func run(_ keys: [Key], full: Bool = false, wait: Bool = true, progress: ((Int) -> Void)? = nil) throws -> ScanState {
        try places.prepare()
        return try withFileLock(places.support + "/scan.lock", wait: wait) { try locked(keys, full: full, progress: progress) }
    }

    private func locked(_ keys: [Key], full: Bool, progress: ((Int) -> Void)?) throws -> ScanState {
        let old = state()
        let roots = config.roots.map(places.full).filter { FileManager.default.fileExists(atPath: $0) }
        let now = Date()
        var everything = full || old.started == nil || Set(roots) != Set(old.roots)
            || keys.contains { key in old.looked[key.id].map { abs($0.timeIntervalSince(key.valueChanged)) > 1 } ?? true }
        // The quick way trusts the times on files, so look at everything again once a week.
        if let last = old.lastFull, now.timeIntervalSince(last) > 7 * 86400 { everything = true }
        let since = everything ? nil : old.started.map { Int($0.timeIntervalSince1970) - 2 }

        let matcher = Matcher(keys)
        let alive = Set(keys.map(\.id))
        let before = Dictionary(old.hits.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var hits: [Hit] = []
        var count = 0, unreadable = 0
        let lock = NSLock()

        func look(_ batch: [File]) {
            DispatchQueue.concurrentPerform(iterations: batch.count) { n in
                let file = batch[n]
                var ids: [UUID]?
                if file.check {
                    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    if fd >= 0 {
                        ids = (try? matcher.places(inFile: fd)).map { Array(Set($0.map(\.key))) }
                        close(fd)
                    }
                    if ids == nil { lock.withLock { unreadable += 1 } }
                } else { ids = before[file.path]?.keys.filter(alive.contains) }
                if let ids, !ids.isEmpty {
                    let hit = Hit(path: file.path, keys: ids.sorted { $0.uuidString < $1.uuidString }, kind: Self.kind(file.path, home: places.home))
                    lock.withLock { hits.append(hit) }
                }
            }
            count += batch.count
            progress?(count)
        }

        var batch: [File] = []
        func take(_ path: String, _ info: stat, moved: Bool) {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= matcher.window else { return }
            // Not on this disk, only in iCloud: opening it would download it.
            guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return }
            let changed = since.map { moved || info.st_mtimespec.tv_sec >= $0 || info.st_ctimespec.tv_sec >= $0 } ?? true
            batch.append(File(path: path, check: changed))
            if batch.count >= 4000 { look(batch); batch = [] }
        }

        for root in roots { walk(root, since: since, take) }
        // Files that lie directly in the home folder, such as .zshrc.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: places.home)) ?? [] where name.hasPrefix(".") {
            var info = stat()
            let path = places.home + "/" + name
            if lstat(path, &info) == 0 { take(path, info, moved: false) }
        }
        look(batch)

        var new = ScanState()
        new.started = now
        new.lastFull = everything ? now : old.lastFull
        new.finished = Date()
        new.files = count
        new.unreadable = unreadable
        new.looked = Dictionary(uniqueKeysWithValues: keys.map { ($0.id, $0.valueChanged) })
        new.roots = roots
        new.hits = hits.sorted { $0.path < $1.path }
        try writePrivate(try jsonEncoder.encode(new), to: places.scan)
        return new
    }

    private func walk(_ root: String, since: Int?, _ take: (String, stat, Bool) -> Void) {
        let skip = Set(config.skip)
        var argument: [UnsafeMutablePointer<CChar>?] = [strdup(root), nil]
        defer { free(argument[0]) }
        guard let tree = fts_open(&argument, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(tree) }
        while let entry = fts_read(tree) {
            let e = entry.pointee
            guard let info = e.fts_statp?.pointee else { continue }
            switch Int32(e.fts_info) {
            case FTS_D:
                let path = String(cString: e.fts_path)
                let name = (path as NSString).lastPathComponent
                // Git packs its objects, so a value is never readable there. See `History`.
                if e.fts_level > 0, skip.contains(name) || (name == "objects" && path.contains("/.git/")) || path == places.support {
                    fts_set(tree, entry, FTS_SKIP)
                    continue
                }
                // A folder that was moved here brings files whose own times did not change. Moving
                // changes the folder's status time but not the time of its contents.
                let moved = since.map { info.st_ctimespec.tv_sec >= $0 && info.st_mtimespec.tv_sec < $0 } ?? false
                entry.pointee.fts_number = moved || e.fts_parent.pointee.fts_number == 1 ? 1 : 0
            case FTS_F:
                take(String(cString: e.fts_path), info, e.fts_parent.pointee.fts_number == 1)
            default: break
            }
        }
    }
}
