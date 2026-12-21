import Foundation
import KeysCore

struct CommandTool {
    let service: Service
    let caller = Caller.current()
    var places: Places { service.places }

    init(_ service: Service) { self.service = service }

    static let help = """
    keys: one place for your keys, and a record of who uses them.

    See
      keys list                        every key, with its note and projects
      keys where NAME                  projects that use it, and files that hold a copy
      keys here [FOLDER]               keys allowed in this project
      keys log [NAME]                  who used what, and when
      keys history [NAME]              search git history for keys (slow)

    Use
      keys run -- COMMAND ...          run a command with this project's keys
          --only NAME                  give it only this key (repeat for more)
          --use NAME                   choose, if two keys fit one variable
      keys request NAME --why TEXT     ask the person for access here
      keys request-import [FILE ...]   ask the person to import keys from files
      keys request-removal NAME --why TEXT

    Change (asks for Touch ID)
      keys add NAME [--var VARIABLE] [--note TEXT] [--project FOLDER]
      keys import FILE ...             add the keys found in .env files
      keys allow NAME [FOLDER]         --exact: only this worktree or folder
      keys disallow NAME [FOLDER]
      keys note NAME TEXT
      keys policy [--shell on|off] [--block-env on|off] [--allow-cmd CMD ...] [--clear-cmds] [FOLDER]
      keys clean NAME                  take it out of all files, keep it in the vault
      keys remove NAME                 take it out of all files and the vault
          --dry-run                    only show what would happen
          --anyway                     delete it even if some copies have to stay

    Set up
      keys scan [--full]               look for copies now
      keys setup                       show what is connected
      keys setup command|claude|codex|antigravity|hourly [--http|--stdio] [--off]
      keys mcp [--http [--port N]]     the connection for agents (stdio, or HTTP server)
    """

    func run(_ arguments: [String]) -> Int32 {
        do { return try dispatch(arguments) } catch {
            say("keys: \(error.localizedDescription)", toError: true)
            return 1
        }
    }

    private func say(_ text: String, toError: Bool = false) {
        (toError ? FileHandle.standardError : .standardOutput).write(Data((text + "\n").utf8))
    }

    /// Options and plain words, in any order. An unknown option is an error, not a word.
    struct Parsed { var words: [String] = []; var flags: Set<String> = []; var values: [String: [String]] = [:] }

    private func parse(_ list: [String], flags: Set<String> = [], values: Set<String> = [], words: ClosedRange<Int>, usage: String) throws -> Parsed {
        var p = Parsed(), i = 0
        while i < list.count {
            let a = list[i]
            if flags.contains(a) { p.flags.insert(a) } else if values.contains(a) {
                guard i + 1 < list.count else { throw KeysError("\(a) needs a value.") }
                i += 1
                p.values[a, default: []].append(list[i])
            } else if a.hasPrefix("-") { throw KeysError("Unknown option \(a). Usage: keys \(usage)") } else { p.words.append(a) }
            i += 1
        }
        guard words.contains(p.words.count) else { throw KeysError("Usage: keys \(usage)") }
        return p
    }

