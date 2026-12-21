import XCTest
@testable import KeysCore

final class MemoryStore: KeyStore {
    var data = VaultData()
    func load() throws -> VaultData { data }
    func save(_ data: VaultData) throws { self.data = data }
}

final class Answer: Approver {
    var yes = true
    var asked: [String] = []
    func approve(_ reason: String) throws {
        asked.append(reason)
        if !yes { throw KeysError("Not approved, so nothing was changed.") }
    }
}

func sh(_ command: String, in folder: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", command]
    p.currentDirectoryURL = URL(fileURLWithPath: folder)
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.environment = ["PATH": "/usr/bin:/bin", "HOME": folder, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
                     "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com", "GIT_CONFIG_GLOBAL": "/dev/null"]
    try! p.run()
    p.waitUntilExit()
    XCTAssertEqual(p.terminationStatus, 0, command)
}

class TemporaryHome: XCTestCase {
    var home = ""
    var places: Places!
    let one = "fake-value-ONE-abcdef123456"
    let two = "fake/value+TWO=\"quoted\"&987654"

    override func setUpWithError() throws {
        home = canonical(NSTemporaryDirectory()) + "/keys-test-" + UUID().uuidString
        places = Places(home: home, support: home + "/support")
        try FileManager.default.createDirectory(atPath: home + "/Projects", withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    @discardableResult
    func write(_ path: String, _ text: String) -> String {
        let full = home + "/" + path
        try! FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: URL(fileURLWithPath: full))
        return full
    }

    func read(_ path: String) -> String { try! String(contentsOfFile: path.hasPrefix("/") ? path : home + "/" + path, encoding: .utf8) }
}

final class MatcherTests: XCTestCase {
    func testAgreesWithAPlainSearchOnRandomData() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<60 {
            // Few different letters, so that near misses and overlaps are common.
            let letters = Array("abcd")
            let keys = (0..<5).map { n in Key(name: "\(n)", variable: "K", value: String((0..<Int.random(in: 8...14, using: &random)).map { _ in letters.randomElement()! })) }
            var text = String((0..<3000).map { _ in letters.randomElement()! })
            for key in keys { text.insert(contentsOf: key.value, at: text.index(text.startIndex, offsetBy: Int.random(in: 0...text.count))) }
            let bytes = Array(text.utf8)
            var expected = Set<String>()
            for key in keys { let v = Array(key.value.utf8); for i in 0...(bytes.count - v.count) where bytes[i..<(i + v.count)].elementsEqual(v) { expected.insert("\(i) \(key.id)") } }
            var found = Set<String>()
            bytes.withUnsafeBytes { Matcher(keys).each(in: $0) { at, _, id in found.insert("\(at) \(id)") } }
            XCTAssertEqual(found, expected)
        }
    }

    func testFindsAValueAcrossTwoPiecesOfALargeFileOnce() throws {
        let key = Key(name: "K", variable: "K", value: "fake-value-across-the-edge")
        let path = NSTemporaryDirectory() + UUID().uuidString
        defer { unlink(path) }
        for at in [(1 << 20) - 10, (1 << 20) - 26, 1 << 20, (2 << 20) - 3] {
            var data = Data(repeating: 120, count: 3 << 20)
            data.replaceSubrange(at..<(at + key.value.utf8.count), with: Data(key.value.utf8))
            try data.write(to: URL(fileURLWithPath: path))
            let fd = open(path, O_RDONLY)
            defer { close(fd) }
            XCTAssertEqual(try Matcher([key]).places(inFile: fd).map(\.offset), [at])
        }
    }

    func testMaskerHidesAValueHoweverTheOutputIsCut() {
        let key = Key(name: "K", variable: "K", value: "fake-value-12345")
        let text = "before fake-value-12345 middle fake-fake-value-12345 fake-val"
        for size in 1...text.count {
            let masker = Masker([key])
            var out = Data(), rest = Data(text.utf8)
            while !rest.isEmpty { out += masker.pass(Data(rest.prefix(size))); rest = Data(rest.dropFirst(size)) }
            out += masker.pass(Data(), last: true)
            XCTAssertEqual(String(decoding: out, as: UTF8.self), "before [hidden: K] middle fake-[hidden: K] fake-val", "pieces of \(size)")
        }
    }

    func testMaskerLetsAPromptThroughAtOnce() {
        XCTAssertEqual(Masker([Key(name: "K", variable: "K", value: "fake-value-12345")]).pass(Data("Continue? ".utf8)), Data("Continue? ".utf8))
    }

