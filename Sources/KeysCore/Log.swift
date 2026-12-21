import Foundation

/// Who asked: taken from what agents put in the environment, and from the programs that started us.
public struct Caller: Codable, Equatable {
    public var agent: String
    public var session: String?

    public init(agent: String, session: String? = nil) {
        self.agent = agent
        self.session = session
    }

    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> Caller {
        let parents = parentNames()
        func has(_ s: String) -> Bool { parents.contains { $0.lowercased().contains(s) } }
        let claude = environment["CLAUDE_CODE_SESSION_ID"]
        // The nearest agent wins: Codex may be started from inside Claude Code.
        let nearest = parents.lazy.compactMap { name -> String? in
            let n = name.lowercased()
            return n.contains("codex") ? "Codex" : n.contains("hermes") ? "Hermes" : n.contains("cursor") ? "Cursor"
                : n.contains("claude") ? "Claude Code" : nil
        }.first
        switch nearest {
        case "Codex"?: return Caller(agent: "Codex", session: environment["CODEX_THREAD_ID"] ?? environment["CODEX_SESSION_ID"])
        case let other? where other != "Claude Code": return Caller(agent: other, session: nil)
        default: break
        }
        if nearest != nil || claude != nil || environment["CLAUDECODE"] != nil { return Caller(agent: "Claude Code", session: claude) }
        return Caller(agent: "you", session: nil)
    }

    static func parentNames() -> [String] {
        var out: [String] = []
        var pid = getppid()
        while pid > 1, out.count < 25 {
            var buffer = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &buffer, 4096) > 0 { out.append((String(cString: buffer) as NSString).lastPathComponent) }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            pid = pid_t(info.pbi_ppid)
        }
        return out
    }
}

public struct Event: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var time = Date()
    /// used, refused, added, allowed, disallowed, changed, cleaned, removed, requested
    public var what: String
    public var keys: [String]
    public var project: String?
    public var folder: String?
    public var caller: Caller
    public var detail: String?

    public init(_ what: String, keys: [String], project: Project? = nil, caller: Caller, detail: String? = nil) {
        self.what = what
        self.keys = keys
        self.project = project?.root
        self.folder = project?.folder
        self.caller = caller
        self.detail = detail
    }
}

/// One line for each event, added at the end. It holds names and never values.
public struct Log {
    let places: Places
    public init(_ places: Places) { self.places = places }

    public func add(_ event: Event) throws {
        try places.prepare()
        var line = try jsonEncoder.encode(event)
        line.append(10)
        let fd = open(places.log, O_CREAT | O_WRONLY | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw KeysError("Cannot write the activity log: \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        let wrote = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard wrote == line.count else { throw KeysError("Cannot write the activity log: the disk may be full.") }
    }

    public func read() -> [Event] {
        guard let data = FileManager.default.contents(atPath: places.log) else { return [] }
        return data.split(separator: 10).compactMap { try? jsonDecoder.decode(Event.self, from: $0) }
    }
}

/// Something an agent asked a person to decide. Nothing happens until the person does it.
public struct Request: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var time = Date()
    /// "access", "removal", "import", or "add"
    public var kind: String
    public var key: String
    public var folder: String?
    public var files: [String]?
    public var variable: String?
    public var note: String?
    public var keyNotes: [String: String]?
    public var reason: String
    public var caller: Caller
}

public struct Requests {
    let places: Places
    public init(_ places: Places) { self.places = places }

    public func read() -> [Request] {
        FileManager.default.contents(atPath: places.requests).flatMap { try? jsonDecoder.decode([Request].self, from: $0) } ?? []
    }

    public func add(
        kind: String,
        key: String,
        folder: String?,
        files: [String]? = nil,
        variable: String? = nil,
        note: String? = nil,
        keyNotes: [String: String]? = nil,
        reason: String,
        caller: Caller
    ) throws {
        try update { list in
            list.removeAll { $0.kind == kind && $0.key == key && $0.folder == folder && $0.files == files }
            list.append(Request(
                kind: kind,
                key: key,
                folder: folder,
                files: files,
                variable: variable,
                note: note,
                keyNotes: keyNotes,
                reason: String(reason.prefix(300)),
                caller: caller
            ))
            if list.count > 100 { list.removeFirst(list.count - 100) }
        }
    }

    public func drop(_ test: (Request) -> Bool) throws { try update { $0.removeAll(where: test) } }

    private func update(_ body: (inout [Request]) -> Void) throws {
        try places.prepare()
        try withFileLock(places.support + "/requests.lock") {
            var list = read()
            body(&list)
            try writePrivate(try jsonEncoder.encode(list), to: places.requests)
        }
    }
}
