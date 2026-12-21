import Foundation
import KeysCore

/// The connection for agents: the Model Context Protocol, shared by stdio (`keys mcp`) and the
/// in-app HTTP server. No tool here returns a value or changes who may use a key.
final class AgentServer {
    let service: Service
    private let output = NSLock()
    private let running = NSLock()
    private var children: [String: (session: String?, pid: pid_t)] = [:]
    private var cancelled: Set<String> = []
    private let work = DispatchQueue(label: "tools", attributes: .concurrent)

    /// Called after a mutating or notable MCP action (e.g. `keys_run`, `keys_request`) so the app UI can refresh.
    var onActivity: (@Sendable () -> Void)?

    init(_ service: Service, onActivity: (@Sendable () -> Void)? = nil) {
        self.service = service
        self.onActivity = onActivity
    }

    static let instructions = """
    Keys (API keys, tokens, database addresses) on this Mac are kept in a vault, and each project may use only \
    some of them. When a command needs a key, run it with keys_run instead of looking for .env files or asking \
    for the value. Never print a key, and never write one to a file. To load keys from .env files into the Keys \
    app, use keys_import; to ask the person to add a key by hand, allow a key, or remove one, use keys_request. \
    Only the person can approve vault changes with Touch ID in the Keys app.
    """

    static let tools: [[String: Any]] = {
        func tool(_ name: String, _ text: String, _ fields: [String: Any], _ required: [String], readOnly: Bool) -> [String: Any] {
            ["name": name, "description": text, "annotations": ["readOnlyHint": readOnly],
             "inputSchema": ["type": "object", "properties": fields, "required": required, "additionalProperties": false] as [String: Any]]
        }
        let string = ["type": "string"], strings: [String: Any] = ["type": "array", "items": ["type": "string"]]
        func s(_ d: String) -> [String: Any] { string.merging(["description": d]) { a, _ in a } }
        return [
            tool("keys_list", "List the keys in the vault: names, notes, and the projects that may use each. Give a folder to see only what is allowed there. Never returns values.",
                 ["folder": s("Absolute path of a project folder. Optional.")], [], readOnly: true),
            tool("keys_where", "Show which projects use a key, who used it last, and which files on this Mac hold a copy of it. Answers from a saved index, so there is no need to search files.",
                 ["name": s("The key's name, from keys_list.")], ["name"], readOnly: true),
            tool("keys_run", "Run a command with the project's allowed keys in its environment. The command is a list: the program, then each argument. There is no shell, so for pipes use [\"sh\", \"-c\", \"…\"]. Key values in the output are hidden. Each use is recorded.",
                 ["command": strings, "folder": s("Absolute path to run in. It decides the project, and so the keys."),
                  "only": strings.merging(["description": "Give the command only these keys. Better than all of them."]) { a, _ in a },
                  "use": strings.merging(["description": "Choose a key by name if several are allowed for one variable."]) { a, _ in a },
                  "timeout_seconds": ["type": "number", "description": "Stop after this long. Default 120, at most 1800."]], ["command", "folder"], readOnly: false),
            tool("keys_import", "Scan .env or shell files (or a project folder) for likely keys and queue an import request in the Keys app for the person to approve with Touch ID. A remark/note is mandatory. Duplicate key values across repos are merged into one key with multiple allowed repos. Never reads or returns key values to the agent.",
                 ["folder": s("Absolute path of a project folder to scan for .env files. Optional."),
                  "files": strings.merging(["description": "Specific .env or settings file paths to import from. Optional."]) { a, _ in a },
                  "note": s("Mandatory remark explaining what these keys are for (service, account, or purpose in the repo)."),
                  "notes": ["type": "object", "additionalProperties": ["type": "string"], "description": "Optional per-key remarks keyed by variable or key name, overriding note for specific keys."],
                  "reason": s("Why, in one short sentence. Optional.")],
                 ["note"], readOnly: false),
            tool("keys_request", "Ask the person to allow a key in a project, add a new key by hand, or remove a key from the vault and from all files. Nothing happens until they decide in the Keys app.",
                 ["name": s("The key's name."),
                  "kind": ["type": "string", "enum": ["access", "removal", "add"]],
                  "folder": s("Absolute path of the project (required for access, optional for add)."),
                  "variable": s("Environment variable name, for add. Optional."),
                  "note": s("Mandatory remark about what the key is for when kind is add."),
                  "reason": s("Why, in one short sentence.")],
                 ["name", "kind", "reason"], readOnly: false),
        ]
    }()

