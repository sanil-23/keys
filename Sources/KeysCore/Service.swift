import Foundation

/// Everything the app, the command and the agent connection can do.
public final class Service {
    public let places: Places
    public let vault: Vault
    public let log: Log
    public let requests: Requests
    public var scanner: Scanner { Scanner(places) }

    public init(places: Places, store: KeyStore, approver: Approver) {
        self.places = places
        vault = Vault(store: store, approver: approver, places: places)
        log = Log(places)
        requests = Requests(places)
    }

    // MARK: Who uses what

    public struct Use: Identifiable, Equatable {
        public var root: String
        public var allowed: [String] = []
        public var runs = 0
        public var last: Event?
        public var files: [Hit] = []
        public var id: String { root }
    }

    public struct Whereabouts { public var projects: [Use]; public var elsewhere: [Hit] }

    /// The projects that may use a key, have used it, or hold a copy of it, and the other copies.
    public func whereabouts(_ key: Key, state: ScanState, events: [Event]) -> Whereabouts {
        var uses: [String: Use] = [:]
        var known: [String: String] = [:]
        func root(_ folder: String) -> String {
            if let r = known[folder] { return r }
            let r = Project.of(folder).root
            known[folder] = r
            return r
        }
        for grant in key.grants { uses[root(grant), default: Use(root: root(grant))].allowed.append(grant) }
        for e in events where e.what == "used" && e.keys.contains(key.name) {
            guard let project = e.project else { continue }
            uses[project, default: Use(root: project)].runs += 1
            if e.time >= uses[project]!.last?.time ?? .distantPast { uses[project]!.last = e }
        }
        var elsewhere: [Hit] = []
        for hit in state.hits where hit.keys.contains(key.id) {
            let folder = (hit.path as NSString).deletingLastPathComponent
            if hit.kind == .agents || !hit.path.hasPrefix(places.home + "/Projects/") && !Project.of(folder).isGit { elsewhere.append(hit) } else {
                // Files in .git belong to the repository around it.
                let target: String
                if hit.kind == .git, let range = hit.path.range(of: "/.git/") {
                    target = String(hit.path[..<range.lowerBound])
                } else {
                    target = folder
                }
                let r = root(target)
                uses[r, default: Use(root: r)].files.append(hit)
            }
        }
        return Whereabouts(projects: uses.values.sorted { $0.root < $1.root }, elsewhere: elsewhere)
    }

    @discardableResult
    public func scan(full: Bool = false, wait: Bool = true, progress: ((Int) -> Void)? = nil) throws -> ScanState {
        try scanner.run(try vault.read().keys, full: full, wait: wait, progress: progress)
    }

    // MARK: Using keys

    public struct Ready {
        public let env: [String: String]
        public let given: [Key]
        public let variables: [UUID: String]
        public let all: [Key]
        public let project: Project
    }

