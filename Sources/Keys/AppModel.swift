import AppKit
import Foundation
import KeysCore
import Observation

@MainActor
@Observable
final class AppModel {
    enum Section: String, CaseIterable, Identifiable {
        case keys = "Keys"
        case projects = "Projects"
        case requests = "Requests"
        case activity = "Activity"
        case setup = "Setup"

        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .keys: return "key.fill"
            case .projects: return "folder.fill"
            case .requests: return "tray.and.arrow.down.fill"
            case .activity: return "clock.arrow.circlepath"
            case .setup: return "gearshape.fill"
            }
        }
    }

    struct SetupStatus: Equatable {
        var programPath = Setup.program
        var linkPath = ""
        var hasCommand = false
        var pathIncludesLocalBin = false
        var agents: [AgentStatus] = []
        var scansHourly = false

        struct AgentStatus: Identifiable, Equatable {
            let agent: Setup.Agent
            let installed: Bool
            let mode: Setup.ConnectionMode
            var connected: Bool { mode != .none }
            var id: Setup.Agent { agent }
        }
    }

    struct ProjectSummary: Identifiable {
        let root: String
        let isGit: Bool
        let access: Access
        let runs: Int
        let lastEvent: Event?
        let files: [Hit]
        var id: String { root }
    }

    let service: Service
    let caller = Caller(agent: "you", session: nil)

    var selectedSection: Section = .keys
    var selectedKeyID: UUID?
    var selectedProjectRoot: String?
    var inspectedFolders: [String] = []

    var vaultData = VaultData()
    var keys: [Key] = []
    var scanState = ScanState()
    var events: [Event] = []
    var requests: [Request] = []
    var config = Config.standard
    var setupStatus = SetupStatus()

    var isBusy = false
    var busyMessage = ""
    var isScanning = false
    var scanProgressCount = 0
    var errorMessage: String?
    var statusMessage: String?

    var mcpRunning = false
    var mcpURL: String?
    var mcpError: String?
    private var mcpServer: MCPHTTPServer?
    private var isRefreshingVault = false

    /// Shared sheet state, used from both Keys and Requests tabs.
    var removalTarget: RemovalRequest?
    var importTarget: ImportRequest?
    var addTarget: AddRequest?

    struct RemovalRequest: Identifiable {
        let id = UUID()
        let keyName: String
        let keepInVault: Bool
    }

    struct ImportRequest: Identifiable {
        let id = UUID()
        let files: [String]?
        let defaultNote: String?
        let keyNotes: [String: String]?
        let requestID: UUID?
    }

    struct AddRequest: Identifiable {
        let id = UUID()
        let name: String
        let variable: String
        let note: String
        let projectFolder: String
        let requestID: UUID?
    }

    init(service: Service) {
        self.service = service
        self.setupStatus.linkPath = service.places.short(Setup(service.places).link)
    }

    var places: Places { service.places }

    func short(_ path: String) -> String { places.short(path) }

    func refresh(includeVault: Bool = true) async {
        let svc = service
        let immediateCfg = Config.read(svc.places)
        config = immediateCfg
        syncMCPServerWithConfig()

        let readVault: Bool
        if includeVault {
            if isRefreshingVault { return }
            isRefreshingVault = true
            readVault = true
        } else {
            readVault = false
        }
        defer {
            if readVault { isRefreshingVault = false }
        }

        let currentVault = vaultData
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) { () -> (VaultData, ScanState, [Event], [Request], Config, SetupStatus) in
                let cfg = Config.read(svc.places)
                let scan = svc.scanner.state()
                let events = svc.log.read().reversed() as [Event]
                let reqs = svc.requests.read().reversed() as [Request]
                let setup = Setup(svc.places)
                let pathParts = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
                let localBin = svc.places.home + "/.local/bin"
                let status = SetupStatus(
                    programPath: Setup.program,
                    linkPath: svc.places.short(setup.link),
                    hasCommand: setup.hasCommand,
                    pathIncludesLocalBin: pathParts.contains(localBin),
                    agents: Setup.Agent.allCases.map {
                        SetupStatus.AgentStatus(agent: $0, installed: setup.isInstalled($0), mode: setup.connectionMode($0))
                    },
                    scansHourly: setup.scansHourly
                )
                let data = readVault ? try svc.vault.read() : currentVault
                return (data, scan, events, reqs, cfg, status)
            }.value

            if readVault {
                vaultData = snapshot.0
                keys = snapshot.0.keys.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                if let selectedKeyID, !keys.contains(where: { $0.id == selectedKeyID }) {
                    self.selectedKeyID = keys.first?.id
                } else if selectedKeyID == nil {
                    self.selectedKeyID = keys.first?.id
                }
            }
            scanState = snapshot.1
            events = snapshot.2
            requests = snapshot.3
            config = snapshot.4
            setupStatus = snapshot.5
            syncMCPServerWithConfig()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func fingerprint(for key: Key) -> String {
        vaultData.fingerprint(for: key)
    }

    var runPolicy: RunPolicy {
        vaultData.runPolicy
    }

    func allowedCommands(for root: String) -> [String] {
        vaultData.runPolicy.allowedCommands[root] ?? []
    }

    func setRunPolicy(allowShell: Bool, blockEnvDumpers: Bool) async {
        await perform("Updating command policy…") { svc, who in
            try svc.setRunPolicy(allowShell: allowShell, blockEnvDumpers: blockEnvDumpers, caller: who)
            return "Updated command execution policy."
        }
    }

    func setAllowedCommands(_ commands: [String], for folder: String) async {
        await perform("Saving allowed commands…") { svc, who in
            try svc.setAllowedCommands(commands, for: folder, caller: who)
            return commands.isEmpty
                ? "Removed command restriction for \(svc.places.short(folder))."
                : "Updated allowed commands for \(svc.places.short(folder))."
        }
    }

    func syncMCPServerWithConfig() {
        if config.mcpEnabled {
            if let existing = mcpServer, existing.isRunning, existing.actualPort == config.mcpPort {
                mcpRunning = true
                mcpURL = existing.urlString
                mcpError = nil
                return
            }
            startMCPServer()
        } else {
            stopMCPServer()
        }
    }

    func startMCPServer() {
        stopMCPServer()
        let port = config.mcpPort
        let server = MCPHTTPServer(service: service, port: port) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.refresh(includeVault: false)
            }
        }
        server.onStateChange = { [weak self, weak server] in
            Task { @MainActor [weak self, weak server] in
                guard let self, let server, self.mcpServer === server else { return }
                self.mcpRunning = server.isRunning
                self.mcpURL = server.urlString
            }
        }
        do {
            try server.start()
            mcpServer = server
            mcpRunning = server.isRunning
            mcpURL = server.urlString
            mcpError = nil
        } catch {
            mcpServer = nil
            mcpRunning = false
            mcpURL = nil
            mcpError = error.localizedDescription
        }
    }

    func stopMCPServer() {
        mcpServer?.stop()
        mcpServer = nil
        mcpRunning = false
        mcpURL = nil
    }

    var selectedKey: Key? {
        keys.first { $0.id == selectedKeyID }
    }

    var projectSummaries: [ProjectSummary] {
        var roots = Set<String>()
        for key in keys {
            for g in key.grants { roots.insert(Project.of(g).root) }
        }
        for e in events {
            if let p = e.project { roots.insert(p) }
        }
        for hit in scanState.hits where hit.kind != .agents {
            let folder = (hit.path as NSString).deletingLastPathComponent
            if hit.path.hasPrefix(places.home + "/Projects/") || Project.of(folder).isGit {
                if hit.kind == .git, let range = hit.path.range(of: "/.git/") {
                    roots.insert(Project.of(String(hit.path[..<range.lowerBound])).root)
                } else {
                    roots.insert(Project.of(folder).root)
                }
            }
        }
        for folder in inspectedFolders {
            roots.insert(Project.of(folder).root)
        }

        let vaultData = VaultData()
        var data = vaultData
        data.keys = keys

        return roots.sorted().map { root in
            let project = Project.of(root)
            let access = (try? Access(data, project: project)) ?? (try! Access(VaultData(), project: project))
            let usedEvents = events.filter { $0.what == "used" && $0.project == root }
            let files = scanState.hits.filter { hit in
                guard hit.kind != .agents else { return false }
                let folder = (hit.path as NSString).deletingLastPathComponent
                let target: String
                if hit.kind == .git, let range = hit.path.range(of: "/.git/") {
                    target = String(hit.path[..<range.lowerBound])
                } else {
                    target = folder
                }
                return Project.of(target).root == root
            }
            return ProjectSummary(
                root: root,
                isGit: project.isGit,
                access: access,
                runs: usedEvents.count,
                lastEvent: usedEvents.first,
                files: files
            )
        }
    }

    // MARK: - Actions

    func perform(_ label: String, work: @escaping @Sendable (Service, Caller) throws -> String?) async {
        isBusy = true
        busyMessage = label
        defer {
            isBusy = false
            busyMessage = ""
        }
        let svc = service
        let who = caller
        do {
            let message = try await Task.detached(priority: .userInitiated) {
                try work(svc, who)
            }.value
            await refresh()
            if let message, !message.isEmpty { statusMessage = message }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addKey(name: String, variable: String, value: String, note: String, grants: [String], clearingRequestID: UUID? = nil) async -> Bool {
        isBusy = true
        busyMessage = "Adding \(name)…"
        defer { isBusy = false; busyMessage = "" }
        let svc = service
        let who = caller
        do {
            let addedName = try await Task.detached(priority: .userInitiated) {
                let resolvedGrants = try grants.map { try svc.ruleFolder($0) }
                let key = Key(name: name, variable: variable, value: value, note: note, grants: resolvedGrants)
                let result = try svc.add(key, caller: who)
                if let clearingRequestID {
                    try? svc.requests.drop { $0.id == clearingRequestID }
                }
                return result
            }.value
            await refresh()
            selectedKeyID = keys.first(where: { $0.name == addedName })?.id
            statusMessage = "Added \(addedName)."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func setNote(_ name: String, _ note: String) async {
        await perform("Saving note…") { svc, who in
            try svc.setNote(name, note, caller: who)
            return "Updated note for \(name)."
        }
    }

    func revealValue(for name: String) async -> String? {
        isBusy = true
        busyMessage = "Checking Touch ID…"
        defer { isBusy = false; busyMessage = "" }
        let svc = service
        let who = caller
        do {
            let value = try await Task.detached(priority: .userInitiated) {
                try svc.reveal(name, caller: who)
            }.value
            await refresh()
            return value
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func allow(_ name: String, folder: String, exact: Bool = false) async {
        await perform("Allowing \(name)…") { svc, who in
            let target = try svc.allow(name, folder: folder, exact: exact, caller: who)
            return "\(svc.places.short(target)) may now use \(name)."
        }
    }

    func disallow(_ name: String, folder: String) async {
        await perform("Removing access…") { svc, who in
            try svc.disallow(name, folder: folder, caller: who)
            return "Stopped \(svc.places.short(folder)) from using \(name)."
        }
    }

    func runScan(full: Bool = false) async {
        guard !isScanning else { return }
        isScanning = true
        scanProgressCount = 0
        defer { isScanning = false }
        let svc = service
        do {
            let state = try await Task.detached(priority: .utility) {
                try svc.scan(full: full) { count in
                    Task { @MainActor in
                        self.scanProgressCount = count
                    }
                }
            }.value
            await refresh(includeVault: false)
            statusMessage = "Looked at \(state.files) files. \(state.hits.count) hold a copy of a key."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func findSettingsFiles() async -> [String] {
        let svc = service
        return await Task.detached(priority: .userInitiated) {
            svc.settingsFiles()
        }.value
    }

    func loadCandidates(for files: [String], defaultNote: String? = nil, keyNotes: [String: String]? = nil) async -> [Service.Candidate] {
        let svc = service
        do {
            return try await Task.detached(priority: .userInitiated) {
                try svc.candidates(files, defaultNote: defaultNote, keyNotes: keyNotes)
            }.value
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    func importCandidates(_ list: [Service.Candidate], clearingRequestID: UUID? = nil) async -> Bool {
        isBusy = true
        busyMessage = "Importing keys…"
        defer { isBusy = false; busyMessage = "" }
        let svc = service
        let who = caller
        do {
            let names = try await Task.detached(priority: .userInitiated) {
                let imported = try svc.bringIn(list, caller: who)
                if let clearingRequestID {
                    try? svc.requests.drop { $0.id == clearingRequestID }
                }
                return imported
            }.value
            await refresh()
            if let first = names.first {
                selectedKeyID = keys.first(where: { $0.name == first })?.id
            }
            statusMessage = "Added \(names.count) key\(names.count == 1 ? "" : "s"). Files are unchanged until you clean them."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func buildRemovalPlan(for name: String) async -> [Remover.Step]? {
        let svc = service
        do {
            return try await Task.detached(priority: .userInitiated) {
                try svc.removalPlan(name) { count in
                    Task { @MainActor in
                        self.scanProgressCount = count
                    }
                }
            }.value
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func applyRemoval(name: String, steps: [Remover.Step], keep: Bool, anyway: Bool) async -> Service.Removal? {
        let svc = service
        let who = caller
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try svc.remove(name, steps, keep: keep, anyway: anyway, caller: who)
            }.value
            await refresh()
            statusMessage = "Changed \(result.changed.count) file\(result.changed.count == 1 ? "" : "s")."
            return result
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func searchHistory(for targets: [Key], onProgress: @escaping @Sendable (String) -> Void) async -> [(root: String, result: Result<[History.Find], Error>)]? {
        let svc = service
        do {
            return try await Task.detached(priority: .utility) {
                try svc.history(targets, progress: onProgress)
            }.value
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func approveAccessRequest(_ request: Request) async {
        guard let folder = request.folder else { return }
        await allow(request.key, folder: folder, exact: false)
    }

    func dismissRequest(_ request: Request) async {
        await perform("Dismissing request…") { svc, _ in
            try svc.requests.drop { $0.id == request.id }
            return "Dismissed request for \(request.key)."
        }
    }

    func toggleCommand() async {
        let install = !setupStatus.hasCommand
        await perform(install ? "Installing keys command…" : "Removing keys command…") { svc, _ in
            let setup = Setup(svc.places)
            if install {
                try setup.installCommand()
                return "Installed \(svc.places.short(setup.link))."
            } else {
                setup.removeCommand()
                return "Removed \(svc.places.short(setup.link))."
            }
        }
    }

    func connectAgent(_ agent: Setup.Agent, transport: Setup.MCPTransport) async {
        let port = config.mcpPort
        await perform("Registering Keys MCP in \(agent.rawValue)…") { svc, _ in
            try Setup(svc.places).connect(agent, transport: transport, port: port)
            return "Registered Keys MCP in \(agent.rawValue) (\(transport.rawValue))."
        }
    }

    func disconnectAgent(_ agent: Setup.Agent) async {
        await perform("Removing Keys MCP from \(agent.rawValue)…") { svc, _ in
            try Setup(svc.places).disconnect(agent)
            return "Removed Keys MCP from \(agent.rawValue)."
        }
    }

    func toggleHourlyScan() async {
        let enable = !setupStatus.scansHourly
        await perform(enable ? "Enabling hourly scan…" : "Disabling hourly scan…") { svc, _ in
            try Setup(svc.places).scanHourly(enable)
            return enable ? "Hourly scan enabled." : "Hourly scan disabled."
        }
    }

    func saveConfig(_ updated: Config) async {
        await perform("Saving scan folders…") { svc, _ in
            try updated.save(svc.places)
            return "Saved scan settings."
        }
    }

    // MARK: - File / Folder Pickers

    static func pickFolder(prompt: String = "Choose Project Folder", initial: String? = nil) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        if let initial {
            panel.directoryURL = URL(fileURLWithPath: initial)
        }
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    static func pickEnvFiles(initial: String? = nil) -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.prompt = "Choose Files"
        if let initial {
            panel.directoryURL = URL(fileURLWithPath: initial)
        }
        return panel.runModal() == .OK ? panel.urls.map(\.path) : []
    }
}