    private func dispatch(_ arguments: [String]) throws -> Int32 {
        let rest = Array(arguments.dropFirst())
        let here = FileManager.default.currentDirectoryPath
        switch arguments.first {
        case nil, "help", "--help", "-h": say(Self.help)
        case "list": try list()
        case "where":
            let p = try parse(rest, words: 1...1, usage: "where NAME")
            try whereIs(p.words[0])
        case "here":
            let p = try parse(rest, words: 0...1, usage: "here [FOLDER]")
            let project = Project.of(p.words.first.map(places.full) ?? here)
            let access = try Access(try service.vault.read(), project: project)
            say("Project: \(places.short(project.root))" + (project.isWorktree ? "  (worktree \(places.short(project.checkout)))" : ""))
            if access.keys.isEmpty, access.unclear.isEmpty { say("No keys are allowed here.") }
            for k in access.keys {
                let v = access.variable(for: k)
                say("  \(v)" + (k.name == v ? "" : "  ← \(k.name)"))
            }
            for (v, names) in access.unclear.sorted(by: { $0.key < $1.key }) { say("  \(v)  ← choose with --use: \(names.joined(separator: ", "))") }
        case "run": return try runCommand(rest, here)
        case "log":
            let p = try parse(rest, words: 0...1, usage: "log [NAME]")
            let events = service.log.read().filter { e in p.words.first.map { e.keys.contains($0) } ?? true }.suffix(50)
            if events.isEmpty { say("Nothing yet.") }
            for e in events { say(Self.line(e, places)) }
        case "scan":
            let p = try parse(rest, flags: ["--full", "--quiet"], words: 0...0, usage: "scan [--full]")
            let quiet = p.flags.contains("--quiet")
            let state = try service.scan(full: p.flags.contains("--full"), wait: !quiet, progress: quiet ? nil : progress())
            if !quiet {
                clear()
                say("Looked at \(state.files) files. \(state.hits.count) hold a copy of a key." + (state.unreadable > 0 ? " \(state.unreadable) could not be read." : ""))
            }
        case "history": try history(rest)
        case "add":
            let p = try parse(rest, values: ["--var", "--note", "--project"], words: 1...1, usage: "add NAME [--var VARIABLE] [--note TEXT] [--project FOLDER]")
            let grants = try (p.values["--project"] ?? []).map { try service.ruleFolder($0) }
            let key = Key(name: p.words[0], variable: p.values["--var"]?.last ?? p.words[0], value: try secret("Value of \(p.words[0]) (not shown): "),
                          note: p.values["--note"]?.last ?? "", grants: grants)
            say("Added \(try service.add(key, caller: caller)).")
        case "import":
            let p = try parse(rest, words: 1...500, usage: "import FILE ...")
            let found = try service.candidates(p.words)
            guard !found.isEmpty else { say("No keys found there."); return 1 }
            for c in found { say("  \(c.key.name)  from \(places.short(c.file))  → " + (c.key.grants.isEmpty ? "no project" : c.key.grants.map(places.short).joined(separator: ", ")) + (c.known == nil ? "" : "  (already stored)")) }
            say("Added \(try service.bringIn(found, caller: caller).count) keys. The files are unchanged. To take a key out of them: keys clean NAME")
        case "allow":
            let p = try parse(rest, flags: ["--exact"], words: 1...2, usage: "allow NAME [FOLDER] [--exact]")
            let target = try service.allow(p.words[0], folder: p.words.count > 1 ? p.words[1] : here, exact: p.flags.contains("--exact"), caller: caller)
            say("\(places.short(target)) may now use \(p.words[0]).")
        case "disallow":
            let p = try parse(rest, words: 1...2, usage: "disallow NAME [FOLDER]")
            try service.disallow(p.words[0], folder: p.words.count > 1 ? p.words[1] : here, caller: caller)
            say("Done.")
        case "note":
            let p = try parse(rest, words: 2...2, usage: "note NAME TEXT")
            try service.setNote(p.words[0], p.words[1], caller: caller)
            say("Done.")
        case "policy":
            try policy(rest, here: here)
        case "request", "request-removal":
            let removal = arguments[0] == "request-removal"
            let p = try parse(rest, values: ["--why"], words: 1...1, usage: "\(arguments[0]) NAME --why TEXT")
            try service.requests.add(kind: removal ? "removal" : "access", key: p.words[0], folder: removal ? nil : here, reason: p.values["--why"]?.last ?? "", caller: caller)
            try service.log.add(Event("requested", keys: [p.words[0]], project: .of(here), caller: caller, detail: removal ? "removal" : "access"))
            say("Asked. The person decides in the Keys app.")
        case "request-import":
            let p = try parse(rest, values: ["--why"], words: 0...500, usage: "request-import [FILE ...] [--why TEXT]")
            let files = p.words.isEmpty ? service.settingsFiles(in: here) : p.words.map { places.full($0) }
            let candidates = try service.candidates(files)
            guard !candidates.isEmpty else { say("No likely keys found there."); return 1 }
            let title = "\(candidates.count) key\(candidates.count == 1 ? "" : "s") from \(files.count) file\(files.count == 1 ? "" : "s")"
            try service.requests.add(kind: "import", key: title, folder: here, files: files, reason: p.values["--why"]?.last ?? "Import keys from files", caller: caller)
            try service.log.add(Event("requested", keys: candidates.map(\.key.name), project: .of(here), caller: caller, detail: "import"))
            say("Asked. The person decides in the Keys app.")
        case "clean", "remove": return try take(arguments[0], rest)
        case "setup": try setup(rest)
        case "mcp": try runMCP(rest)
        default: throw KeysError("Unknown command “\(arguments[0])”. See: keys help")
        }
        return 0
    }

