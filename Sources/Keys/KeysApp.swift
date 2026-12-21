import AppKit
import KeysCore
import SwiftUI

struct KeysApp: App {
    @State private var model = AppModel(service: makeService())

    var body: some Scene {
        Window("Keys", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 920, minHeight: 580)
                .task {
                    NSApplication.shared.setActivationPolicy(.regular)
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    await model.refresh(includeVault: true)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await model.refresh(includeVault: false) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.stopMCPServer()
                }
                .alert("Keys", isPresented: Binding(
                    get: { model.errorMessage != nil },
                    set: { if !$0 { model.errorMessage = nil } }
                )) {
                    Button("OK", role: .cancel) { model.errorMessage = nil }
                } message: {
                    Text(model.errorMessage ?? "")
                }
        }
        .defaultSize(width: 1080, height: 680)
    }
}

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(AppModel.Section.allCases, selection: $model.selectedSection) { section in
                HStack {
                    Label(section.rawValue, systemImage: section.symbol)
                    Spacer()
                    if section == .requests && !model.requests.isEmpty {
                        Text("\(model.requests.count)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor, in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
                .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 195, max: 230)
            .safeAreaInset(edge: .bottom) {
                sidebarFooter
            }
        } detail: {
            Group {
                switch model.selectedSection {
                case .keys:
                    KeysTabView(model: model)
                case .projects:
                    ProjectsTabView(model: model)
                case .requests:
                    RequestsTabView(model: model)
                case .activity:
                    ActivityTabView(model: model)
                case .setup:
                    SetupTabView(model: model)
                }
            }
            .overlay(alignment: .bottom) {
                if let msg = model.statusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(msg)
                            .font(.callout)
                        Button {
                            model.statusMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 4, y: 2)
                    .padding(.bottom, 12)
                }
            }
        }
        .sheet(item: $model.removalTarget) { target in
            RemovalSheet(model: model, keyName: target.keyName, keepInVault: target.keepInVault)
        }
        .sheet(item: $model.importTarget) { target in
            ImportKeysSheet(
                model: model,
                initialFiles: target.files,
                defaultNote: target.defaultNote,
                keyNotes: target.keyNotes,
                requestID: target.requestID
            )
        }
        .sheet(item: $model.addTarget) { target in
            AddKeySheet(
                model: model,
                initialName: target.name,
                initialVariable: target.variable,
                initialNote: target.note,
                initialProject: target.projectFolder,
                requestID: target.requestID
            )
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            if model.isScanning {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning \(model.scanProgressCount) files…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if model.isBusy {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(model.busyMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let finished = model.scanState.finished {
                Text("Scanned \(model.scanState.files) files")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(finished.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                Text("Not scanned yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                Circle()
                    .fill(model.mcpRunning ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 7, height: 7)
                Text(model.mcpRunning ? "MCP :\(model.config.mcpPort)" : "MCP off")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Button("Scan") {
                    Task { await model.runScan(full: false) }
                }
                .controlSize(.small)
                .disabled(model.isScanning)
                Button("Refresh") {
                    Task { await model.refresh() }
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
