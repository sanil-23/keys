import AppKit
import KeysCore
import SwiftUI

// MARK: - Projects Tab

struct ProjectsTabView: View {
    @Bindable var model: AppModel
    @State private var keyToAllow = ""

    private var summaries: [AppModel.ProjectSummary] { model.projectSummaries }
    private var selectedSummary: AppModel.ProjectSummary? {
        summaries.first { $0.root == model.selectedProjectRoot } ?? summaries.first
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(summaries, selection: $model.selectedProjectRoot) { summary in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Image(systemName: summary.isGit ? "chevron.left.forwardslash.chevron.right" : "folder")
                                .foregroundStyle(.secondary)
                            Text(model.short(summary.root))
                                .font(.callout.bold())
                                .lineLimit(1)
                        }
                        HStack(spacing: 8) {
                            Text("\(summary.access.keys.count) allowed")
                            if !summary.access.unclear.isEmpty {
                                Text("\(summary.access.unclear.count) unclear")
                                    .foregroundStyle(.orange)
                            }
                            if !summary.files.isEmpty {
                                Text("\(summary.files.count) file\(summary.files.count == 1 ? "" : "s")")
                                    .foregroundStyle(.orange)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .tag(summary.root)
                }
                .listStyle(.inset)
            }
            .frame(minWidth: 250, idealWidth: 280, maxWidth: 360)

            if let project = selectedSummary {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(model.short(project.root))
                                    .font(.title2.bold())
                                Text(project.isGit ? "Git repository (worktrees share rules unless marked exact)" : "Folder")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !model.keys.isEmpty {
                                Menu("Allow Key…") {
                                    ForEach(model.keys) { k in
                                        Button("\(k.name) (\(k.variable))") {
                                            Task { await model.allow(k.name, folder: project.root) }
                                        }
                                    }
                                }
                                .disabled(model.isBusy)
                            }
                        }

                        if !project.access.unclear.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Multiple keys match the same variable", systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.orange)
                                ForEach(project.access.unclear.sorted(by: { $0.key < $1.key }), id: \.key) { variable, names in
                                    Text("\(variable): choose with --use (\(names.joined(separator: ", "))) or disallow one.")
                                        .font(.caption)
                                }
                            }
                            .padding(10)
                            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Allowed Keys (\(project.access.keys.count))")
                                .font(.headline)
                            if project.access.keys.isEmpty {
                                Text("No keys are allowed in this project.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(project.access.keys) { key in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(key.variable)
                                                .font(.callout.monospaced().bold())
                                            if key.name != key.variable {
                                                Text("Key: \(key.name)")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Button("Open Key") {
                                            model.selectedKeyID = key.id
                                            model.selectedSection = .keys
                                        }
                                        .controlSize(.small)
                                        Button("Disallow") {
                                            Task { await model.disallow(key.name, folder: project.root) }
                                        }
                                        .controlSize(.small)
                                        .disabled(model.isBusy)
                                    }
                                    .padding(8)
                                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }

                        ProjectCommandsSection(model: model, projectRoot: project.root)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Usage & Copies")
                                .font(.headline)
                            if let last = project.lastEvent {
                                Text("Used \(project.runs)× through keys · last by \(last.caller.agent) on \(last.time.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Never used through keys.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }

                            if !project.files.isEmpty {
                                ForEach(project.files) { hit in
                                    HStack {
                                        Text(model.short(hit.path))
                                            .font(.caption.monospaced())
                                        Spacer()
                                        Text(hit.kind.rawValue)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                    }
                    .padding(20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "No Projects Yet",
                    systemImage: "folder",
                    description: Text("Allow a key for a project or inspect a project folder.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if let folder = AppModel.pickFolder(prompt: "Inspect Folder", initial: model.places.home + "/Projects") {
                        if !model.inspectedFolders.contains(folder) {
                            model.inspectedFolders.append(folder)
                        }
                        model.selectedProjectRoot = Project.of(folder).root
                    }
                } label: {
                    Label("Check Folder…", systemImage: "folder.badge.questionmark")
                }
            }
        }
    }
}

// MARK: - Requests Tab

struct RequestsTabView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if model.requests.isEmpty {
                ContentUnavailableView(
                    "No Pending Requests",
                    systemImage: "tray",
                    description: Text("When an agent asks to import keys, add a key, grant project access, or remove a key via MCP, it appears here for your Touch ID approval.")
                )
            } else {
                List(model.requests) { req in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: icon(for: req.kind))
                            .font(.title2)
                            .foregroundStyle(color(for: req.kind))

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(title(for: req))
                                    .font(.headline)
                                if let folder = req.folder {
                                    Text("in \(model.short(folder))")
                                        .font(.callout.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let files = req.files, !files.isEmpty {
                                Text("Files: \(files.map(model.short).joined(separator: ", "))")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if let variable = req.variable, !variable.isEmpty, variable != req.key {
                                Text("Variable: \(variable)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if !req.reason.isEmpty {
                                Text(req.reason)
                                    .font(.callout)
                            }
                            Text("Requested by \(req.caller.agent)" + (req.caller.session.map { " (\($0.prefix(8)))" } ?? "") + " · \(req.time.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        HStack(spacing: 8) {
                            Button("Dismiss") {
                                Task { await model.dismissRequest(req) }
                            }
                            .disabled(model.isBusy)

                            if req.kind == "access", req.folder != nil {
                                Button("Allow") {
                                    Task { await model.approveAccessRequest(req) }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isBusy)
                            } else if req.kind == "import" {
                                Button("Review & Import…") {
                                    model.importTarget = AppModel.ImportRequest(
                                        files: req.files,
                                        defaultNote: req.note,
                                        keyNotes: req.keyNotes,
                                        requestID: req.id
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isBusy)
                            } else if req.kind == "add" {
                                Button("Enter Value & Add…") {
                                    model.addTarget = AppModel.AddRequest(
                                        name: req.key,
                                        variable: req.variable ?? req.key,
                                        note: req.note ?? "",
                                        projectFolder: req.folder ?? "",
                                        requestID: req.id
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.isBusy)
                            } else if req.kind == "removal" {
                                Button("Review Removal…", role: .destructive) {
                                    model.removalTarget = AppModel.RemovalRequest(keyName: req.key, keepInVault: false)
                                }
                                .disabled(model.isBusy)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.inset)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    private func icon(for kind: String) -> String {
        switch kind {
        case "removal": return "trash.circle.fill"
        case "import": return "doc.badge.plus"
        case "add": return "plus.circle.fill"
        default: return "key.radiowaves.forward.fill"
        }
    }

    private func color(for kind: String) -> Color {
        switch kind {
        case "removal": return .red
        case "import", "add": return .green
        default: return .accentColor
        }
    }

    private func title(for req: Request) -> String {
        switch req.kind {
        case "removal": return "Remove \(req.key)"
        case "import": return "Import \(req.key)"
        case "add": return "Add \(req.key)"
        default: return "Allow \(req.key)"
        }
    }
}

// MARK: - Activity Tab

struct ActivityTabView: View {
    @Bindable var model: AppModel
    @State private var filterText = ""
    @State private var filterAction = "all"

    private let actions = ["all", "used", "refused", "viewed", "added", "allowed", "disallowed", "changed", "cleaned", "removed", "requested"]

    private var filtered: [Event] {
        model.events.filter { e in
            if filterAction != "all" && e.what != filterAction { return false }
            guard !filterText.isEmpty else { return true }
            let q = filterText.lowercased()
            return e.keys.contains { $0.lowercased().contains(q) }
                || (e.project?.lowercased().contains(q) ?? false)
                || e.caller.agent.lowercased().contains(q)
                || (e.detail?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Filter by key, project, agent, or command…", text: $filterText)
                    .textFieldStyle(.roundedBorder)
                Picker("Action", selection: $filterAction) {
                    ForEach(actions, id: \.self) { act in
                        Text(act == "all" ? "All Actions" : act.capitalized).tag(act)
                    }
                }
                .frame(width: 150)
            }
            .padding(10)

            Divider()

            if filtered.isEmpty {
                ContentUnavailableView("No Activity", systemImage: "clock", description: Text("Events appear here whenever keys are used, refused, added, allowed, or removed."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered) { event in
                    HStack(alignment: .top, spacing: 10) {
                        Text(event.what)
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(color(for: event.what).opacity(0.16), in: Capsule())
                            .foregroundStyle(color(for: event.what))
                            .frame(width: 78, alignment: .center)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(event.keys.isEmpty ? "(none)" : event.keys.joined(separator: ", "))
                                    .font(.callout.bold())
                                if let project = event.project {
                                    Text("in \(model.short(project))")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            HStack(spacing: 8) {
                                Text("by \(event.caller.agent)" + (event.caller.session.map { " (\($0.prefix(8)))" } ?? ""))
                                if let detail = event.detail, !detail.isEmpty {
                                    Text("· \(detail)")
                                        .lineLimit(1)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Text(event.time.formatted(date: .numeric, time: .standard))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 3)
                }
                .listStyle(.inset)
            }
        }
    }

    private func color(for action: String) -> Color {
        switch action {
        case "used": return .blue
        case "refused": return .orange
        case "added", "allowed": return .green
        case "removed", "disallowed", "cleaned": return .red
        case "requested", "viewed": return .purple
        default: return .secondary
        }
    }
}

// MARK: - Setup Tab

struct SetupTabView: View {
    @Bindable var model: AppModel
    @State private var rootsText = ""
    @State private var skipText = ""
    @State private var mcpEnabled = true
    @State private var mcpPortText = "27182"
    @State private var selectedTransport: Setup.MCPTransport = .http
    @State private var expandedGuides: Set<Setup.Agent> = Set(Setup.Agent.allCases)
    @State private var allowShell = true
    @State private var blockEnvDumpers = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Setup & Connections")
                    .font(.title2.bold())

                GroupBox("Command Line (`keys`)") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: model.setupStatus.hasCommand ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(model.setupStatus.hasCommand ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.setupStatus.linkPath)
                                    .font(.callout.monospaced())
                                Text("Points to \(model.short(model.setupStatus.programPath))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(model.setupStatus.hasCommand ? "Remove Link" : "Install Command") {
                                Task { await model.toggleCommand() }
                            }
                            .disabled(model.isBusy)
                        }
                        if !model.setupStatus.pathIncludesLocalBin {
                            Text("Tip: make sure ~/.local/bin is in your shell PATH so `keys` runs from any terminal.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }

                GroupBox("In-App MCP Server (HTTP)") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: model.mcpRunning ? "dot.radiowaves.left.and.right" : "circle")
                                .foregroundStyle(model.mcpRunning ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.mcpRunning ? (model.mcpURL ?? "Running") : "Stopped")
                                    .font(.callout.monospaced())
                                Text("Runs locally on 127.0.0.1 while Keys.app is open, or via `keys mcp --http`.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let url = model.mcpURL {
                                Button("Copy URL") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(url, forType: .string)
                                    model.statusMessage = "Copied \(url)."
                                }
                                .controlSize(.small)
                            }
                            Button(model.mcpRunning ? "Stop" : "Start") {
                                if model.mcpRunning {
                                    model.stopMCPServer()
                                } else {
                                    model.startMCPServer()
                                }
                            }
                        }

                        if let err = model.mcpError {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        HStack(spacing: 12) {
                            Toggle("Start automatically when Keys.app opens", isOn: $mcpEnabled)
                                .toggleStyle(.checkbox)
                            Spacer()
                            Text("Port:")
                                .font(.caption)
                            TextField("27182", text: $mcpPortText)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                                .frame(width: 72)
                            Button("Apply") {
                                let port = UInt16(mcpPortText.trimmingCharacters(in: .whitespaces)) ?? model.config.mcpPort
                                var updated = model.config
                                updated.mcpEnabled = mcpEnabled
                                updated.mcpPort = port
                                Task {
                                    await model.saveConfig(updated)
                                    if updated.mcpEnabled {
                                        model.startMCPServer()
                                    } else {
                                        model.stopMCPServer()
                                    }
                                }
                            }
                            .controlSize(.small)
                            .disabled(model.isBusy)
                        }

                        Text("Client examples: `claude mcp add --transport http --scope user keys http://127.0.0.1:\(model.config.mcpPort)/mcp`  or  `keys mcp --http`")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(6)
                }

                GroupBox("Register & Install MCP (Claude Code, Antigravity, Codex)") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Transport to register:")
                                .font(.callout)
                            Picker("Transport", selection: $selectedTransport) {
                                Text("In-App HTTP (Recommended — uses running Keys.app)").tag(Setup.MCPTransport.http)
                                Text("Stdio (spawns `keys mcp` per session)").tag(Setup.MCPTransport.stdio)
                            }
                            .pickerStyle(.segmented)
                        }

                        if selectedTransport == .http && !model.mcpRunning {
                            Label("In-App HTTP server is currently stopped — start it above or run `keys mcp --http` so clients can connect.", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }

                        ForEach(model.setupStatus.agents) { item in
                            AgentMCPCard(
                                model: model,
                                item: item,
                                transport: selectedTransport,
                                isExpanded: Binding(
                                    get: { expandedGuides.contains(item.agent) },
                                    set: { open in
                                        if open { expandedGuides.insert(item.agent) } else { expandedGuides.remove(item.agent) }
                                    }
                                )
                            )
                        }
                    }
                    .padding(6)
                }

                GroupBox("Background Copy Scan") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: model.setupStatus.scansHourly ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(model.setupStatus.scansHourly ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Hourly Scan (LaunchAgent)")
                                    .font(.callout.bold())
                                Text("Only opens files that changed since the last scan, with a full check once a week.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(model.setupStatus.scansHourly ? "Disable" : "Enable") {
                                Task { await model.toggleHourlyScan() }
                            }
                            .disabled(model.isBusy)
                        }
                        Divider()
                        HStack {
                            Button("Run Quick Scan Now") {
                                Task { await model.runScan(full: false) }
                            }
                            .disabled(model.isScanning)
                            Button("Run Full Scan Now") {
                                Task { await model.runScan(full: true) }
                            }
                            .disabled(model.isScanning)
                        }
                    }
                    .padding(6)
                }

                GroupBox("Command Execution Policy (`keys run` / `keys_run`)") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Allow shell wrappers (`sh -c`, `bash -c`, `zsh -c`)", isOn: $allowShell)
                            .toggleStyle(.checkbox)
                        Toggle("Block direct environment dumpers (`env`, `printenv`)", isOn: $blockEnvDumpers)
                            .toggleStyle(.checkbox)

                        HStack {
                            Text("Stored in Keychain (requires Touch ID). Agents cannot edit this policy.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Save Policy") {
                                Task { await model.setRunPolicy(allowShell: allowShell, blockEnvDumpers: blockEnvDumpers) }
                            }
                            .disabled(model.isBusy || (allowShell == model.runPolicy.allowShell && blockEnvDumpers == model.runPolicy.blockEnvDumpers))
                        }
                    }
                    .padding(6)
                }

                GroupBox("Scanned Folders & Skipped Names") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Folders scanned (one per line):")
                            .font(.caption.bold())
                        TextEditor(text: $rootsText)
                            .font(.caption.monospaced())
                            .frame(height: 110)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))

                        Text("Folder names skipped (comma-separated):")
                            .font(.caption.bold())
                        TextField("node_modules, target, .venv, venv", text: $skipText)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())

                        HStack {
                            Button("Reset Defaults") {
                                rootsText = Config.standard.roots.joined(separator: "\n")
                                skipText = Config.standard.skip.joined(separator: ", ")
                            }
                            Spacer()
                            Button("Save Scan Folders") {
                                let roots = rootsText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                                let skip = skipText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                                Task {
                                    await model.saveConfig(Config(
                                        roots: roots,
                                        skip: skip,
                                        mcpEnabled: model.config.mcpEnabled,
                                        mcpPort: model.config.mcpPort
                                    ))
                                }
                            }
                            .disabled(model.isBusy)
                        }
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
        .onAppear { syncConfig() }
        .onChange(of: model.config) { _, _ in syncConfig() }
        .onChange(of: model.vaultData.runPolicy) { _, _ in syncConfig() }
    }

    private func syncConfig() {
        rootsText = model.config.roots.joined(separator: "\n")
        skipText = model.config.skip.joined(separator: ", ")
        mcpEnabled = model.config.mcpEnabled
        mcpPortText = String(model.config.mcpPort)
        allowShell = model.runPolicy.allowShell
        blockEnvDumpers = model.runPolicy.blockEnvDumpers
    }
}

private struct ProjectCommandsSection: View {
    @Bindable var model: AppModel
    let projectRoot: String
    @State private var commandsText = ""