    func testMaskerHidesBase64AndHexEncodings() {
        let value = "fake-secret-value-9876"
        let key = Key(name: "K", variable: "K", value: value)
        let b64 = Data(value.utf8).base64EncodedString()
        let hex = value.utf8.map { String(format: "%02x", $0) }.joined()
        let masked = Masker.mask("raw=\(value) b64=\(b64) hex=\(hex)", [key])
        XCTAssertEqual(masked, "raw=[hidden: K] b64=[hidden: K] hex=[hidden: K]")
    }
}

final class EnvFileTests: XCTestCase {
    func entries(_ text: String) -> [String: String] { Dictionary(EnvFile(Array(text.utf8)).entries.map { ($0.variable, $0.value) }, uniquingKeysWith: { $1 }) }

    func testReadsTheUsualSpellings() {
        let found = entries("A=plain\nexport B=\"two words\"  # note\nC='single # kept'\n  D = spaced   # note\nE=a#b\r\n#F=off\nG=\"x\\ny\"\nH=\"line1\nline2\"\nI=last")
        XCTAssertEqual(found, ["A": "plain", "B": "two words", "C": "single # kept", "D": "spaced", "E": "a#b", "G": "x\ny", "H": "line1\nline2", "I": "last"])
    }

    func testLeavesLinesThatDoMoreThanAssign() {
        XCTAssertEqual(entries("A=\"x\"; echo hi\nif [ 1 ]; then\nB=ok"), ["B": "ok"])
    }

    func testPicksLikelyKeysOnly() {
        let file = EnvFile(Array("API_KEY=abcdef123456\nPORT=3000\nAPI_URL=https://example.com/api\nDATABASE_URL=postgres://u:pass1234@host/db\nKEY_REF=$OTHER_KEY\nKEY_FILE=/etc/some/key.pem\nTOKEN=short\nPUBLIC_NAME=abcdefgh1234".utf8))
        XCTAssertEqual(file.likelyKeys.map(\.variable), ["API_KEY", "DATABASE_URL"])
    }
}

final class AccessTests: TemporaryHome {
    func vault(_ rules: [(String, String, [String])]) -> VaultData {
        var data = VaultData()
        for (name, variable, folders) in rules { data.keys.append(Key(name: name, variable: variable, value: "fake-value-\(name)", grants: folders.map { home + "/" + $0 })) }
        return data
    }

    func names(_ data: VaultData, _ folder: String, use: [String] = []) throws -> [String] {
        try Access(data, project: .of(home + "/" + folder), use: use).keys.map(\.name)
    }

    func testAWorktreeSharesItsRepositorysKeysAndItsOwnRulesWin() throws {
        write("Projects/app/backend/x", "")
        sh("git init -q . && git add . && git commit -qm a && git worktree add -q ../app-two", in: home + "/Projects/app")
        let data = vault([("main", "K", ["Projects/app"]), ("second", "K", ["Projects/app-two"]), ("back", "B", ["Projects/app/backend"])])
        XCTAssertEqual(Project.of(home + "/Projects/app-two/backend").root, home + "/Projects/app")
        XCTAssertEqual(try names(data, "Projects/app"), ["main"])
        XCTAssertEqual(try names(data, "Projects/app-two"), ["second"])
        XCTAssertEqual(try names(data, "Projects/app-two/backend"), ["back", "second"])
        XCTAssertEqual(try names(data, "Projects/app/backend"), ["back", "main"])
    }

    func testARuleDoesNotReachIntoAnotherRepositoryInside() throws {
        write("Projects/outer/inner/x", "")
        sh("git init -q . && cd inner && git init -q .", in: home + "/Projects/outer")
        let data = vault([("k", "K", ["Projects/outer"]), ("all", "A", ["Projects"])])
        XCTAssertEqual(try names(data, "Projects/outer"), ["k"])
        XCTAssertEqual(try names(data, "Projects/outer/inner"), [])
    }

    func testAMadeUpGitFileCannotClaimAProject() throws {
        write("Projects/app/x", "")
        sh("git init -q . && git add . && git commit -qm a && git worktree add -q ../real", in: home + "/Projects/app")
        write("Projects/fake/.git", "gitdir: \(home)/Projects/app/.git/worktrees/real\n")
        XCTAssertEqual(Project.of(home + "/Projects/real").root, home + "/Projects/app")
        XCTAssertEqual(Project.of(home + "/Projects/fake").root, home + "/Projects/fake")
    }