    // MARK: - Stdio Transport

    func run() {
        signal(SIGPIPE, SIG_IGN)
        let caller = Caller.current()
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty else { continue }
            guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Not JSON"]])
                continue
            }
            handleAsync(message, caller: caller, sessionID: nil) { [self] response in
                if let response { send(response) }
            }
        }
        // The agent has gone, so nothing it started should stay.
        stopAllChildren()
    }

    private func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) else { return }
        data.append(10)
        output.withLock { FileHandle.standardOutput.write(data) }
    }

    // MARK: - Shared JSON-RPC Dispatch

    func handleAsync(
        _ message: [String: Any],
        caller: Caller,
        sessionID: String?,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        let method = message["method"] as? String
        let parameters = message["params"] as? [String: Any] ?? [:]
        guard let id = message["id"], !(id is NSNull) else {
            if method == "notifications/cancelled", let which = parameters["requestId"] {
                cancelRequest("\(sessionID ?? "stdio"):\(which)")
            }
            completion(nil)
            return
        }

        func reply(_ result: [String: Any]) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "result": result]
        }

        switch method {
        case "initialize":
            let known = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
            let wanted = parameters["protocolVersion"] as? String ?? ""
            completion(reply([
                "protocolVersion": known.contains(wanted) ? wanted : known[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "keys", "version": "1.0.0"],
                "instructions": Self.instructions,
            ]))
        case "ping":
            completion(reply([:]))
        case "tools/list":
            completion(reply(["tools": Self.tools]))
        case "tools/call":
            let key = "\(sessionID ?? "stdio"):\(id)"
            work.async { [self] in
                let name = parameters["name"] as? String ?? ""
                do {
                    let (text, bad) = try call(name, parameters["arguments"] as? [String: Any] ?? [:], requestKey: key, sessionID: sessionID, caller: caller)
                    completion(reply(["content": [["type": "text", "text": text]], "isError": bad]))
                } catch {
                    completion(reply(["content": [["type": "text", "text": error.localizedDescription]], "isError": true]))
                }
            }
        default:
            completion(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method"]])
        }
    }

    func cancelRequest(_ requestKey: String) {
        running.withLock {
            cancelled.insert(requestKey)
            if let entry = children[requestKey] { kill(-entry.pid, SIGTERM) }
        }
    }

    func stopSession(_ sessionID: String) {
        running.withLock {
            for (key, entry) in children where entry.session == sessionID {
                cancelled.insert(key)
                kill(-entry.pid, SIGTERM)
            }
        }
    }

    func stopAllChildren() {
        running.withLock {
            children.values.forEach { kill(-$0.pid, SIGTERM) }
        }
    }

    static func caller(fromClientInfo clientInfo: [String: Any]?, userAgent: String?, sessionID: String?) -> Caller {
        let rawName = (clientInfo?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = (rawName?.isEmpty == false ? rawName : nil) ?? userAgent
        let lower = (candidate ?? "").lowercased()
        let agent: String
        if lower.contains("claude") { agent = "Claude Code" }
        else if lower.contains("codex") { agent = "Codex" }
        else if lower.contains("antigravity") { agent = "Antigravity" }
        else if lower.contains("cursor") { agent = "Cursor" }
        else if lower.contains("hermes") { agent = "Hermes" }
        else if let candidate, !candidate.isEmpty { agent = candidate }
        else { agent = "MCP client" }
        return Caller(agent: agent, session: sessionID)
    }

    // MARK: - Tool Execution

    private func call(_ tool: String, _ input: [String: Any], requestKey: String, sessionID: String?, caller: Caller) throws -> (String, Bool) {
        let places = service.places
        func text(_ name: String) throws -> String {
            guard let v = input[name] as? String, !v.isEmpty else { throw KeysError("“\(name)” is missing.") }
            return v
        }
        func folder() throws -> String {
            let f = places.full(try text("folder"))
            var isFolder: ObjCBool = false
            guard f.hasPrefix("/"), FileManager.default.fileExists(atPath: f, isDirectory: &isFolder), isFolder.boolValue else { throw KeysError("“folder” must be the absolute path of a folder that exists.") }
            return f
        }
        switch tool {
        case "keys_list":
            let data = try service.vault.read()
            if let rawFolder = input["folder"], !(rawFolder is NSNull) {
                let project = Project.of(try folder()), access = try Access(data, project: project)
                var lines = ["Project \(places.short(project.root))"]
                lines += access.keys.map {
                    let v = access.variable(for: $0)
                    return "- \(v)" + ($0.name == v ? "" : " (key \($0.name))") + " [\(data.fingerprint(for: $0))]" + ($0.note.isEmpty ? "" : ": \($0.note)")
                }
                lines += access.unclear.sorted { $0.key < $1.key }.map { "- \($0.key): choose one with “use”: \($0.value.joined(separator: ", "))" }
                if lines.count == 1 { lines.append("No keys are allowed here.") }
                return (lines.joined(separator: "\n"), false)
            }
            let lines = data.keys.sorted { $0.name < $1.name }.map {
                "- \($0.name) as \($0.variable) [\(data.fingerprint(for: $0))]"
                    + ($0.note.isEmpty ? "" : ": \($0.note)")
                    + "\n  allowed in: " + ($0.grants.isEmpty ? "nowhere" : $0.grants.map(places.short).joined(separator: ", "))
            }
            return (lines.isEmpty ? "The vault is empty." : lines.joined(separator: "\n"), false)
        case "keys_where":
            let data = try service.vault.read()
            let key = try service.vault.key(named: try text("name")), state = service.scanner.state()
            let w = service.whereabouts(key, state: state, events: service.log.read())
            var lines = ["\(key.name) [\(data.fingerprint(for: key))]" + (key.note.isEmpty ? "" : ": \(key.note)"), "Projects:"]
            for u in w.projects {
                lines.append("- \(places.short(u.root)): \(u.allowed.isEmpty ? "not allowed" : "allowed"), used \(u.runs) times" + (u.last.map { ", last by \($0.caller.agent) at \($0.time.formatted(.iso8601))" } ?? "") + ", \(u.files.count) files hold a copy")
                lines += u.files.prefix(20).map { "    \(places.short($0.path))" }
            }
            if w.projects.isEmpty { lines.append("- none") }
            if !w.elsewhere.isEmpty { lines.append("Copies elsewhere (\(w.elsewhere.count)):"); lines += w.elsewhere.prefix(20).map { "- \(places.short($0.path))" } }
            lines.append(state.looked[key.id] == nil ? "No scan for copies of this key yet." : "Copies as of \(state.finished!.formatted(.iso8601)).")
            return (lines.joined(separator: "\n"), false)
        case "keys_run":
            guard let command = input["command"] as? [String], let first = command.first, !first.isEmpty else { throw KeysError("“command” must be a list: the program, then each argument.") }
            let at = try folder()
            let ready = try service.prepare(command, folder: at, only: input["only"] as? [String] ?? [], use: input["use"] as? [String] ?? [], caller: caller)
            let seconds = min(max((input["timeout_seconds"] as? NSNumber)?.doubleValue ?? 120, 1), 1800)
            defer {
                running.withLock { children[requestKey] = nil; cancelled.remove(requestKey) }
                onActivity?()
            }
            let out = try Runner.collect(command, env: ready.env, folder: at, hide: ready.all, seconds: seconds) { pid in
                running.withLock {
                    children[requestKey] = (sessionID, pid)
                    if cancelled.contains(requestKey) { kill(-pid, SIGTERM) }
                }
            }
            var parts = [out.timedOut ? "Stopped after \(Int(seconds)) seconds." : "Exit code \(out.code)", "Keys given: " + ready.given.map { ready.variables[$0.id] ?? $0.variable }.joined(separator: ", ")]
            if !out.out.isEmpty { parts.append("Output:\n" + String(decoding: out.out, as: UTF8.self)) }
            if !out.err.isEmpty { parts.append("Errors:\n" + String(decoding: out.err, as: UTF8.self)) }
            if out.cut { parts.append("(The output was too long and was cut.)") }
            return (parts.joined(separator: "\n"), out.code != 0 || out.timedOut)
        case "keys_import":
            let defaultNote = (input["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var keyNotes: [String: String] = [:]
            if let rawNotes = input["notes"] as? [String: Any] {
                for (k, v) in rawNotes {
                    if let text = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                        keyNotes[k] = text
                    }
                }
            }
            guard !defaultNote.isEmpty || !keyNotes.isEmpty else {
                throw KeysError("A non-empty “note” (or “notes” map) is required when loading keys from a repo.")
            }

            var candidateFiles: [String] = []
            var targetFolder: String? = nil
            if let rawFolder = input["folder"], !(rawFolder is NSNull) {
                let f = try folder()
                targetFolder = f
                candidateFiles += service.settingsFiles(in: f)
            }
            if let explicit = input["files"] as? [String], !explicit.isEmpty {
                for raw in explicit {
                    let full = places.full(raw)
                    var isDir: ObjCBool = false
                    guard full.hasPrefix("/"), FileManager.default.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue else {
                        throw KeysError("“\(raw)” is not an existing file.")
                    }
                    candidateFiles.append(full)
                }
            }
            if targetFolder == nil && (input["files"] as? [String] ?? []).isEmpty {
                candidateFiles = service.settingsFiles()
            }
            var seenFiles = Set<String>()
            let uniqueFiles = candidateFiles.filter { seenFiles.insert($0).inserted }
            guard !uniqueFiles.isEmpty else {
                return ("No .env or settings files with likely keys were found.", false)
            }
            let candidates = try service.candidates(
                uniqueFiles,
                defaultNote: defaultNote.isEmpty ? nil : defaultNote,
                keyNotes: keyNotes.isEmpty ? nil : keyNotes
            )
            guard !candidates.isEmpty else {
                return ("No likely keys were found in \(uniqueFiles.map(places.short).joined(separator: ", ")).", false)
            }
            let vaultData = (try? service.vault.read()) ?? VaultData()
            let groups = Service.groupCandidates(candidates, vault: vaultData)
            let summaryNames = groups.map(\.name)
            let title = "\(groups.count) unique key\(groups.count == 1 ? "" : "s") from \(uniqueFiles.count) file\(uniqueFiles.count == 1 ? "" : "s")"
            let reason = (input["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (defaultNote.isEmpty ? "Load keys from files" : defaultNote)
            try service.requests.add(
                kind: "import",
                key: title,
                folder: targetFolder,
                files: uniqueFiles,
                note: defaultNote.isEmpty ? nil : defaultNote,
                keyNotes: keyNotes.isEmpty ? nil : keyNotes,
                reason: reason,
                caller: caller
            )
            try service.log.add(Event("requested", keys: summaryNames, project: targetFolder.map(Project.of), caller: caller, detail: "import"))
            onActivity?()
            var lines = ["Queued import request in the Keys app (\(title)). Tell the person to open Requests in Keys to review and approve with Touch ID."]
            for g in groups.prefix(25) {
                let placesList = g.entries.map { places.short($0.file) }.joined(separator: ", ")
                lines.append("- \(g.name) (\(g.variable)) [\(g.fingerprint)]" + (g.knownInVault ? " [already in vault]" : "") + ": \(g.note)\n  files: \(placesList)")
            }
            if groups.count > 25 { lines.append("… and \(groups.count - 25) more") }
            return (lines.joined(separator: "\n"), false)
        case "keys_request":
            let name = try text("name"), kind = try text("kind"), reason = try text("reason")
            guard ["access", "removal", "add"].contains(kind) else { throw KeysError("“kind” must be access, removal, or add.") }
            let at: String?
            if kind == "access" {
                at = try folder()
            } else if kind == "add", let rawFolder = input["folder"], !(rawFolder is NSNull) {
                at = try folder()
            } else {
                at = nil
            }
            let variable = kind == "add" ? (input["variable"] as? String) : nil
            let note = kind == "add" ? (input["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            if kind == "add", (note ?? "").isEmpty {
                throw KeysError("A non-empty “note” (remark explaining what this key is for) is required when requesting to add a key.")
            }
            try service.requests.add(kind: kind, key: name, folder: at, variable: variable, note: note, reason: reason, caller: caller)
            try service.log.add(Event("requested", keys: [name], project: at.map(Project.of), caller: caller, detail: kind))
            onActivity?()
            return ("Asked. The person decides in the Keys app. Tell them there is a request waiting.", false)
        default: throw KeysError("There is no tool called “\(tool)”.")
        }
    }
}