    private var savedCommands: [String] {
        model.allowedCommands(for: projectRoot)
    }

    private var parsedCommands: [String] {
        commandsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Allowed Commands (`keys run`)")
                    .font(.headline)
                Spacer()
                Text(savedCommands.isEmpty ? "Any non-blocked command" : "\(savedCommands.count) allowed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Optional strict allowlist for unattended agent/RSI loops (comma-separated, e.g. `npm, pytest, swift`). Leave empty to allow any command permitted by Setup policy.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField("Any command (or e.g. npm, pytest, swift, python3)", text: $commandsText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                Button("Save") {
                    Task { await model.setAllowedCommands(parsedCommands, for: projectRoot) }
                }
                .disabled(model.isBusy || parsedCommands == savedCommands)
                if !savedCommands.isEmpty {
                    Button("Allow Any") {
                        commandsText = ""
                        Task { await model.setAllowedCommands([], for: projectRoot) }
                    }
                    .disabled(model.isBusy)
                }
            }
        }
        .onAppear { commandsText = savedCommands.joined(separator: ", ") }
        .onChange(of: projectRoot) { _, _ in commandsText = savedCommands.joined(separator: ", ") }
        .onChange(of: model.vaultData.runPolicy) { _, _ in commandsText = savedCommands.joined(separator: ", ") }
    }
}

