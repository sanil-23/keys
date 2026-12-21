import AppKit
import KeysCore
import SwiftUI

struct KeysTabView: View {
    @Bindable var model: AppModel
    @State private var search = ""
    @State private var showAddSheet = false
    @State private var showImportSheet = false
    @State private var historyTargets: [Key]?
    @State private var expandedKeys: Set<UUID> = []

    private var filteredKeys: [Key] {
        guard !search.isEmpty else { return model.keys }
        let q = search.lowercased()
        return model.keys.filter {
            $0.name.lowercased().contains(q)
                || $0.variable.lowercased().contains(q)
                || $0.note.lowercased().contains(q)
                || $0.grants.contains { $0.lowercased().contains(q) }
        }
    }

    var body: some View {
        HSplitView {
            keyListPane
                .frame(minWidth: 250, idealWidth: 280, maxWidth: 360)
            keyDetailPane
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showAddSheet = true
                } label: {
                    Label("Add Key", systemImage: "plus")
                }
                Button {
                    showImportSheet = true
                } label: {
                    Label("Import from Files", systemImage: "doc.badge.plus")
                }
                Button {
                    historyTargets = model.keys
                } label: {
                    Label("Git History", systemImage: "clock.badge.exclamationmark")
                }
                .disabled(model.keys.isEmpty)
                Menu {
                    Button("Quick Scan (Changed Files)") {
                        Task { await model.runScan(full: false) }
                    }
                    Button("Full Scan (All Files)") {
                        Task { await model.runScan(full: true) }
                    }
                } label: {
                    Label("Scan", systemImage: "magnifyingglass")
                }
                .disabled(model.isScanning)
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddKeySheet(model: model)
        }
        .sheet(isPresented: $showImportSheet) {
            ImportKeysSheet(model: model)
        }
        .sheet(item: Binding(
            get: { historyTargets.map { HistoryTarget(keys: $0) } },
            set: { historyTargets = $0?.keys }
        )) { target in
            HistorySheet(model: model, keys: target.keys)
        }
    }

    private struct HistoryTarget: Identifiable {
        let id = UUID()
        let keys: [Key]
    }

    private var keyListPane: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Filter keys or repos…", text: $search)
                    .textFieldStyle(.plain)
                if !search.isEmpty {
                    Button {
                        search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                if !filteredKeys.isEmpty {
                    let allExpanded = filteredKeys.allSatisfy { expandedKeys.contains($0.id) }
                    Button {
                        if allExpanded {
                            expandedKeys.removeAll()
                        } else {
                            expandedKeys = Set(filteredKeys.map(\.id))
                        }
                    } label: {
                        Image(systemName: allExpanded ? "chevron.down.circle.fill" : "chevron.right.circle")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(allExpanded ? "Collapse repo tree" : "Expand all keys to show repos")
                }
            }
            .padding(8)
            .background(.quaternary.opacity(0.4))

            Divider()

            if filteredKeys.isEmpty {
                ContentUnavailableView {
                    Label(model.keys.isEmpty ? "No Keys in Vault" : "No Matching Keys", systemImage: "key")
                } description: {
                    Text(model.keys.isEmpty
                         ? "Add a key or import existing keys from your .env files."
                         : "Try a different filter.")
                } actions: {
                    if model.keys.isEmpty {
                        Button("Import from Files…") { showImportSheet = true }
                        Button("Add Key…") { showAddSheet = true }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredKeys, selection: $model.selectedKeyID) { key in
                    KeyTreeRow(
                        model: model,
                        key: key,
                        isExpanded: Binding(
                            get: { expandedKeys.contains(key.id) },
                            set: { open in
                                if open { expandedKeys.insert(key.id) } else { expandedKeys.remove(key.id) }
                            }
                        )
                    )
                    .tag(key.id)
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder
    private var keyDetailPane: some View {
        if let key = model.selectedKey {
            KeyDetailView(model: model, key: key) {
                historyTargets = [key]
            }
        } else {
            ContentUnavailableView("Select a Key", systemImage: "key.horizontal", description: Text("Choose a key on the left to inspect where it is allowed and where copies live."))
        }
    }
}

private struct KeyTreeRow: View {
    @Bindable var model: AppModel
    let key: Key
    @Binding var isExpanded: Bool

    private var whereabouts: Service.Whereabouts {
        model.service.whereabouts(key, state: model.scanState, events: model.events)
    }

    private var copyCount: Int {
        model.scanState.hits.filter { $0.keys.contains(key.id) }.count
    }

    var body: some View {
        let w = whereabouts
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Button {
                    isExpanded.toggle()
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .frame(width: 12, height: 12)
                }
                .buttonStyle(.plain)
                .opacity(w.projects.isEmpty ? 0.25 : 1)
                .disabled(w.projects.isEmpty)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(key.name)
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        if !key.grants.isEmpty {
                            Text("\(key.grants.count) repo\(key.grants.count == 1 ? "" : "s")")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.blue.opacity(0.14), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                        if copyCount > 0 {
                            Text("\(copyCount) file\(copyCount == 1 ? "" : "s")")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }

                    if !key.note.isEmpty {
                        Text(key.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if key.variable != key.name {
                        Text(key.variable)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if isExpanded && !w.projects.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(w.projects) { use in
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Image(systemName: use.allowed.isEmpty ? "doc.text" : "folder.fill")
                                .font(.caption2)
                                .foregroundStyle(use.allowed.isEmpty ? Color.orange : Color.blue)
                            Text(model.short(use.root))
                                .font(.caption.monospaced())
                                .lineLimit(1)
                            Spacer()
                            if let alias = use.allowed.compactMap({ key.aliases?[$0] }).first, alias != key.variable {
                                Text("as \(alias)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text(use.allowed.isEmpty ? "copy" : "allowed")
                                .font(.caption2)
                                .foregroundStyle(use.allowed.isEmpty ? Color.orange : Color.green)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            model.selectedKeyID = key.id
                            model.selectedProjectRoot = use.root
                        }
                    }
                }
                .padding(.leading, 18)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct KeyDetailView: View {
    @Bindable var model: AppModel
    let key: Key
    let onCheckHistory: () -> Void

    @State private var noteText = ""
    @State private var exactWorktree = false
    @State private var revealedValue: String?
    @State private var hideTask: Task<Void, Never>?

    private var whereabouts: Service.Whereabouts {
        model.service.whereabouts(key, state: model.scanState, events: model.events)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection
                Divider()
                secretSection
                Divider()
                noteSection
                Divider()
                grantsSection
                Divider()
                whereaboutsSection
            }
            .padding(20)
        }
        .onAppear { noteText = key.note }
        .onChange(of: key.id) { _, _ in
            noteText = key.note
            hideValue()
        }
        .onChange(of: key.valueChanged) { _, _ in hideValue() }
        .onChange(of: key.note) { _, new in noteText = new }
        .onDisappear { hideValue() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hideValue()
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(key.name)
                    .font(.title2.bold())
                HStack(spacing: 12) {
                    Label(key.variable, systemImage: "terminal")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                    Text(model.fingerprint(for: key))
                        .font(.caption.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .help("Keyed HMAC-SHA256 fingerprint of this secret value. Identical secrets across repos share the same fingerprint.")
                    Text("Added \(key.added.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Text("Stored in Keychain. Agents and the CLI cannot read this value.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Button("Git History") {
                    onCheckHistory()
                }
                Button("Clean Files…") {
                    model.removalTarget = AppModel.RemovalRequest(keyName: key.name, keepInVault: true)
                }
                Button("Remove Key…", role: .destructive) {
                    model.removalTarget = AppModel.RemovalRequest(keyName: key.name, keepInVault: false)
                }
            }
        }
    }

    private var secretSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Secret Value")
                    .font(.headline)
                Spacer()
                if revealedValue != nil {
                    Text("Auto-hides in 30s or when switching away")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                Group {
                    if let revealedValue {
                        Text(revealedValue)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    } else {
                        Text("••••••••••••••••••••••••")
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))

                Button(revealedValue == nil ? "Reveal" : "Hide") {
                    if revealedValue != nil {
                        hideValue()
                    } else {
                        Task {
                            if let value = await model.revealValue(for: key.name) {
                                showValue(value)
                            }
                        }
                    }
                }
                .disabled(model.isBusy)

                Button("Copy") {
                    Task {
                        let value: String?
                        if let revealedValue {
                            value = revealedValue
                        } else {
                            value = await model.revealValue(for: key.name)
                        }
                        if let value {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(value, forType: .string)
                            model.statusMessage = "Copied value for \(key.name) to clipboard."
                        }
                    }
                }
                .disabled(model.isBusy)
            }
        }
    }

    private func showValue(_ value: String) {
        hideTask?.cancel()
        revealedValue = value
        hideTask = Task {
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled {
                revealedValue = nil
            }
        }
    }

    private func hideValue() {
        hideTask?.cancel()
        hideTask = nil
        revealedValue = nil
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Note")
                .font(.headline)
            HStack(spacing: 8) {
                TextField("Where this key comes from, which account owns it, or what it is for…", text: $noteText)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    Task { await model.setNote(key.name, noteText) }
                }
                .disabled(noteText == key.note || model.isBusy)
            }
        }
    }

    private var grantsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Allowed Projects")
                    .font(.headline)
                Spacer()
                Toggle("Exact folder/worktree only", isOn: $exactWorktree)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Button("Allow Project…") {
                    if let folder = AppModel.pickFolder(prompt: "Allow Project", initial: model.places.home + "/Projects") {
                        Task { await model.allow(key.name, folder: folder, exact: exactWorktree) }
                    }
                }
                .disabled(model.isBusy)
            }

            if key.grants.isEmpty {
                Text("No project is allowed to use this key yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(key.grants, id: \.self) { grant in
                        HStack {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(.blue)
                            Text(model.short(grant))
                                .font(.callout.monospaced())
                            if let alias = key.aliases?[grant], alias != key.variable {
                                Text("as \(alias)")
                                    .font(.caption.monospaced())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.blue.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.blue)
                            }
                            Spacer()
                            Button("Disallow") {
                                Task { await model.disallow(key.name, folder: grant) }
                            }
                            .controlSize(.small)
                            .disabled(model.isBusy)
                        }
                        .padding(8)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private var whereaboutsSection: some View {
        let w = whereabouts
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Where It Appears")
                    .font(.headline)
                Spacer()
                if let when = model.scanState.finished {
                    Text("Scanned \(when.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Not scanned for copies yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if w.projects.isEmpty && w.elsewhere.isEmpty {
                Text("No usage recorded and no copies found in files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(w.projects) { use in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(model.short(use.root))
                                .font(.callout.bold())
                            Spacer()
                            Text(use.allowed.isEmpty ? "Not allowed" : "Allowed")
                                .font(.caption2.bold())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(use.allowed.isEmpty ? Color.secondary.opacity(0.15) : Color.green.opacity(0.18), in: Capsule())
                                .foregroundStyle(use.allowed.isEmpty ? Color.secondary : Color.green)
                        }
                        HStack(spacing: 12) {
                            if let last = use.last {
                                Text("Used \(use.runs)× · last by \(last.caller.agent) \(last.time.formatted(date: .abbreviated, time: .shortened))")
                            } else {
                                Text("Never used through keys")
                            }
                            Text("· \(use.files.count) file\(use.files.count == 1 ? "" : "s") with a copy")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        if !use.files.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(use.files.prefix(20))) { hit in
                                    HStack {
                                        Text(model.short(hit.path))
                                            .font(.caption.monospaced())
                                        Spacer()
                                        Text(hit.kind.rawValue)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if use.files.count > 20 {
                                    Text("… and \(use.files.count - 20) more")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                }

                if !w.elsewhere.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Copies Elsewhere (\(w.elsewhere.count))")
                            .font(.subheadline.bold())
                        ForEach(w.elsewhere.prefix(30)) { hit in
                            HStack {
                                Text(model.short(hit.path))
                                    .font(.caption.monospaced())
                                Spacer()
                                Text(hit.kind.rawValue)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if w.elsewhere.count > 30 {
                            Text("… and \(w.elsewhere.count - 30) more")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}

// MARK: - Sheets

struct AddKeySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: AppModel
    var initialName = ""
    var initialVariable = ""
    var initialNote = ""
    var initialProject = ""
    var requestID: UUID?

    @State private var name = ""
    @State private var variable = ""
    @State private var variableEdited = false
    @State private var value = ""
    @State private var note = ""
    @State private var projectFolder = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Key")
                .font(.title3.bold())

            Form {
                TextField("Key Name", text: $name, prompt: Text("e.g. OPENROUTER_API_KEY or OPENAI@my-app"))
                    .onChange(of: name) { _, new in
                        if !variableEdited { variable = new }
                    }
                TextField("Environment Variable", text: $variable, prompt: Text("e.g. OPENROUTER_API_KEY"))
                    .onChange(of: variable) { _, new in
                        if new != name { variableEdited = true }
                    }
                SecureField("Secret Value", text: $value)
                TextField("Note (optional)", text: $note, prompt: Text("Account, purpose, or origin"))
                HStack {
                    TextField("Initial Project (optional)", text: $projectFolder, prompt: Text("~/Projects/..."))
                    Button("Choose…") {
                        if let path = AppModel.pickFolder(initial: model.places.home + "/Projects") {
                            projectFolder = model.short(path)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Text("Requires Touch ID or password. The value is stored only in Keychain.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add Key") {
                    Task {
                        let grants = projectFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? [] : [projectFolder.trimmingCharacters(in: .whitespacesAndNewlines)]
                        if await model.addKey(
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            variable: variable.trimmingCharacters(in: .whitespacesAndNewlines),
                            value: value,
                            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                            grants: grants,
                            clearingRequestID: requestID
                        ) {
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || variable.isEmpty || value.isEmpty || model.isBusy)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            if !initialName.isEmpty { name = initialName }
            if !initialVariable.isEmpty { variable = initialVariable; variableEdited = true }
            if !initialNote.isEmpty { note = initialNote }
            if !initialProject.isEmpty { projectFolder = model.short(initialProject) }
        }
    }
}

struct ImportKeysSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: AppModel
    var initialFiles: [String]?
    var defaultNote: String?
    var keyNotes: [String: String]?
    var requestID: UUID?

    @State private var files: [String] = []
    @State private var groups: [Service.ImportGroup] = []
    @State private var selectedIDs: Set<UUID> = []
    @State private var groupNotes: [String: String] = [:]
    @State private var isLoading = true

    private var allCandidates: [Service.Candidate] {
        groups.flatMap(\.entries)
    }

    private var selectedGroupCount: Int {
        groups.filter { g in g.entries.contains { selectedIDs.contains($0.id) } }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Keys from Files")
                        .font(.title3.bold())
                    Text("Duplicate key values across repos merge into one key with access for each repo.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add File…") {
                    let picked = AppModel.pickEnvFiles(initial: model.places.home + "/Projects")
                    if !picked.isEmpty {
                        Task { await load(files: Array(Set(files + picked)).sorted()) }
                    }
                }
            }

            if isLoading {
                ProgressView("Looking for .env and shell files…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty {
                ContentUnavailableView(
                    "No Keys Found",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("No likely keys were found in the discovered .env or shell startup files.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack {
                    Text("\(groups.count) unique key\(groups.count == 1 ? "" : "s") across \(Set(allCandidates.map(\.file)).count) file\(Set(allCandidates.map(\.file)).count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Select All") { selectedIDs = Set(allCandidates.map(\.id)) }
                        .controlSize(.small)
                    Button("Select None") { selectedIDs.removeAll() }
                        .controlSize(.small)
                }

                List(groups) { group in
                    let groupEntryIDs = group.entries.map(\.id)
                    let selectedInGroup = groupEntryIDs.filter { selectedIDs.contains($0) }.count
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { selectedInGroup == groupEntryIDs.count && !groupEntryIDs.isEmpty },
                                set: { on in
                                    for id in groupEntryIDs {
                                        if on { selectedIDs.insert(id) } else { selectedIDs.remove(id) }
                                    }
                                }
                            ))
                            .labelsHidden()

                            Image(systemName: "key.fill")
                                .foregroundStyle(.blue)

                            Text(group.name)
                                .font(.callout.bold())
                            if group.variable != group.name {
                                Text("(\(group.variable))")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text(group.fingerprint)
                                .font(.caption2.monospaced())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                                .foregroundStyle(.secondary)
                            if group.knownInVault {
                                Text("In vault — merges repos")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.blue.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.blue)
                            }
                            Spacer()
                            Text("\(group.entries.count) repo\(group.entries.count == 1 ? "" : "s")")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }

                        HStack(spacing: 6) {
                            Text("Remark:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("What is this key for?", text: Binding(
                                get: { groupNotes[group.id] ?? group.note },
                                set: { groupNotes[group.id] = $0 }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                        }
                        .padding(.leading, 26)

                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(group.entries) { c in
                                HStack(alignment: .center, spacing: 8) {
                                    Toggle("", isOn: Binding(
                                        get: { selectedIDs.contains(c.id) },
                                        set: { on in
                                            if on { selectedIDs.insert(c.id) } else { selectedIDs.remove(c.id) }
                                        }
                                    ))
                                    .labelsHidden()
                                    Image(systemName: "arrow.turn.down.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(model.short(c.file))
                                            .font(.caption.monospaced())
                                        Text(c.key.grants.isEmpty
                                             ? "Global/shared file — assign projects manually"
                                             : "Allows: \(c.key.grants.map(model.short).joined(separator: ", "))"
                                                + (c.key.aliases?.values.first.map { " (as \($0))" } ?? ""))
                                            .font(.caption2)
                                            .foregroundStyle(c.key.grants.isEmpty ? Color.orange : Color.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.leading, 26)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }

            HStack {
                Text("Importing leaves files untouched. Clean them afterward from each key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Import \(selectedGroupCount) Key\(selectedGroupCount == 1 ? "" : "s")") {
                    var chosen: [Service.Candidate] = []
                    for g in groups {
                        let editedNote = (groupNotes[g.id] ?? g.note).trimmingCharacters(in: .whitespacesAndNewlines)
                        for c in g.entries where selectedIDs.contains(c.id) {
                            var updatedKey = c.key
                            if !editedNote.isEmpty { updatedKey.note = editedNote }
                            chosen.append(Service.Candidate(file: c.file, key: updatedKey, known: c.known))
                        }
                    }
                    Task {
                        if await model.importCandidates(chosen, clearingRequestID: requestID) {
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedIDs.isEmpty || model.isBusy)
            }
        }
        .padding(20)
        .frame(width: 720, height: 540)
        .task {
            let discovered = if let initialFiles, !initialFiles.isEmpty { initialFiles } else { await model.findSettingsFiles() }
            await load(files: discovered)
        }
    }

    private func load(files newFiles: [String]) async {
        isLoading = true
        files = newFiles
        let loaded = await model.loadCandidates(for: newFiles, defaultNote: defaultNote, keyNotes: keyNotes)
        let grouped = Service.groupCandidates(loaded, vault: model.vaultData)
        groups = grouped
        var notesMap: [String: String] = [:]
        for g in grouped { notesMap[g.id] = g.note }
        groupNotes = notesMap
        selectedIDs = Set(loaded.map(\.id))
        isLoading = false
    }
}

struct RemovalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: AppModel
    let keyName: String
    let keepInVault: Bool

    @State private var steps: [Remover.Step]?
    @State private var anyway = false
    @State private var outcome: Service.Removal?
    @State private var working = false

    private var hasLeftSteps: Bool {
        steps?.contains { !$0.willChange } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(keepInVault ? "Clean \(keyName) from Files" : "Remove \(keyName)")
                .font(.title3.bold())
            Text(keepInVault
                 ? "Takes the value out of discovered files while keeping the key in Keychain."
                 : "Takes the value out of discovered files and removes the key from Keychain.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if let outcome {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Changed \(outcome.changed.count) file\(outcome.changed.count == 1 ? "" : "s").", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    if !outcome.left.isEmpty {
                        Text("Left untouched (\(outcome.left.count)):")
                            .font(.subheadline.bold())
                        List(outcome.left, id: \.path) { item in
                            VStack(alignment: .leading) {
                                Text(model.short(item.path))
                                    .font(.caption.monospaced())
                                Text(item.why)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(height: 180)
                    }
                    if !keepInVault {
                        Text(outcome.inVault
                             ? "Because some copies remain, \(keyName) stays in the vault with no project access so it can still track them."
                             : "\(keyName) has been removed from the vault.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            } else if let steps {
                if steps.isEmpty {
                    Text("No copies of \(keyName) were found in files on disk.")
                        .font(.callout)
                        .padding(.vertical, 20)
                } else {
                    List(steps) { step in
                        HStack {
                            Image(systemName: step.willChange ? "eraser.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(step.willChange ? .blue : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.short(step.path))
                                    .font(.caption.monospaced())
                                Text("\(step.kind.rawValue) · \(CommandTool.words(step.action))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .listStyle(.inset)
                }

                if !keepInVault && hasLeftSteps {
                    Toggle("Delete from vault even if some copies must stay", isOn: $anyway)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                }

                HStack {
                    Text("Asks for Touch ID or password.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { dismiss() }
                    Button(keepInVault ? "Clean Files" : "Remove Key", role: keepInVault ? nil : .destructive) {
                        working = true
                        Task {
                            outcome = await model.applyRemoval(name: keyName, steps: steps, keep: keepInVault, anyway: anyway)
                            working = false
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || (keepInVault && steps.filter(\.willChange).isEmpty))
                }
            } else {
                ProgressView("Scanning for copies of \(keyName)…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .frame(width: 600, height: 440)
        .task {
            steps = await model.buildRemovalPlan(for: keyName)
        }
    }
}

struct HistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: AppModel
    let keys: [Key]

    @State private var currentRepo = ""
    @State private var results: [(root: String, result: Result<[History.Find], Error>)]?

    private var keyNames: [UUID: String] {
        Dictionary(uniqueKeysWithValues: keys.map { ($0.id, $0.name) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Git History Search")
                .font(.title3.bold())
            Text("Checks commits in Git repositories linked to \(keys.count == 1 ? keys[0].name : "\(keys.count) keys"). History is reported only and never rewritten.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let results {
                let total = results.reduce(0) { sum, item in
                    sum + ((try? item.result.get().count) ?? 0)
                }
                if results.isEmpty {
                    ContentUnavailableView("No Git Repositories to Search", systemImage: "tray")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if total == 0 && results.allSatisfy({ (try? $0.result.get()) != nil }) {
                    ContentUnavailableView("No Keys Found in Git History", systemImage: "checkmark.shield", description: Text("Searched \(results.count) repositor\(results.count == 1 ? "y" : "ies")."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(results, id: \.root) { item in
                            Section(model.short(item.root)) {
                                switch item.result {
                                case .failure(let err):
                                    Text(err.localizedDescription)
                                        .foregroundStyle(.red)
                                case .success(let finds):
                                    if finds.isEmpty {
                                        Text("Clean")
                                            .foregroundStyle(.secondary)
                                    } else {
                                        ForEach(finds.indices, id: \.self) { idx in
                                            let f = finds[idx]
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack {
                                                    Text(keyNames[f.key] ?? "Key")
                                                        .font(.callout.bold())
                                                    Text(String(f.commit.prefix(10)))
                                                        .font(.caption.monospaced())
                                                        .foregroundStyle(.secondary)
                                                }
                                                Text(f.remotes.isEmpty
                                                     ? "Local commit only (not on any known remote branch)"
                                                     : "PUSHED to: \(f.remotes.joined(separator: ", "))")
                                                    .font(.caption)
                                                    .foregroundStyle(f.remotes.isEmpty ? Color.orange : Color.red)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(currentRepo.isEmpty ? "Starting git log search…" : "Searching \(model.short(currentRepo))…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 460)
        .task {
            results = await model.searchHistory(for: keys) { repo in
                Task { @MainActor in currentRepo = repo }
            }
        }
    }
}
