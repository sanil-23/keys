import Foundation

/// Connects the app to the terminal and to agents.
public struct Setup {
    let places: Places
    public init(_ places: Places) { self.places = places }

    /// This program's real file, also when it was started through the `keys` link.
    public static var program: String { canonical(Bundle.main.executablePath ?? CommandLine.arguments[0]) }
    static let label = "com.sanil.keys.scan"

    public var link: String { places.home + "/.local/bin/keys" }
    var agentFile: String { places.home + "/Library/LaunchAgents/\(Self.label).plist" }
    public var antigravityConfigFile: String { places.home + "/.gemini/config/mcp_config.json" }

    public enum Agent: String, CaseIterable, Identifiable, Sendable {
        case claude = "Claude Code"
        case codex = "Codex"
        case antigravity = "Antigravity"

        public var id: String { rawValue }
        var command: String {
            switch self {
            case .claude: return "claude"
            case .codex: return "codex"
            case .antigravity: return "agy"
            }
        }
    }

    public enum MCPTransport: String, CaseIterable, Identifiable, Sendable {
        case http = "In-App HTTP"
        case stdio = "Stdio"
        public var id: String { rawValue }
    }

    public enum ConnectionMode: Equatable, Sendable {
        case none
        case http(String)
        case stdio

        public var label: String {
            switch self {
            case .none: return "Not registered"
            case .http(let url): return "Registered (HTTP: \(url))"
            case .stdio: return "Registered (Stdio)"
            }
        }
    }

    public static func mcpURL(port: UInt16) -> String {
        "http://127.0.0.1:\(port)/mcp"
    }

    // MARK: The command