    private func runCommand(_ rest: [String], _ here: String) throws -> Int32 {
        guard let split = rest.firstIndex(of: "--"), split + 1 < rest.count else { throw KeysError("Usage: keys run [--only NAME] [--use NAME] -- COMMAND ...") }
        let p = try parse(Array(rest[..<split]), values: ["--only", "--use"], words: 0...0, usage: "run [--only NAME] [--use NAME] -- COMMAND ...")
        let command = Array(rest[(split + 1)...])
        let ready = try service.prepare(command, folder: here, only: p.values["--only"] ?? [], use: p.values["--use"] ?? [], caller: caller)
        return try Runner.inPlace(command, env: ready.env, folder: here, hide: ready.all)
    }

    private func list() throws {
        let data = try service.vault.read()
        let keys = data.keys.sorted { $0.name < $1.name }
        if keys.isEmpty { say("The vault is empty. Add a key with: keys add NAME, or: keys import FILE"); return }
        let state = service.scanner.state()
        for k in keys {
            let copies = state.hits.filter { $0.keys.contains(k.id) }.count
            say(k.name + (k.variable == k.name ? "" : "  (as \(k.variable))") + "  [\(data.fingerprint(for: k))]")
            if !k.note.isEmpty { say("    \(k.note)") }
            say("    allowed in: " + (k.grants.isEmpty ? "nowhere" : k.grants.map(places.short).joined(separator: ", ")))
            say("    copies in files: \(copies)")
        }
        if let when = state.finished { say("\nCopies as of \(when.formatted(date: .abbreviated, time: .shortened)).") } else { say("\nNot looked for copies yet. Run: keys scan") }
    }

    private func whereIs(_ name: String) throws {
        let data = try service.vault.read()
        let key = try service.vault.key(named: name)
        let state = service.scanner.state()
        let w = service.whereabouts(key, state: state, events: service.log.read())
        say("\(key.name)  [\(data.fingerprint(for: key))]" + (key.note.isEmpty ? "" : "\n  \(key.note)"))
        say("\nProjects")
        if w.projects.isEmpty { say("  none") }
        for u in w.projects {
            let used = u.last.map { "used \(u.runs)×, last by \($0.caller.agent) \($0.time.formatted(date: .abbreviated, time: .shortened))" } ?? "never used through keys"
            say("  \(places.short(u.root))  \(u.allowed.isEmpty ? "NOT allowed" : "allowed"), \(used), \(u.files.count) file\(u.files.count == 1 ? "" : "s")")
            for h in u.files.prefix(10) { say("      \(places.short(h.path))") }
            if u.files.count > 10 { say("      … and \(u.files.count - 10) more") }
        }
        if !w.elsewhere.isEmpty { say("\nElsewhere") }
        for h in w.elsewhere.prefix(30) { say("  \(places.short(h.path))") }
        if w.elsewhere.count > 30 { say("  … and \(w.elsewhere.count - 30) more") }
        say(state.looked[key.id] == nil ? "\nNot looked for copies of this key yet. Run: keys scan" : "\nFiles as of \(state.finished!.formatted(date: .abbreviated, time: .shortened)).")
    }