    /// Works out what a command gets, and writes it down before the command can start.
    public func prepare(_ command: [String], folder: String, only: [String] = [], use: [String] = [], caller: Caller,
                        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Ready {
        let data = try vault.read()
        let project = Project.of(folder)
        let text = String(Masker.mask(command.joined(separator: " "), data.keys).prefix(200))
        func refuse(_ names: [String], _ why: String) throws -> Never {
            try log.add(Event("refused", keys: names, project: project, caller: caller, detail: text))
            throw KeysError(why)
        }
        guard !command.isEmpty, !command[0].isEmpty else {
            try refuse([], "No command was provided.")
        }
        try checkRunPolicy(command, project: project, policy: data.runPolicy, refuse: refuse)
        let access: Access
        do { access = try Access(data, project: project, use: use) } catch { try refuse(use, error.localizedDescription) }
        var given = access.keys
        if !only.isEmpty {
            for name in only where !given.contains(where: { $0.name == name || access.variable(for: $0) == name || $0.variable == name }) {
                if let names = access.unclear[name] { try refuse([name], Self.choose(name, names)) }
                try refuse([name], "“\(name)” is not allowed in \(places.short(project.root)). The person can allow it with: keys allow \(name) \(places.short(project.root))")
            }
            given = given.filter { only.contains($0.name) || only.contains(access.variable(for: $0)) || only.contains($0.variable) }
        } else if let (variable, names) = access.unclear.sorted(by: { $0.key < $1.key }).first {
            try refuse([variable], Self.choose(variable, names))
        }
        guard !given.isEmpty else { try refuse([], "No keys are allowed in \(places.short(project.root)). The person can allow one with: keys allow NAME \(places.short(project.root))") }
        try log.add(Event("used", keys: given.map(\.name), project: project, caller: caller, detail: text))
        return Ready(
            env: Runner.environment(environment, give: given, all: data.keys, variables: access.variables),
            given: given,
            variables: access.variables,
            all: data.keys,
            project: project
        )
    }

    private func checkRunPolicy(
        _ command: [String],
        project: Project,
        policy: RunPolicy,
        refuse: ([String], String) throws -> Never
    ) throws {
        let rawExe = command[0]
        let exe = (rawExe as NSString).lastPathComponent.lowercased()
        let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish", "csh", "tcsh"]

        if policy.blockEnvDumpers {
            if exe == "env" || exe == "printenv" {
                try refuse([], "Direct environment command “\(exe)” is blocked by Keys run policy (change in Keys → Setup).")
            }
            if shells.contains(exe), let cIdx = command.firstIndex(of: "-c"), cIdx + 1 < command.count {
                let script = command[cIdx + 1]
                let pattern = #"(?:^|[;&|\n(]\s*)(?:command\s+|exec\s+)?(printenv|env)(?=$|[\s;|&)])"#
                if script.range(of: pattern, options: .regularExpression) != nil {
                    try refuse([], "Environment dumper inside shell command is blocked by Keys run policy (change in Keys → Setup).")
                }
            }
        }

        if !policy.allowShell && shells.contains(exe) {
            try refuse([], "Shell wrappers (“\(exe)”) are disabled by Keys run policy. Enable them in Keys → Setup or run the target binary directly.")
        }

        let allowed = (policy.allowedCommands[project.root] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !allowed.isEmpty {
            let matches = allowed.contains { entry in
                entry == rawExe || entry.lowercased() == exe
            }
            if !matches {
                try refuse([], "“\(rawExe)” is not in the allowed commands for \(places.short(project.root)): \(allowed.joined(separator: ", ")).")
            }
        }
    }

    public func setRunPolicy(allowShell: Bool, blockEnvDumpers: Bool, caller: Caller) throws {
        try vault.change("update command execution policy") { data in
            data.runPolicy.allowShell = allowShell
            data.runPolicy.blockEnvDumpers = blockEnvDumpers
        }
        try log.add(Event("changed", keys: [], caller: caller, detail: "run policy: shell=\(allowShell), blockEnv=\(blockEnvDumpers)"))
    }

    public func setAllowedCommands(_ commands: [String], for folder: String, caller: Caller) throws {
        let root = Project.of(try ruleFolder(folder)).root
        let cleaned = commands.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        try vault.change(cleaned.isEmpty
            ? "allow any command in \(places.short(root))"
            : "restrict commands in \(places.short(root)) to \(cleaned.joined(separator: ", "))") { data in
            if cleaned.isEmpty {
                data.runPolicy.allowedCommands.removeValue(forKey: root)
            } else {
                data.runPolicy.allowedCommands[root] = cleaned
            }
        }
        try log.add(Event("changed", keys: [], project: Project.of(root), caller: caller,
                          detail: cleaned.isEmpty ? "allowed commands: any" : "allowed commands: \(cleaned.joined(separator: ", "))"))
    }

    private static func choose(_ variable: String, _ names: [String]) -> String {
        "Several keys are allowed here for \(variable). Choose one with --use: \(names.joined(separator: ", "))"
    }

    // MARK: Changing access

    /// The folder a rule is written for: the main checkout, unless `exact` asks for this very folder.
    public func ruleFolder(_ path: String, exact: Bool = false) throws -> String {
        let full = canonical(places.full(path))
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isFolder), isFolder.boolValue else { throw KeysError("There is no folder \(path).") }
        guard !exact else { return full }
        let project = Project.of(full)
        return project.isWorktree ? project.root + full.dropFirst(project.checkout.count) : full
    }

    public func allow(_ name: String, folder: String, exact: Bool = false, caller: Caller) throws -> String {
        _ = try vault.key(named: name)
        let target = try ruleFolder(folder, exact: exact)
        guard target != "/", target != places.home else { throw KeysError("That would allow the key almost everywhere. Choose a project folder.") }
        try vault.change("let \(places.short(target)) use the key \(name)") { data in
            guard let i = data.keys.firstIndex(where: { $0.name == name }) else { throw KeysError("There is no key named “\(name)”.") }
            if !data.keys[i].grants.contains(target) { data.keys[i].grants.append(target) }
        }
        try log.add(Event("allowed", keys: [name], project: .of(target), caller: caller))
        let root = Project.of(target).root
        try requests.drop { $0.kind == "access" && $0.key == name && $0.folder.map { Project.of($0).root } == root }
        return target
    }

    public func disallow(_ name: String, folder: String, caller: Caller) throws {
        let key = try vault.key(named: name)
        let full = canonical(places.full(folder))
        guard let target = [full, try? ruleFolder(folder)].compactMap({ $0 }).first(where: key.grants.contains) else {
            throw KeysError("\(name) is not allowed there. It is allowed in: \(key.grants.map(places.short).joined(separator: ", "))")
        }
        try vault.change("stop \(places.short(target)) from using the key \(name)") { data in
            for i in data.keys.indices where data.keys[i].name == name { data.keys[i].grants.removeAll { $0 == target } }
        }
        try log.add(Event("disallowed", keys: [name], project: .of(target), caller: caller))
    }

    public func add(_ key: Key, caller: Caller) throws -> String {
        var name = key.name
        try vault.change("add the key \(key.name)" + (key.grants.isEmpty ? "" : " for \(key.grants.map(places.short).joined(separator: ", "))")) { name = try Vault.add(key, to: &$0) }
        try log.add(Event("added", keys: [name], caller: caller))
        return name
    }

    public func setNote(_ name: String, _ note: String, caller: Caller) throws {
        _ = try vault.key(named: name)
        try vault.change("change the note on \(name)") { data in for i in data.keys.indices where data.keys[i].name == name { data.keys[i].note = note } }
        try log.add(Event("changed", keys: [name], caller: caller, detail: "note"))
    }

    /// Returns a key's value for the person in the Mac app after Touch ID or password approval.
    public func reveal(_ name: String, caller: Caller) throws -> String {
        let key = try vault.key(named: name)
        try vault.approve("view the value of \(name)")
        try log.add(Event("viewed", keys: [name], caller: caller))
        return key.value
    }

    // MARK: Bringing keys in from files

    public struct Candidate: Identifiable, Equatable {
        public let id = UUID()
        public let file: String
        public var key: Key
        /// The name it already has in the vault, if its value is there.
        public let known: String?

        public init(file: String, key: Key, known: String?) {
            self.file = file
            self.key = key
            self.known = known
        }
    }

    public func candidates(_ files: [String], defaultNote: String? = nil, keyNotes: [String: String]? = nil) throws -> [Candidate] {
        var data = try vault.read()
        var out: [Candidate] = []
        for file in files.map({ canonical(places.full($0)) }) {
            for entry in try EnvFile(path: file).likelyKeys {
                let known = data.keys.first { $0.value == entry.value }
                let folder = importFolder(file, entry, data)
                let remark = keyNotes?[entry.variable] ?? known.flatMap { keyNotes?[$0.name] } ?? defaultNote
                var key: Key
                if let known {
                    var aliases: [String: String]?
                    if let folder, entry.variable != known.variable {
                        aliases = [folder: entry.variable]
                    }
                    key = Key(
                        name: known.name,
                        variable: known.variable,
                        value: known.value,
                        note: remark ?? known.note,
                        grants: folder.map { [$0] } ?? [],
                        aliases: aliases
                    )
                } else {
                    let checkout = Project.of((file as NSString).deletingLastPathComponent).checkout
                    key = Key(
                        name: Vault.freeName(entry.variable, folder: checkout, in: data),
                        variable: entry.variable,
                        value: entry.value,
                        note: remark ?? "From \(places.short(file))",
                        grants: folder.map { [$0] } ?? []
                    )
                }
                _ = try? Vault.add(key, to: &data)
                out.append(Candidate(file: file, key: key, known: known?.name))
            }
        }
        return out
    }

    /// One deduplicated key with all the files/repos where it appeared.
    public struct ImportGroup: Identifiable, Equatable {
        public let id: String
        public var name: String
        public var variable: String
        public var value: String
        public var fingerprint: String
        public var note: String
        public var knownInVault: Bool
        public var entries: [Candidate]
    }

    public static func groupCandidates(_ list: [Candidate], vault: VaultData) -> [ImportGroup] {
        let vaultValues = Set(vault.keys.map(\.value))
        var groups: [ImportGroup] = []
        var indexByValue: [String: Int] = [:]
        for c in list {
            if let idx = indexByValue[c.key.value] {
                groups[idx].entries.append(c)
                if groups[idx].note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !c.key.note.isEmpty {
                    groups[idx].note = c.key.note
                }
            } else {
                indexByValue[c.key.value] = groups.count
                groups.append(ImportGroup(
                    id: c.key.name + "|" + String(groups.count),
                    name: c.key.name,
                    variable: c.key.variable,
                    value: c.key.value,
                    fingerprint: vault.fingerprint(for: c.key.value),
                    note: c.key.note,
                    knownInVault: vaultValues.contains(c.key.value),
                    entries: [c]
                ))
            }
        }
        return groups
    }

    /// The widest folder in the project where no other key already stands for the same variable.
    private func importFolder(_ file: String, _ entry: EnvFile.Entry, _ data: VaultData) -> String? {
        let project = Project.of((file as NSString).deletingLastPathComponent)
        if !project.isGit {
            // A folder that holds whole projects, such as ~/Projects, is not a project.
            let inside = (try? FileManager.default.contentsOfDirectory(atPath: project.folder)) ?? []
            if project.folder == places.home || inside.contains(where: { FileManager.default.fileExists(atPath: project.folder + "/" + $0 + "/.git") }) { return nil }
        }
        let options = [project.root, project.checkout, project.root + project.folder.dropFirst(project.checkout.count), project.folder]
        return options.first { f in !data.keys.contains { $0.variable == entry.variable && $0.value != entry.value && $0.grants.contains(f) } } ?? project.folder
    }

    /// The settings files under the scanned folders that hold likely keys.
    public func settingsFiles() -> [String] {
        let config = Config.read(places)
        let roots = config.roots.map(places.full).filter { !$0.hasPrefix(places.home + "/.") && !$0.contains("/Library/") }
        return settingsFiles(under: roots, includeShellFiles: true, skip: config.skip)
    }

    /// The settings files inside a specific folder that hold likely keys.
    public func settingsFiles(in folder: String) -> [String] {
        let config = Config.read(places)
        return settingsFiles(under: [canonical(places.full(folder))], includeShellFiles: false, skip: config.skip)
    }

    private func settingsFiles(under roots: [String], includeShellFiles: Bool, skip: [String]) -> [String] {
        var out = includeShellFiles
            ? EnvFile.shellFiles.map { places.home + "/" + $0 }.filter { FileManager.default.fileExists(atPath: $0) }.sorted()
            : []
        var seen = Set(out)
        for root in roots {
            guard let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { continue }
            for case let url as URL in walk {
                let name = url.lastPathComponent
                if name == ".git" || skip.contains(name) { walk.skipDescendants(); continue }
                guard EnvFile.looksLikeOne(url.path), name.range(of: "example|sample|template", options: .regularExpression) == nil,
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                if seen.insert(url.path).inserted { out.append(url.path) }
            }
        }
        return out.filter { (try? EnvFile(path: $0).likelyKeys.isEmpty) == false }
    }

    public func bringIn(_ list: [Candidate], caller: Caller) throws -> [String] {
        guard !list.isEmpty else { throw KeysError("There is nothing to import.") }
        var names: [String] = []
        try vault.change("add \(list.count) key\(list.count == 1 ? "" : "s") from files, with access for the projects they were found in") { data in
            names = []
            for c in list { names.append(try Vault.add(c.key, to: &data)) }
        }
        var seen = Set<String>()
        names = names.filter { seen.insert($0).inserted }
        try log.add(Event("added", keys: names, caller: caller, detail: "from files"))
        return names
    }

    // MARK: Taking keys out

    /// Looks for copies again and says what would happen to each. Changes nothing.
    public func removalPlan(_ name: String, progress: ((Int) -> Void)? = nil) throws -> [Remover.Step] {
        let key = try vault.key(named: name)
        let state = try scan(progress: progress)
        return Remover(key, home: places.home).plan(state.hits.filter { $0.keys.contains(key.id) }.map(\.path))
    }

    public struct Removal { public var changed: [Remover.Step]; public var left: [(path: String, why: String)]; public var inVault: Bool }

    /// Takes the key out of the files, and then out of the vault unless `keep`. If some copy could
    /// not be taken out, the key stays in the vault with no access, because its value is what finds
    /// that copy again. `anyway` deletes it all the same.
    public func remove(_ name: String, _ steps: [Remover.Step], keep: Bool = false, anyway: Bool = false, caller: Caller) throws -> Removal {
        let key = try vault.key(named: name)
        let count = steps.filter(\.willChange).count
        let files = "\(count) file\(count == 1 ? "" : "s")"
        try vault.approve(keep ? "take \(name) out of \(files) and keep it in the vault" : "remove \(name) from the vault and from \(files)")
        let done = Remover(key, home: places.home).apply(steps)
        try log.add(Event("cleaned", keys: [name], caller: caller, detail: "\(done.changed.count) changed, \(done.left.count) left"))
        var inVault = keep
        if !keep {
            inVault = !done.left.isEmpty && !anyway
            try vault.write { data in
                if inVault { for i in data.keys.indices where data.keys[i].id == key.id { data.keys[i].grants = [] } } else { data.keys.removeAll { $0.id == key.id } }
            }
            if !inVault { try log.add(Event("removed", keys: [name], caller: caller)) }
            try requests.drop { $0.key == name }
        }
        _ = try? scan()
        return Removal(changed: done.changed, left: done.left, inVault: inVault)
    }

    /// Searches the git history of every project that has to do with these keys.
    public func history(_ keys: [Key], progress: (String) -> Void = { _ in }) throws -> [(root: String, result: Result<[History.Find], Error>)] {
        let state = scanner.state(), events = log.read()
        let roots = Set(keys.flatMap { whereabouts($0, state: state, events: events).projects.map(\.root) }).sorted().filter { Project.of($0).isGit }
        return roots.map { root in
            progress(root)
            return (root, Result { try History.search(root, keys) })
        }
    }
}