private struct AgentMCPCard: View {
    @Bindable var model: AppModel
    let item: AppModel.SetupStatus.AgentStatus
    let transport: Setup.MCPTransport
    @Binding var isExpanded: Bool

    private var guide: Setup.InstallGuide {
        Setup(model.places).installGuide(for: item.agent, transport: transport, port: model.config.mcpPort)
    }

    private var matchesSelectedTransport: Bool {
        switch (item.mode, transport) {
        case (.http, .http), (.stdio, .stdio): return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: item.connected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(item.connected ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.agent.rawValue)
                        .font(.callout.bold())
                    Text(item.installed ? item.mode.label : "\(item.mode.label) · app/CLI not detected yet")
                        .font(.caption)
                        .foregroundStyle(item.connected ? .primary : .secondary)
                }
                Spacer()
                Button(isExpanded ? "Hide Guide" : "How to Install") {
                    isExpanded.toggle()
                }
                .controlSize(.small)

                if item.connected && !matchesSelectedTransport {
                    Button("Switch to \(transport.rawValue)") {
                        Task { await model.connectAgent(item.agent, transport: transport) }
                    }
                    .controlSize(.small)
                    .disabled(model.isBusy)
                }

                if item.connected {
                    Button("Unregister") {
                        Task { await model.disconnectAgent(item.agent) }
                    }
                    .controlSize(.small)
                    .disabled(model.isBusy)
                } else {
                    Button("Register MCP") {
                        Task { await model.connectAgent(item.agent, transport: transport) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!item.installed || model.isBusy)
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Config file: \(guide.configPath)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)

                    if let cli = guide.cliCommand {
                        HStack(alignment: .top) {
                            Text(cli)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                            Button("Copy") {
                                copy(cli, label: "Copied command.")
                            }
                            .controlSize(.small)
                        }
                    }

                    HStack(alignment: .top) {
                        Text(guide.snippet)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                        Button("Copy") {
                            copy(guide.snippet, label: "Copied config snippet.")
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.leading, 24)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private func copy(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        model.statusMessage = label
    }
}