    private func take(_ what: String, _ rest: [String]) throws -> Int32 {
        let p = try parse(rest, flags: ["--dry-run", "--anyway"], words: 1...1, usage: "\(what) NAME [--dry-run] [--anyway]")
        let steps = try service.removalPlan(p.words[0], progress: progress())
        clear()
        for (kind, group) in Dictionary(grouping: steps, by: \.kind).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            say("\(kind.rawValue): \(group.count)")
            for s in group.prefix(15) { say("  \(places.short(s.path))  " + Self.words(s.action)) }
            if group.count > 15 { say("  … and \(group.count - 15) more") }
        }
        if steps.isEmpty { say("No copies in files.") }
        if p.flags.contains("--dry-run") { say("Nothing was changed."); return 0 }
        let done = try service.remove(p.words[0], steps, keep: what == "clean", anyway: p.flags.contains("--anyway"), caller: caller)
        say("Changed \(done.changed.count) files.")
        for l in done.left { say("  left: \(places.short(l.path))  \(l.why)") }
        if what == "remove" {
            say(done.inVault ? "Some copies are left, so \(p.words[0]) stays in the vault without access, to keep track of them. To delete it all the same: keys remove \(p.words[0]) --anyway"
                : "\(p.words[0]) is no longer in the vault.")
        }
        return done.left.isEmpty ? 0 : 2
    }

    static func words(_ action: Remover.Action) -> String {
        switch action {
        case .edit(let lines, let hidden):
            return [lines > 0 ? "delete \(lines) line\(lines == 1 ? "" : "s")" : nil, hidden > 0 ? "hide it \(hidden)×" : nil].compactMap { $0 }.joined(separator: ", ")
        case .leave(let why): return "leave: \(why)"
        }
    }

    static func line(_ e: Event, _ places: Places) -> String {
        [e.time.formatted(date: .numeric, time: .standard), e.what, e.keys.joined(separator: ", "), e.project.map { "in " + places.short($0) } ?? "",
         "by " + e.caller.agent + (e.caller.session.map { " (\($0.prefix(8)))" } ?? ""), e.detail ?? ""].filter { !$0.isEmpty }.joined(separator: "  ")
    }

    private func history(_ rest: [String]) throws {
        let p = try parse(rest, words: 0...1, usage: "history [NAME]")
        let keys = try p.words.first.map { [try service.vault.key(named: $0)] } ?? (try service.vault.read().keys)
        var total = 0
        for (root, result) in try service.history(keys, progress: { say("Searching \(places.short($0)) …", toError: true) }) {
            switch result {
            case .failure(let error): say("\(places.short(root)): \(error.localizedDescription)")
            case .success(let finds):
                total += finds.count
                for key in keys {
                    let own = finds.filter { $0.key == key.id }
                    guard !own.isEmpty else { continue }
                    let remotes = Set(own.flatMap(\.remotes)).sorted()
                    say("\(places.short(root)): \(key.name) is in \(own.count) commit\(own.count == 1 ? "" : "s"), such as \(own[0].commit.prefix(10)). "
                        + (remotes.isEmpty ? "Not on a server, as far as this copy knows." : "PUSHED, in \(remotes.prefix(4).joined(separator: ", "))."))
                }
            }
        }
        if total == 0 { say("No keys found in git history.") }
    }

    private func runMCP(_ rest: [String]) throws {
        let p = try parse(rest, flags: ["--http"], values: ["--port"], words: 0...0, usage: "mcp [--http] [--port PORT]")
        let portArg = p.values["--port"]?.last
        let wantsHTTP = p.flags.contains("--http") || portArg != nil
        guard wantsHTTP else {
            AgentServer(service).run()
            return
        }
        let port: UInt16
        if let portArg {
            guard let parsed = UInt16(portArg) else { throw KeysError("Port must be a number between 0 and 65535.") }
            port = parsed
        } else {
            port = Config.read(places).mcpPort
        }
        let http = MCPHTTPServer(service: service, port: port)
        try http.start()
        say("Keys MCP server listening on \(http.urlString ?? "http://127.0.0.1:\(http.actualPort)/mcp")")
        let signals = [SIGINT, SIGTERM].map { sig -> DispatchSourceSignal in
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                http.stop()
                exit(0)
            }
            src.resume()
            return src
        }
        withExtendedLifetime(signals) {
            dispatchMain()
        }
    }

    private func policy(_ rest: [String], here: String) throws {
        let p = try parse(
            rest,
            flags: ["--clear-cmds"],
            values: ["--shell", "--block-env", "--allow-cmd"],
            words: 0...1,
            usage: "policy [--shell on|off] [--block-env on|off] [--allow-cmd CMD ...] [--clear-cmds] [FOLDER]"
        )
        let data = try service.vault.read()
        var allowShell = data.runPolicy.allowShell
        var blockEnv = data.runPolicy.blockEnvDumpers
        var changedGlobal = false

        func parseToggle(_ raw: String, flag: String) throws -> Bool {
            switch raw.lowercased() {
            case "on", "true", "yes", "1": return true
            case "off", "false", "no", "0": return false
            default: throw KeysError("\(flag) must be on or off.")
            }
        }
        if let raw = p.values["--shell"]?.last {
            allowShell = try parseToggle(raw, flag: "--shell")
            changedGlobal = true
        }
        if let raw = p.values["--block-env"]?.last {
            blockEnv = try parseToggle(raw, flag: "--block-env")
            changedGlobal = true
        }
        if changedGlobal {
            try service.setRunPolicy(allowShell: allowShell, blockEnvDumpers: blockEnv, caller: caller)
        }
        if p.flags.contains("--clear-cmds") {
            let folder = p.words.first ?? here
            try service.setAllowedCommands([], for: folder, caller: caller)
        } else if let cmds = p.values["--allow-cmd"], !cmds.isEmpty {
            let folder = p.words.first ?? here
            try service.setAllowedCommands(cmds, for: folder, caller: caller)
        }

        let updated = try service.vault.read().runPolicy
        say("Allow shell wrappers (sh -c, etc.): \(updated.allowShell ? "on" : "off")")
        say("Block env dumpers (env, printenv): \(updated.blockEnvDumpers ? "on" : "off")")
        if updated.allowedCommands.isEmpty {
            say("Per-project command allowlists: none")
        } else {
            for (root, list) in updated.allowedCommands.sorted(by: { $0.key < $1.key }) {
                say("  \(places.short(root)): \(list.joined(separator: ", "))")
            }
        }
    }

    private func setup(_ rest: [String]) throws {
        let p = try parse(rest, flags: ["--off", "--http", "--stdio"], words: 0...1, usage: "setup [command|claude|codex|antigravity|hourly] [--http|--stdio] [--off]")
        let setup = Setup(places), on = !p.flags.contains("--off")
        if p.flags.contains("--http"), p.flags.contains("--stdio") {
            throw KeysError("Choose either --http or --stdio.")
        }
        let transport: Setup.MCPTransport = p.flags.contains("--stdio") ? .stdio : .http
        switch p.words.first {
        case nil: break
        case "command": if on { try setup.installCommand() } else { setup.removeCommand() }
        case "claude": if on { try setup.connect(.claude, transport: transport) } else { try setup.disconnect(.claude) }
        case "codex": if on { try setup.connect(.codex, transport: transport) } else { try setup.disconnect(.codex) }
        case "antigravity": if on { try setup.connect(.antigravity, transport: transport) } else { try setup.disconnect(.antigravity) }
        case "hourly": try setup.scanHourly(on)
        default: throw KeysError("Usage: keys setup [command|claude|codex|antigravity|hourly] [--http|--stdio] [--off]")
        }
        func mark(_ yes: Bool) -> String { yes ? "✓" : "–" }
        say("\(mark(setup.hasCommand)) the keys command, at \(places.short(setup.link))")
        for a in Setup.Agent.allCases {
            let mode = setup.connectionMode(a)
            let suffix: String
            switch mode {
            case .none: suffix = setup.isInstalled(a) ? "" : " (not found on this Mac)"
            case .http(let url): suffix = " (HTTP: \(url))"
            case .stdio: suffix = " (Stdio)"
            }
            say("\(mark(mode != .none)) \(a.rawValue)\(suffix)")
        }
        say("\(mark(setup.scansHourly)) hourly scan for copies")
    }

    /// Reads a value without showing it. Never from an argument, which other programs can see.
    private func secret(_ prompt: String) throws -> String {
        guard isatty(STDIN_FILENO) == 1 else {
            return String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        var buffer = [CChar](repeating: 0, count: 8192)
        guard readpassphrase(prompt, &buffer, buffer.count, RPP_ECHO_OFF) != nil else { throw KeysError("No value was given.") }
        defer { memset_s(&buffer, buffer.count, 0, buffer.count) }
        return String(cString: buffer)
    }

    private func progress() -> ((Int) -> Void)? {
        guard isatty(STDERR_FILENO) == 1 else { return nil }
        return { FileHandle.standardError.write(Data("\r\u{1B}[KLooking for copies: \($0) files".utf8)) }
    }

    private func clear() { if isatty(STDERR_FILENO) == 1 { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) } }
}