    func testANeighbourWithALongerNameGetsNothing() throws {
        write("Projects/app-other/x", "")
        XCTAssertEqual(try names(vault([("k", "K", ["Projects/app"])]), "Projects/app-other"), [])
    }

    func testTwoKeysForOneVariableNeedAChoice() throws {
        write("Projects/app/x", "")
        let data = vault([("live", "K", ["Projects/app"]), ("test", "K", ["Projects/app"])])
        let access = try Access(data, project: .of(home + "/Projects/app"))
        XCTAssertEqual(access.unclear, ["K": ["live", "test"]])
        XCTAssertEqual(access.keys, [])
        XCTAssertEqual(try names(data, "Projects/app", use: ["test"]), ["test"])
        XCTAssertThrowsError(try names(data, "Projects/app", use: ["nope"]))
    }
}

final class VaultTests: TemporaryHome {
    func testNothingChangesWithoutApproval() throws {
        let store = MemoryStore(), answer = Answer()
        answer.yes = false
        let vault = Vault(store: store, approver: answer, places: places)
        XCTAssertThrowsError(try vault.change("add") { try Vault.add(Key(name: "K", variable: "K", value: self.one), to: &$0) })
        XCTAssertEqual(store.data.keys, [])
    }

    func testNobodyIsAskedToApproveWhatCannotWork() {
        let answer = Answer()
        let vault = Vault(store: MemoryStore(), approver: answer, places: places)
        for (variable, value) in [("K", "short"), ("K", "aaaaaaaaaaaa"), ("PATH", one), ("DYLD_INSERT_LIBRARIES", one), ("A-B", one)] {
            XCTAssertThrowsError(try vault.change("add") { try Vault.add(Key(name: "K", variable: variable, value: value), to: &$0) })
        }
        XCTAssertEqual(answer.asked, [])
    }

    func testTheSameValueIsStoredOnce() throws {
        var data = VaultData()
        try Vault.add(Key(name: "K", variable: "K", value: one, grants: ["/a"]), to: &data)
        XCTAssertEqual(try Vault.add(Key(name: "K2", variable: "K", value: one, grants: ["/b"]), to: &data), "K")
        XCTAssertEqual(try Vault.add(Key(name: "K3", variable: "OTHER", value: one, note: "Shared remark", grants: ["/c"]), to: &data), "K")
        XCTAssertEqual(data.keys.count, 1)
        XCTAssertEqual(data.keys.map(\.grants), [["/a", "/b", "/c"]])
        XCTAssertEqual(data.keys[0].aliases, ["/c": "OTHER"])
        XCTAssertEqual(data.keys[0].note, "Shared remark")
        XCTAssertEqual(Vault.freeName("K", folder: "/x/tiny", in: data), "K@tiny")

        write("Projects/alpha/.env", "SHARED_KEY=\(two)\n")
        write("Projects/beta/.env", "BETA_SHARED_KEY=\(two)\n")
        let service = Service(places: places, store: MemoryStore(), approver: Answer())
        let cands = try service.candidates([home + "/Projects/alpha/.env", home + "/Projects/beta/.env"], defaultNote: "Shared across alpha and beta")
        let groups = Service.groupCandidates(cands, vault: try service.vault.read())
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].entries.count, 2)
        XCTAssertTrue(groups[0].fingerprint.hasPrefix("fp:"))
        let imported = try service.bringIn(cands, caller: Caller(agent: "you"))
        XCTAssertEqual(imported.count, 1)
        let vaultData = try service.vault.read()
        XCTAssertNotNil(vaultData.fingerprintKey)
        XCTAssertEqual(vaultData.keys.count, 1)
        XCTAssertEqual(Set(vaultData.keys[0].grants), [home + "/Projects/alpha", home + "/Projects/beta"])
        XCTAssertEqual(try Access(vaultData, project: .of(home + "/Projects/beta")).variable(for: vaultData.keys[0]), "BETA_SHARED_KEY")
        XCTAssertEqual(vaultData.fingerprint(for: two), vaultData.fingerprint(for: vaultData.keys[0]))
        XCTAssertNotEqual(vaultData.fingerprint(for: one), vaultData.fingerprint(for: two))
    }

    func testAKeyNeverPrintsItsValue() { XCTAssertFalse("\(Key(name: "K", variable: "K", value: one))".contains(one)) }

    func testRevealRequiresApprovalAndLogsViewEvent() throws {
        let store = MemoryStore(), answer = Answer()
        let service = Service(places: places, store: store, approver: answer)
        _ = try service.add(Key(name: "K", variable: "K", value: one), caller: Caller(agent: "you"))
        answer.yes = false
        XCTAssertThrowsError(try service.reveal("K", caller: Caller(agent: "you")))
        XCTAssertFalse(service.log.read().contains { $0.what == "viewed" })
        answer.yes = true
        XCTAssertEqual(try service.reveal("K", caller: Caller(agent: "you")), one)
        XCTAssertTrue(service.log.read().contains { $0.what == "viewed" && $0.keys == ["K"] })
    }

    func testTheRealKeychainKeepsAndReturnsTheVault() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["CI"] != nil, "Real login Keychain requires an unlocked GUI keychain session.")
        let store = KeychainStore(service: "com.sanil.keys.test." + UUID().uuidString)
        defer { store.erase() }
        XCTAssertEqual(try store.load(), VaultData())
        var data = VaultData()
        for n in 0..<60 { try Vault.add(Key(name: "K\(n)", variable: "K", value: one + "\(n)", note: "note", grants: ["/a/b"]), to: &data) }
        try store.save(data)
        XCTAssertEqual(try store.load().keys.map(\.value), data.keys.map(\.value))
        data.keys.removeFirst()
        try store.save(data)
        XCTAssertEqual(try store.load().keys.count, 59)
    }
}

