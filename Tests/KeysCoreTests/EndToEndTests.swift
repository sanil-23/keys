import Foundation
import XCTest
@testable import KeysCore

final class EndToEndTests: TemporaryHome {
    private var binaryURL: URL {
        let products = Bundle(for: EndToEndTests.self).bundleURL.deletingLastPathComponent()
        let sibling = products.appendingPathComponent("Keys")
        if FileManager.default.isExecutableFile(atPath: sibling.path) { return sibling }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return root.appendingPathComponent(".build/debug/Keys")
    }

    private struct CLIResult {
        let code: Int32
        let stdout: String
        let stderr: String
    }

    private func runCLI(
        _ args: [String],
        in folder: String? = nil,
        stdin: String? = nil,
        approve: Bool = true,
        extraEnv: [String: String] = [:]
    ) throws -> CLIResult {
        let process = Process()
        process.executableURL = binaryURL
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: folder ?? home)

        var env: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "HOME": home,
            "KEYS_TEST_HOME": home,
            "KEYS_TEST_APPROVE": approve ? "yes" : "no",
        ]
        for (k, v) in extraEnv { env[k] = v }
        process.environment = env

        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = inPipe

        try process.run()
        if let stdin {
            inPipe.fileHandleForWriting.write(Data(stdin.utf8))
        }
        inPipe.fileHandleForWriting.closeFile()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CLIResult(
            code: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }

    func testCLIFullLifecycleAndMasking() throws {
        // 1. Empty vault & help
        let help = try runCLI(["help"])
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.stdout.contains("keys run -- COMMAND"))

        let emptyList = try runCLI(["list"])
        XCTAssertEqual(emptyList.code, 0)
        XCTAssertTrue(emptyList.stdout.contains("The vault is empty"))

        // 2. Approval gate: add fails without approval
        write("Projects/app/.env", "API_KEY=\(one)\n")
        write("Projects/other/.env", "OTHER_KEY=\(two)\n")
        let deniedAdd = try runCLI(["add", "MAIN_KEY", "--var", "MAIN_KEY", "--project", home + "/Projects/app"], stdin: one + "\n", approve: false)
        XCTAssertNotEqual(deniedAdd.code, 0)
        XCTAssertTrue(deniedAdd.stderr.contains("Not approved"))

        // 3. Add key with approval (value never printed)
        let added = try runCLI(["add", "MAIN_KEY", "--var", "MAIN_KEY", "--note", "Primary fake key", "--project", home + "/Projects/app"], stdin: one + "\n")
        XCTAssertEqual(added.code, 0, added.stderr)
        XCTAssertFalse(added.stdout.contains(one))
        XCTAssertFalse(added.stderr.contains(one))

        // 4. Import .env from other project
        let imported = try runCLI(["import", home + "/Projects/other/.env"])
        XCTAssertEqual(imported.code, 0, imported.stderr)
        XCTAssertTrue(imported.stdout.contains("OTHER_KEY"))
        XCTAssertFalse(imported.stdout.contains(two))
        XCTAssertTrue(read("Projects/other/.env").contains(two), "import must not modify files")

        // 5. `here` shows allowed keys and refuses other project's key
        let hereApp = try runCLI(["here"], in: home + "/Projects/app")
        XCTAssertEqual(hereApp.code, 0)
        XCTAssertTrue(hereApp.stdout.contains("MAIN_KEY"))
        XCTAssertFalse(hereApp.stdout.contains("OTHER_KEY"))

        // 6. `keys run` gives allowed key, strips other vault keys from ambient env, and masks stdout/stderr
        let runOK = try runCLI(
            ["run", "--", "/bin/sh", "-c", "printf 'out:%s:%s' \"$MAIN_KEY\" \"$OTHER_KEY\"; printf 'err:%s' \"$MAIN_KEY\" >&2"],
            in: home + "/Projects/app",
            extraEnv: ["OTHER_KEY": two]
        )
        XCTAssertEqual(runOK.code, 0, runOK.stderr)
        XCTAssertTrue(runOK.stdout.contains("out:[hidden: MAIN_KEY]:"), "unexpected stdout: \(runOK.stdout)")
        XCTAssertFalse(runOK.stdout.contains(one))
        XCTAssertFalse(runOK.stdout.contains(two))
        XCTAssertTrue(runOK.stderr.contains("err:[hidden: MAIN_KEY]"), "unexpected stderr: \(runOK.stderr)")
        XCTAssertFalse(runOK.stderr.contains(one))

        // 7. `keys run` refuses disallowed --only and enforces RunPolicy options
        let runRefused = try runCLI(["run", "--only", "OTHER_KEY", "--", "/bin/echo", "hi"], in: home + "/Projects/app")
        XCTAssertNotEqual(runRefused.code, 0)
        XCTAssertTrue(runRefused.stderr.contains("not allowed"))

        // Default RunPolicy blocks env / printenv and shell env dumpers
        let blockedEnv = try runCLI(["run", "--", "/usr/bin/env"], in: home + "/Projects/app")
        XCTAssertNotEqual(blockedEnv.code, 0)
        XCTAssertTrue(blockedEnv.stderr.contains("blocked by Keys run policy"))

        let blockedShellEnv = try runCLI(["run", "--", "/bin/sh", "-c", "printenv"], in: home + "/Projects/app")
        XCTAssertNotEqual(blockedShellEnv.code, 0)
        XCTAssertTrue(blockedShellEnv.stderr.contains("blocked by Keys run policy"))

        // User can restrict a project to specific commands, disable shell wrappers, and clear restrictions
        let setAllowCmds = try runCLI(["policy", "--shell", "off", "--allow-cmd", "/bin/echo", home + "/Projects/app"])
        XCTAssertEqual(setAllowCmds.code, 0, setAllowCmds.stderr)
        XCTAssertTrue(setAllowCmds.stdout.contains("Allow shell wrappers (sh -c, etc.): off"))

        let blockedShell = try runCLI(["run", "--", "/bin/sh", "-c", "echo hi"], in: home + "/Projects/app")
        XCTAssertNotEqual(blockedShell.code, 0)
        XCTAssertTrue(blockedShell.stderr.contains("Shell wrappers"))

        let blockedUnlisted = try runCLI(["run", "--", "/usr/bin/printf", "hi"], in: home + "/Projects/app")
        XCTAssertNotEqual(blockedUnlisted.code, 0)
        XCTAssertTrue(blockedUnlisted.stderr.contains("not in the allowed commands"))

        let allowedEcho = try runCLI(["run", "--", "/bin/echo", "ok-from-allowlist"], in: home + "/Projects/app")
        XCTAssertEqual(allowedEcho.code, 0, allowedEcho.stderr)
        XCTAssertTrue(allowedEcho.stdout.contains("ok-from-allowlist"))

        let resetPolicy = try runCLI(["policy", "--shell", "on", "--clear-cmds", home + "/Projects/app"])
        XCTAssertEqual(resetPolicy.code, 0, resetPolicy.stderr)

        // 8. Scan, where, note, log
        let scan = try runCLI(["scan"])
        XCTAssertEqual(scan.code, 0, scan.stderr)
        XCTAssertTrue(scan.stdout.contains("hold a copy"))

        let whereOut = try runCLI(["where", "MAIN_KEY"])
        XCTAssertEqual(whereOut.code, 0)
        XCTAssertTrue(whereOut.stdout.contains("Projects/app/.env"))
        XCTAssertTrue(whereOut.stdout.contains("used 2×"))

        let noteOut = try runCLI(["note", "MAIN_KEY", "Updated fake note"])
        XCTAssertEqual(noteOut.code, 0)

        let logOut = try runCLI(["log"])
        XCTAssertEqual(logOut.code, 0)
        XCTAssertTrue(logOut.stdout.contains("used"))
        XCTAssertTrue(logOut.stdout.contains("refused"))
        XCTAssertFalse(logOut.stdout.contains(one))
        XCTAssertFalse(logOut.stdout.contains(two))

        // 9. Request & request-removal
        let req = try runCLI(["request", "OTHER_KEY", "--why", "Need it for tests"], in: home + "/Projects/app")
        XCTAssertEqual(req.code, 0)
        XCTAssertEqual(Requests(places).read().count, 1)

        // Allow clears matching access request
        let allowOut = try runCLI(["allow", "OTHER_KEY", home + "/Projects/app"])
        XCTAssertEqual(allowOut.code, 0)
        XCTAssertEqual(Requests(places).read().count, 0)

        // Disallow removes access
        let disallowOut = try runCLI(["disallow", "OTHER_KEY", home + "/Projects/app"])
        XCTAssertEqual(disallowOut.code, 0)

        // 10. Clean dry-run leaves file intact; clean removes line and keeps key; remove --anyway deletes key even with db copy
        write("Projects/app/data.db", "SQLite format 3\0" + one)
        let dryRun = try runCLI(["clean", "MAIN_KEY", "--dry-run"])
        XCTAssertEqual(dryRun.code, 0)
        XCTAssertTrue(read("Projects/app/.env").contains(one))

        let clean = try runCLI(["clean", "MAIN_KEY"])
        XCTAssertEqual(clean.code, 2, "exit 2 expected when binary/sqlite file left untouched")
        XCTAssertFalse(read("Projects/app/.env").contains(one))
        XCTAssertTrue(read("Projects/app/data.db").contains(one))

        // Key still exists in vault after clean
        let listAfterClean = try runCLI(["list"])
        XCTAssertTrue(listAfterClean.stdout.contains("MAIN_KEY"))

        // Remove without --anyway leaves it in vault without grants because data.db still holds a copy
        let removePartial = try runCLI(["remove", "MAIN_KEY"])
        XCTAssertEqual(removePartial.code, 2)
        XCTAssertTrue(removePartial.stdout.contains("stays in the vault without access"))

        // Remove --anyway deletes it from vault
        let removeAnyway = try runCLI(["remove", "MAIN_KEY", "--anyway"])
        XCTAssertEqual(removeAnyway.code, 2)
        XCTAssertTrue(removeAnyway.stdout.contains("no longer in the vault"))
    }

    func testSetupCommandAndFakeAgentConnections() throws {
        // Create fake `claude` and `codex` binaries in home/bin so Setup runs against TemporaryHome safely
        let binDir = home + "/bin"
        let claudeScript = """
        #!/bin/sh
        if [ "$1" = "mcp" ] && [ "$2" = "add" ]; then
          mkdir -p "$HOME"
          if [ "$3" = "--transport" ] && [ "$4" = "http" ]; then
            printf '{"mcpServers":{"keys":{"type":"http","url":"%s"}}}\n' "$8" > "$HOME/.claude.json"
          else
            printf '{"mcpServers":{"keys":{"command":"%s"}}}\n' "$7" > "$HOME/.claude.json"
          fi
          exit 0
        fi
        if [ "$1" = "mcp" ] && [ "$2" = "remove" ]; then
          printf '{"mcpServers":{}}\n' > "$HOME/.claude.json"
          exit 0
        fi
        exit 1
        """
        let codexScript = """
        #!/bin/sh
        if [ "$1" = "mcp" ] && [ "$2" = "add" ]; then
          mkdir -p "$HOME/.codex"
          if [ "$4" = "--url" ]; then
            printf '[mcp_servers.keys]\nurl = "%s"\n' "$5" > "$HOME/.codex/config.toml"
          else
            printf '[mcp_servers.keys]\ncommand = "%s"\n' "$5" > "$HOME/.codex/config.toml"
          fi
          exit 0
        fi
        if [ "$1" = "mcp" ] && [ "$2" = "remove" ]; then
          mkdir -p "$HOME/.codex"
          printf '' > "$HOME/.codex/config.toml"
          exit 0
        fi
        exit 1
        """
        let claudePath = write("bin/claude", claudeScript)
        let codexPath = write("bin/codex", codexScript)
        chmod(claudePath, 0o755)
        chmod(codexPath, 0o755)

        let cmdOn = try runCLI(["setup", "command"])
        XCTAssertEqual(cmdOn.code, 0, cmdOn.stderr)
        XCTAssertTrue(cmdOn.stdout.contains("✓ the keys command"))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: home + "/.local/bin/keys"), canonical(binaryURL.path))

        let cmdOff = try runCLI(["setup", "command", "--off"])
        XCTAssertEqual(cmdOff.code, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home + "/.local/bin/keys"))

        let claudeOn = try runCLI(["setup", "claude"], extraEnv: ["PATH": binDir + ":/usr/bin:/bin"])
        XCTAssertEqual(claudeOn.code, 0, claudeOn.stderr)
        XCTAssertTrue(claudeOn.stdout.contains("✓ Claude Code (HTTP: http://127.0.0.1:27182/mcp)"))

        let codexOn = try runCLI(["setup", "codex", "--stdio"], extraEnv: ["PATH": binDir + ":/usr/bin:/bin"])
        XCTAssertEqual(codexOn.code, 0, codexOn.stderr)
        XCTAssertTrue(codexOn.stdout.contains("✓ Codex (Stdio)"))

        let claudeOff = try runCLI(["setup", "claude", "--off"], extraEnv: ["PATH": binDir + ":/usr/bin:/bin"])
        XCTAssertEqual(claudeOff.code, 0, claudeOff.stderr)
        XCTAssertTrue(claudeOff.stdout.contains("– Claude Code"))

        // Antigravity writes ~/.gemini/config/mcp_config.json while preserving existing servers
        write(".gemini/config/mcp_config.json", #"{"mcpServers":{"existing":{"url":"https://example.com/mcp"}}}"#)
        let agyHTTP = try runCLI(["setup", "antigravity"])
        XCTAssertEqual(agyHTTP.code, 0, agyHTTP.stderr)
        XCTAssertTrue(agyHTTP.stdout.contains("✓ Antigravity (HTTP: http://127.0.0.1:27182/mcp)"))
        let agyText1 = read(".gemini/config/mcp_config.json")
        XCTAssertTrue(agyText1.contains("https://example.com/mcp"))
        XCTAssertTrue(agyText1.contains("http://127.0.0.1:27182/mcp"))

        let agyStdio = try runCLI(["setup", "antigravity", "--stdio"])
        XCTAssertEqual(agyStdio.code, 0, agyStdio.stderr)
        XCTAssertTrue(agyStdio.stdout.contains("✓ Antigravity (Stdio)"))

        let agyOff = try runCLI(["setup", "antigravity", "--off"])
        XCTAssertEqual(agyOff.code, 0, agyOff.stderr)
        XCTAssertTrue(agyOff.stdout.contains("– Antigravity"))
        XCTAssertTrue(read(".gemini/config/mcp_config.json").contains("https://example.com/mcp"))
        XCTAssertFalse(read(".gemini/config/mcp_config.json").contains("127.0.0.1:27182"))
    }

    func testMCPServerEndToEnd() throws {
        write("Projects/app/.env", "API_KEY=\(one)\n")
        _ = try runCLI(["add", "API_KEY", "--var", "API_KEY", "--note", "MCP test key", "--project", home + "/Projects/app"], stdin: one + "\n")
        _ = try runCLI(["add", "OTHER_KEY", "--var", "OTHER_KEY"], stdin: two + "\n")
        _ = try runCLI(["scan"])

        let process = Process()
        process.executableURL = binaryURL
        process.arguments = ["mcp"]
        process.currentDirectoryURL = URL(fileURLWithPath: home + "/Projects/app")
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "HOME": home,
            "KEYS_TEST_HOME": home,
            "OTHER_KEY": two,
        ]
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        process.standardInput = inPipe
        process.standardError = errPipe
        process.standardOutput = outPipe
        try process.run()

        // Line-based JSON-RPC reader
        let reader = outPipe.fileHandleForReading
        var buffer = Data()
        func send(_ obj: [String: Any]) throws {
            var d = try JSONSerialization.data(withJSONObject: obj)
            d.append(10)
            inPipe.fileHandleForWriting.write(d)
        }
        func recv() throws -> [String: Any] {
            while true {
                if let nl = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<nl])
                    buffer.removeSubrange(...nl)
                    if let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] { return obj }
                }
                let chunk = reader.availableData
                if chunk.isEmpty { XCTFail("MCP stdout closed early"); return [:] }
                buffer += chunk
            }
        }

        // 1. Initialize + notification
        try send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]])
        let initReply = try recv()
        let initResult = initReply["result"] as? [String: Any]
        XCTAssertEqual(initResult?["protocolVersion"] as? String, "2025-11-25")
        try send(["jsonrpc": "2.0", "method": "notifications/initialized"])

        // 2. tools/list
        try send(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let listReply = try recv()
        let tools = (listReply["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), ["keys_list", "keys_where", "keys_run", "keys_import", "keys_request"])

        // 3. keys_list (all, with null folder, and with project folder)
        try send(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "keys_list", "arguments": ["folder": NSNull()]]])
        let listAll = try recv()
        let allText = (((listAll["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(allText.contains("API_KEY"))
        XCTAssertTrue(allText.contains("OTHER_KEY"))
        XCTAssertTrue(allText.contains("[fp:"))
        XCTAssertFalse(allText.contains(one))
        XCTAssertFalse(allText.contains(two))

        try send(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "keys_list", "arguments": ["folder": home + "/Projects/app"]]])
        let listFolder = try recv()
        let folderText = (((listFolder["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(folderText.contains("API_KEY"))
        XCTAssertFalse(folderText.contains("OTHER_KEY"))

        // 4. keys_run masks values and strips ambient vault keys
        try send([
            "jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": [
                "name": "keys_run",
                "arguments": [
                    "folder": home + "/Projects/app",
                    "command": ["/bin/sh", "-c", "printf 'val=%s;other=%s' \"$API_KEY\" \"$OTHER_KEY\""],
                ],
            ],
        ])
        let runReply = try recv()
        let runResult = runReply["result"] as? [String: Any]
        XCTAssertEqual(runResult?["isError"] as? Bool, false)
        let runText = ((runResult?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(runText.contains("val=[hidden: API_KEY];other="))
        XCTAssertFalse(runText.contains(one))
        XCTAssertFalse(runText.contains(two))

        // 5. keys_where
        try send(["jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": ["name": "keys_where", "arguments": ["name": "API_KEY"]]])
        let whereReply = try recv()
        let whereText = (((whereReply["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(whereText.contains("Projects/app/.env"))
        XCTAssertTrue(whereText.contains("used 1 times"))

        // 6. keys_request (access and add) & keys_import
        try send([
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": [
                "name": "keys_request",
                "arguments": ["name": "OTHER_KEY", "kind": "access", "folder": home + "/Projects/app", "reason": "Need it for integration test"],
            ],
        ])
        let reqReply = try recv()
        XCTAssertEqual((reqReply["result"] as? [String: Any])?["isError"] as? Bool, false)
        XCTAssertEqual(Requests(places).read().count, 1)

        let three = "fake-value-THREE-xyz123456"
        write("Projects/newapp/.env", "NEW_API_KEY=\(three)\n")
        write("Projects/otherapp/.env", "OTHER_ALIAS_KEY=\(three)\n")

        // Missing note/notes must be rejected
        try send([
            "jsonrpc": "2.0", "id": 90, "method": "tools/call",
            "params": [
                "name": "keys_import",
                "arguments": ["folder": home + "/Projects/newapp"],
            ],
        ])
        let missingNoteReply = try recv()
        XCTAssertEqual((missingNoteReply["result"] as? [String: Any])?["isError"] as? Bool, true)

        try send([
            "jsonrpc": "2.0", "id": 9, "method": "tools/call",
            "params": [
                "name": "keys_import",
                "arguments": [
                    "files": [home + "/Projects/newapp/.env", home + "/Projects/otherapp/.env"],
                    "note": "Shared key across newapp and otherapp",
                    "notes": ["NEW_API_KEY": "Primary LLM gateway key"],
                    "reason": "Load shared keys",
                ],
            ],
        ])
        let importReply = try recv()
        let importResult = importReply["result"] as? [String: Any]
        XCTAssertEqual(importResult?["isError"] as? Bool, false)
        let importText = ((importResult?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(importText.contains("1 unique key from 2 files"), importText)
        XCTAssertTrue(importText.contains("NEW_API_KEY"), importText)
        XCTAssertTrue(importText.contains("Primary LLM gateway key"), importText)
        XCTAssertFalse(importText.contains(three), "keys_import must never return raw values")

        // kind=add without note must be rejected
        try send([
            "jsonrpc": "2.0", "id": 100, "method": "tools/call",
            "params": [
                "name": "keys_request",
                "arguments": ["name": "STRIPE_SECRET", "kind": "add", "reason": "Need Stripe key"],
            ],
        ])
        let missingAddNoteReply = try recv()
        XCTAssertEqual((missingAddNoteReply["result"] as? [String: Any])?["isError"] as? Bool, true)

        try send([
            "jsonrpc": "2.0", "id": 10, "method": "tools/call",
            "params": [
                "name": "keys_request",
                "arguments": ["name": "STRIPE_SECRET", "kind": "add", "variable": "STRIPE_SECRET_KEY", "folder": home + "/Projects/app", "note": "Payments key", "reason": "Need Stripe key for checkout"],
            ],
        ])
        let addReqReply = try recv()
        XCTAssertEqual((addReqReply["result"] as? [String: Any])?["isError"] as? Bool, false)
        let savedRequests = Requests(places).read()
        XCTAssertEqual(savedRequests.count, 3)
        XCTAssertTrue(savedRequests.contains { $0.kind == "import" && $0.note == "Shared key across newapp and otherapp" && $0.keyNotes == ["NEW_API_KEY": "Primary LLM gateway key"] })
        XCTAssertTrue(savedRequests.contains { $0.kind == "add" && $0.key == "STRIPE_SECRET" && $0.variable == "STRIPE_SECRET_KEY" && $0.note == "Payments key" })

        // 7. Unknown method returns JSON-RPC -32601
        try send(["jsonrpc": "2.0", "id": 8, "method": "nonexistent/method"])
        let unknownReply = try recv()
        XCTAssertEqual((unknownReply["error"] as? [String: Any])?["code"] as? Int, -32601)

        // 8. Malformed JSON returns -32700
        inPipe.fileHandleForWriting.write(Data("{not-json\n".utf8))
        let parseErr = try recv()
        XCTAssertEqual((parseErr["error"] as? [String: Any])?["code"] as? Int, -32700)

        inPipe.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testMCPHTTPServerEndToEnd() throws {
        write("Projects/app/.env", "API_KEY=\(one)\n")
        _ = try runCLI(["add", "API_KEY", "--var", "API_KEY", "--project", home + "/Projects/app"], stdin: one + "\n")
        _ = try runCLI(["add", "OTHER_KEY", "--var", "OTHER_KEY"], stdin: two + "\n")

        let process = Process()
        process.executableURL = binaryURL
        process.arguments = ["mcp", "--http", "--port", "0"]
        process.currentDirectoryURL = URL(fileURLWithPath: home)
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "HOME": home,
            "KEYS_TEST_HOME": home,
            "OTHER_KEY": two,
        ]
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }

        // Wait for "Keys MCP server listening on http://127.0.0.1:<port>/mcp\n"
        var banner = Data()
        let reader = outPipe.fileHandleForReading
        while !banner.contains(10) {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            banner += chunk
        }
        let line = String(decoding: banner, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let urlRange = line.range(of: "http://127.0.0.1:") else {
            let errText = String(decoding: errPipe.fileHandleForReading.availableData, as: UTF8.self)
            XCTFail("HTTP MCP server failed to start: \(line) \(errText)")
            return
        }
        let mcpURL = URL(string: String(line[urlRange.lowerBound...]))!
        let healthURL = mcpURL.deletingLastPathComponent().appendingPathComponent("health")

        func httpRequest(_ url: URL, method: String, headers: [String: String] = [:], json: [String: Any]? = nil) throws -> (Int, [AnyHashable: Any], Data) {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 10
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            if let json {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: json)
            }
            let sem = DispatchSemaphore(value: 0)
            var outStatus = 0
            var outHeaders: [AnyHashable: Any] = [:]
            var outData = Data()
            var outErr: Error?
            URLSession.shared.dataTask(with: req) { data, resp, err in
                outErr = err
                if let http = resp as? HTTPURLResponse {
                    outStatus = http.statusCode
                    outHeaders = http.allHeaderFields
                }
                if let data { outData = data }
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 10)
            if let outErr { throw outErr }
            return (outStatus, outHeaders, outData)
        }

        // 1. Health endpoint
        let (hCode, _, hData) = try httpRequest(healthURL, method: "GET")
        XCTAssertEqual(hCode, 200)
        let healthObj = try JSONSerialization.jsonObject(with: hData) as? [String: Any]
        XCTAssertEqual(healthObj?["status"] as? String, "ok")

        // 2. Reject browser Origin header (CSRF / DNS-rebinding defense)
        let (csrfCode, _, _) = try httpRequest(mcpURL, method: "POST", headers: ["Origin": "https://evil.example"], json: ["jsonrpc": "2.0", "id": 1, "method": "ping"])
        XCTAssertEqual(csrfCode, 403)

        // 3. Initialize & capture Mcp-Session-Id
        let (initCode, initHeaders, initData) = try httpRequest(
            mcpURL,
            method: "POST",
            json: [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": ["protocolVersion": "2025-11-25", "clientInfo": ["name": "claude-code", "version": "1.0"]],
            ]
        )
        XCTAssertEqual(initCode, 200)
        let sessionID = initHeaders.first { "\($0.key)".lowercased() == "mcp-session-id" }?.value as? String
        XCTAssertNotNil(sessionID)
        let initObj = try JSONSerialization.jsonObject(with: initData) as? [String: Any]
        XCTAssertEqual((initObj?["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")

        // 4. Notification returns 202
        let (notifCode, _, _) = try httpRequest(mcpURL, method: "POST", headers: ["Mcp-Session-Id": sessionID!], json: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        XCTAssertEqual(notifCode, 202)

        // 5. tools/call keys_run masks value, strips ambient vault key, and logs caller "Claude Code"
        let (runCode, _, runData) = try httpRequest(
            mcpURL,
            method: "POST",
            headers: ["Mcp-Session-Id": sessionID!],
            json: [
                "jsonrpc": "2.0",
                "id": 2,
                "method": "tools/call",
                "params": [
                    "name": "keys_run",
                    "arguments": [
                        "folder": home + "/Projects/app",
                        "command": ["/bin/sh", "-c", "printf 'val=%s;other=%s' \"$API_KEY\" \"$OTHER_KEY\""],
                    ],
                ],
            ]
        )
        XCTAssertEqual(runCode, 200)
        let runObj = try JSONSerialization.jsonObject(with: runData) as? [String: Any]
        let runText = (((runObj?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(runText.contains("val=[hidden: API_KEY];other="))
        XCTAssertFalse(runText.contains(one))
        XCTAssertFalse(runText.contains(two))

        let events = Log(places).read()
        XCTAssertEqual(events.last?.caller.agent, "Claude Code")
        XCTAssertEqual(events.last?.caller.session, sessionID)

        // 6. DELETE /mcp terminates session
        let (delCode, _, _) = try httpRequest(mcpURL, method: "DELETE", headers: ["Mcp-Session-Id": sessionID!])
        XCTAssertEqual(delCode, 200)
    }
}