    public var hasCommand: Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == Self.program }

    public func installCommand() throws {
        let folder = (link as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if let old = try? FileManager.default.destinationOfSymbolicLink(atPath: link) {
            guard old.hasSuffix("/Contents/MacOS/Keys") else { throw KeysError("\(places.short(link)) already points to another program: \(old)") }
            unlink(link)
        } else if FileManager.default.fileExists(atPath: link) { throw KeysError("\(places.short(link)) already exists and is another program.") }
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: Self.program)
    }

    public func removeCommand() { if hasCommand { unlink(link) } }

    // MARK: Agents

    /// Where command line tools usually are. An app opened from the Dock does not get the terminal's PATH.
    var path: String {
        ([places.home + "/.local/bin", "/opt/homebrew/bin", "/opt/homebrew/opt/node@24/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/usr/bin", "/bin"]).joined(separator: ":")
    }

    public func isInstalled(_ agent: Agent) -> Bool {
        switch agent {
        case .claude:
            return (try? Runner.find("claude", path: path, folder: "/")) != nil
                || FileManager.default.fileExists(atPath: places.home + "/.claude.json")
        case .codex:
            return (try? Runner.find("codex", path: path, folder: "/")) != nil
                || FileManager.default.fileExists(atPath: places.home + "/.codex")
        case .antigravity:
            return FileManager.default.fileExists(atPath: places.home + "/.gemini/config")
                || FileManager.default.fileExists(atPath: places.home + "/.gemini/antigravity")
                || FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
        }
    }

    public func isConnected(_ agent: Agent) -> Bool {
        connectionMode(agent) != .none
    }

    public func connectionMode(_ agent: Agent) -> ConnectionMode {
        switch agent {
        case .claude:
            guard let data = FileManager.default.contents(atPath: places.home + "/.claude.json"),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let servers = json["mcpServers"] as? [String: Any],
                  let keys = servers["keys"] as? [String: Any] else { return .none }
            if let url = keys["url"] as? String, isLocalMCPURL(url) { return .http(url) }
            if keys["command"] as? String == Self.program { return .stdio }
            return .none

        case .codex:
            let text = (try? String(contentsOfFile: places.home + "/.codex/config.toml", encoding: .utf8)) ?? ""
            guard let section = tomlSection(named: "mcp_servers.keys", in: text) else { return .none }
            if let url = tomlStringValue(key: "url", in: section), isLocalMCPURL(url) { return .http(url) }
            if section.contains(Self.program) { return .stdio }
            return .none

        case .antigravity:
            guard let data = FileManager.default.contents(atPath: antigravityConfigFile),
                  !data.isEmpty,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let servers = json["mcpServers"] as? [String: Any],
                  let keys = servers["keys"] as? [String: Any] else { return .none }
            if let url = keys["url"] as? String, isLocalMCPURL(url) { return .http(url) }
            if keys["command"] as? String == Self.program { return .stdio }
            return .none
        }
    }

    public func connect(_ agent: Agent, transport: MCPTransport = .stdio, port: UInt16? = nil) throws {
        let resolvedPort = port ?? Config.read(places).mcpPort
        let url = Self.mcpURL(port: resolvedPort)

        switch agent {
        case .claude:
            _ = try? run(agent, ["mcp", "remove", "--scope", "user", "keys"])
            switch transport {
            case .http:
                try run(agent, ["mcp", "add", "--transport", "http", "--scope", "user", "keys", url])
            case .stdio:
                try run(agent, ["mcp", "add", "--scope", "user", "keys", "--", Self.program, "mcp"])
            }
        case .codex:
            _ = try? run(agent, ["mcp", "remove", "keys"])
            switch transport {
            case .http:
                try run(agent, ["mcp", "add", "keys", "--url", url])
            case .stdio:
                try run(agent, ["mcp", "add", "keys", "--", Self.program, "mcp"])
            }
        case .antigravity:
            try updateAntigravityConfig { servers in
                switch transport {
                case .http:
                    servers["keys"] = ["url": url]
                case .stdio:
                    servers["keys"] = ["command": Self.program, "args": ["mcp"]]
                }
            }
        }
        guard isConnected(agent) else { throw KeysError("\(agent.rawValue) did not keep the connection.") }
    }

    public func disconnect(_ agent: Agent) throws {
        switch agent {
        case .claude:
            try run(agent, ["mcp", "remove", "--scope", "user", "keys"])
        case .codex:
            try run(agent, ["mcp", "remove", "keys"])
        case .antigravity:
            try updateAntigravityConfig { servers in
                servers.removeValue(forKey: "keys")
            }
        }
    }

    public struct InstallGuide {
        public let configPath: String
        public let cliCommand: String?
        public let snippet: String
    }

    public func installGuide(for agent: Agent, transport: MCPTransport, port: UInt16) -> InstallGuide {
        let url = Self.mcpURL(port: port)
        switch (agent, transport) {
        case (.claude, .http):
            return InstallGuide(
                configPath: "~/.claude.json",
                cliCommand: "claude mcp add --transport http --scope user keys \(url)",
                snippet: """
                {
                  "mcpServers": {
                    "keys": {
                      "type": "http",
                      "url": "\(url)"
                    }
                  }
                }
                """
            )
        case (.claude, .stdio):
            return InstallGuide(
                configPath: "~/.claude.json",
                cliCommand: "claude mcp add --scope user keys -- \(Self.program) mcp",
                snippet: """
                {
                  "mcpServers": {
                    "keys": {
                      "command": "\(Self.program)",
                      "args": ["mcp"]
                    }
                  }
                }
                """
            )
        case (.codex, .http):
            return InstallGuide(
                configPath: "~/.codex/config.toml",
                cliCommand: "codex mcp add keys --url \(url)",
                snippet: """
                [mcp_servers.keys]
                url = "\(url)"
                """
            )
        case (.codex, .stdio):
            return InstallGuide(
                configPath: "~/.codex/config.toml",
                cliCommand: "codex mcp add keys -- \(Self.program) mcp",
                snippet: """
                [mcp_servers.keys]
                command = "\(Self.program)"
                args = ["mcp"]
                """
            )
        case (.antigravity, .http):
            return InstallGuide(
                configPath: "~/.gemini/config/mcp_config.json",
                cliCommand: nil,
                snippet: """
                {
                  "mcpServers": {
                    "keys": {
                      "url": "\(url)"
                    }
                  }
                }
                """
            )
        case (.antigravity, .stdio):
            return InstallGuide(
                configPath: "~/.gemini/config/mcp_config.json",
                cliCommand: nil,
                snippet: """
                {
                  "mcpServers": {
                    "keys": {
                      "command": "\(Self.program)",
                      "args": ["mcp"]
                    }
                  }
                }
                """
            )
        }
    }

    private func updateAntigravityConfig(_ mutate: (inout [String: Any]) -> Void) throws {
        let folder = (antigravityConfigFile as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if let existing = FileManager.default.contents(atPath: antigravityConfigFile), !existing.isEmpty {
            guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw KeysError("\(places.short(antigravityConfigFile)) is not valid JSON.")
            }
            root = parsed
        }
        var servers = root["mcpServers"] as? [String: Any] ?? [:]
        mutate(&servers)
        root["mcpServers"] = servers
        var data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(10)
        try writePrivate(data, to: antigravityConfigFile)
    }

    private func isLocalMCPURL(_ url: String) -> Bool {
        url.hasPrefix("http://127.0.0.1:") || url.hasPrefix("http://localhost:")
    }

    private func tomlSection(named name: String, in text: String) -> String? {
        let header = "[\(name)]"
        guard let start = text.range(of: header) else { return nil }
        let after = text[start.upperBound...]
        if let nextHeader = after.range(of: "\n[") {
            return String(after[..<nextHeader.lowerBound])
        }
        return String(after)
    }

    private func tomlStringValue(key: String, in section: String) -> String? {
        for rawLine in section.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let k = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard k == key else { continue }
            let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                return String(val.dropFirst().dropLast())
            }
        }
        return nil
    }

    private func run(_ agent: Agent, _ arguments: [String]) throws {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = path
        let out = try Runner.collect([agent.command] + arguments, env: env, folder: places.home, hide: [], seconds: 60)
        guard out.code == 0 else { throw KeysError("\(agent.rawValue) said: " + String(decoding: out.err + out.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    // MARK: The hourly scan

    public var scansHourly: Bool {
        guard let data = FileManager.default.contents(atPath: agentFile),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        return (plist["ProgramArguments"] as? [String])?.first == Self.program
    }

    public func scanHourly(_ on: Bool) throws {
        let user = "gui/\(getuid())"
        _ = try? Runner.collect(["/bin/launchctl", "bootout", user + "/" + Self.label], env: [:], folder: "/", hide: [], seconds: 20)
        unlink(agentFile)
        guard on else { return }
        let plist: [String: Any] = ["Label": Self.label, "ProgramArguments": [Self.program, "scan", "--quiet"], "StartInterval": 3600,
                                    "ProcessType": "Background", "LowPriorityIO": true, "Nice": 10]
        try FileManager.default.createDirectory(atPath: (agentFile as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: agentFile))
        let out = try Runner.collect(["/bin/launchctl", "bootstrap", user, agentFile], env: [:], folder: "/", hide: [], seconds: 20)
        guard out.code == 0 else { throw KeysError("macOS did not accept the hourly scan: " + String(decoding: out.err, as: UTF8.self)) }
    }
}
