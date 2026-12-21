import Foundation
import KeysCore

func makeService() -> Service {
    #if DEBUG
    // For tests only: a throwaway home folder and answers without a person. A release build does
    // not contain this, so nobody can use it to get around Touch ID.
    if let home = ProcessInfo.processInfo.environment["KEYS_TEST_HOME"] {
        return Service(places: Places(home: home, support: home + "/support"), store: TestStore(path: home + "/vault.json"), approver: TestAnswer())
    }
    #endif
    return Service(places: .standard, store: KeychainStore(), approver: TouchID())
}

#if DEBUG
struct TestStore: KeyStore {
    let path: String
    func load() throws -> VaultData {
        try FileManager.default.contents(atPath: path).map { try JSONDecoder().decode(VaultData.self, from: $0) } ?? VaultData()
    }
    func save(_ data: VaultData) throws { try JSONEncoder().encode(data).write(to: URL(fileURLWithPath: path)) }
}

struct TestAnswer: Approver {
    func approve(_ reason: String) throws {
        FileHandle.standardError.write(Data("[test] asked to approve: \(reason)\n".utf8))
        if ProcessInfo.processInfo.environment["KEYS_TEST_APPROVE"] != "yes" { throw KeysError("Not approved, so nothing was changed.") }
    }
}
#endif

// One program does everything, so the Keychain has to trust only one. Opened as an app it shows its
// window. Started as `keys`, or with a command, it is the command line tool.
let arguments = Array(CommandLine.arguments.dropFirst())
let asCommand = (CommandLine.arguments[0] as NSString).lastPathComponent == "keys"
if asCommand || (arguments.first.map { !$0.hasPrefix("-") } ?? false) || arguments == ["--help"] {
    exit(CommandTool(makeService()).run(arguments))
} else {
    KeysApp.main()
}