final class ScanAndRemoveTests: TemporaryHome {
    lazy var first = Key(name: "ONE", variable: "ONE_KEY", value: one)
    lazy var second = Key(name: "TWO", variable: "TWO_KEY", value: two)

    /// Makes a file look as old as it says, with status time too, by scanning "later".
    func settle() { Thread.sleep(forTimeInterval: 3.2) }

    func paths(_ state: ScanState, _ key: Key) -> [String] { state.hits.filter { $0.keys.contains(key.id) }.map { String($0.path.dropFirst(home.count + 1)) } }

    func testFindsValuesInEverySpellingAndSkipsWhatItShould() throws {
        write("Projects/a/.env", "ONE_KEY=\(one)\nTWO_KEY='\(two)'\n")
        write("Projects/a/node_modules/x.js", one)
        write("Projects/a/web.txt", "https://x/?k=" + two.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))!)
        let json = String(decoding: try JSONSerialization.data(withJSONObject: ["text": "TWO_KEY=" + two]), as: UTF8.self)
        write(".claude/projects/p/s.jsonl", json + "\n")
        write(".zshenv", "export ONE_KEY=\(one)")
        let state = try Scanner(places).run([first, second])
        XCTAssertEqual(paths(state, first), [".zshenv", "Projects/a/.env"])
        XCTAssertEqual(paths(state, second), [".claude/projects/p/s.jsonl", "Projects/a/.env", "Projects/a/web.txt"])
        XCTAssertEqual(state.hits.first { $0.path.hasSuffix("jsonl") }?.kind, .agents)
        let saved = try String(contentsOfFile: places.scan, encoding: .utf8)
        XCTAssertFalse(saved.contains(one))
    }

    func testTheQuickScanSeesNewChangedMovedAndDeletedFiles() throws {
        write("Projects/a/keep.txt", one)
        write("Projects/a/gone.txt", one)
        write("Projects/a/later.txt", "nothing here yet")
        write("outside/moved/deep/x.txt", one)
        settle()
        _ = try Scanner(places).run([first])
        settle()
        unlink(home + "/Projects/a/gone.txt")
        write("Projects/a/later.txt", one)
        write("Projects/b/new.txt", one)
        XCTAssertEqual(rename(home + "/outside/moved", home + "/Projects/moved"), 0)
        let state = try Scanner(places).run([first])
        XCTAssertEqual(paths(state, first), ["Projects/a/keep.txt", "Projects/a/later.txt", "Projects/b/new.txt", "Projects/moved/deep/x.txt"])
        XCTAssertEqual(try Scanner(places).run([first], full: true).hits, state.hits)
        // A key added later is looked for in files that did not change.
        write("Projects/a/two.txt", two)
        settle()
        _ = try Scanner(places).run([first])
        settle()
        XCTAssertEqual(paths(try Scanner(places).run([first, second]), second), ["Projects/a/two.txt"])
    }

    func testRemovesLinesHidesTheRestAndLeavesWhatIsRisky() throws {
        let env = write("Projects/a/.env", "PORT=3000\nexport ONE_KEY=\"\(one)\" # mine\n# old: \(one)\nTWO_KEY='\(two)'\nLAST=1")
        chmod(env, 0o600)
        let log = write(".codex/sessions/s.jsonl", "{\"a\":\"\(one)\"}\n{\"b\":1}\n")
        let sql = write("Projects/a/data.db", "SQLite format 3\0" + one)
        let binary = write("Projects/a/tool", "\0\0" + one)
        let built = write("Projects/a/build/tool", "\0\0" + one)
        let remover = Remover(first, home: home)
        let plan = remover.plan([env, log, sql, binary, built, home + "/Projects/not-there"])
        XCTAssertEqual(plan.map(\.willChange), [true, true, false, false, true])
        XCTAssertEqual(read(env).contains(one), true, "planning changes nothing")
        let out = remover.apply(plan)
        XCTAssertEqual(out.changed.map(\.path), [env, log, built])
        XCTAssertEqual(out.left.map(\.path), [sql, binary])
        XCTAssertEqual(read(env), "PORT=3000\n# old: \(String(repeating: "*", count: one.count))\nTWO_KEY='\(two)'\nLAST=1")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: env)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(read(log), "{\"a\":\"\(String(repeating: "*", count: one.count))\"}\n{\"b\":1}\n")
    }

    func testAnAgentCanKeepWritingToAFileThatIsBeingCleaned() throws {
        let log = write(".claude/s.jsonl", "{\"a\":\"\(one)\"}\n")
        let agent = FileHandle(forWritingAtPath: log)!
        agent.seekToEndOfFile()
        let remover = Remover(first, home: home)
        _ = remover.apply(remover.plan([log]))
        agent.write(Data("{\"next\":2}\n".utf8))
        XCTAssertEqual(read(log), "{\"a\":\"\(String(repeating: "*", count: one.count))\"}\n{\"next\":2}\n")
    }

    func testNeverFollowsALink() throws {
        let real = write("outside/real.txt", one)
        symlink(real, home + "/Projects/link.txt")
        XCTAssertEqual(try Scanner(places).run([first]).hits, [])
        let out = Remover(first, home: home).apply([.init(path: home + "/Projects/link.txt", kind: .other, action: .edit(lines: 0, hidden: 1))])
        XCTAssertEqual(out.changed, [])
        XCTAssertEqual(read(real), one)
    }

    func testReportsAFileItMayNotChange() throws {
        let path = write("Projects/a/x.txt", one)
        chmod(path, 0o400)
        let remover = Remover(first, home: home)
        XCTAssertEqual(remover.apply(remover.plan([path])).left.map(\.path), [path])
        XCTAssertEqual(read(path), one)
    }

    func testFindsAKeyInGitHistoryAndOnTheServer() throws {
        write("Projects/app/x.txt", "a")
        let folder = home + "/Projects/app"
        sh("git init -q -b main . && git add . && git commit -qm start && git init -q --bare ../server.git && git remote add origin ../server.git", in: folder)
        write("Projects/app/x.txt", one)
        sh("git commit -qam add && git push -q origin main", in: folder)
        write("Projects/app/x.txt", "b")
        sh("git commit -qam 'take out' && git commit -q --allow-empty -m 'the key is \(one)'", in: folder)
        let found = try History.search(folder, [first, second])
        // Adding it, taking it out, and the message. Only the first was pushed. All were made in
        // the same second, so git may list them in any order.
        XCTAssertEqual(found.map(\.remotes).sorted { $0.count < $1.count }, [[], [], ["origin/main"]])
        XCTAssertEqual(Set(found.map(\.key)), [first.id])
    }
}

final class LogTests: TemporaryHome {
    func testKeepsEveryEventWhenManyWriteAtOnce() {
        let log = Log(places)
        DispatchQueue.concurrentPerform(iterations: 200) { n in try? log.add(Event("used", keys: ["K\(n)"], caller: Caller(agent: "a", session: nil))) }
        XCTAssertEqual(Set(log.read().flatMap(\.keys)).count, 200)
    }

    func testARequestIsKeptOnce() throws {
        let list = Requests(places)
        for _ in 0..<3 { try list.add(kind: "access", key: "K", folder: "/a", reason: "r", caller: Caller(agent: "a", session: nil)) }
        XCTAssertEqual(list.read().count, 1)
    }
}
