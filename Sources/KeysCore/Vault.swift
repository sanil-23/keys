import Foundation
import LocalAuthentication
import Security

/// Where the keys and their access rules are kept, as one piece.
///
/// Values and rules are stored together on purpose. A program that cannot read the values cannot
/// write new rules next to them either: it could only replace the whole piece and lose the values.
public protocol KeyStore {
    func load() throws -> VaultData
    func save(_ data: VaultData) throws
}

/// One item in the login Keychain. macOS lets only the program that made it read it without asking.
public struct KeychainStore: KeyStore {
    let service: String
    public init(service: String = "com.sanil.keys.vault") { self.service = service }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "vault"]
    }

    public func load() throws -> VaultData {
        var q = query
        q[kSecReturnData] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return VaultData() }
        guard status == errSecSuccess, let data = out as? Data else { throw Self.error("read", status) }
        do { return try jsonDecoder.decode(VaultData.self, from: data) } catch {
            throw KeysError("The vault in the Keychain is damaged, so nothing was changed. Restore the item “\(service)” from a backup.")
        }
    }

    public func save(_ data: VaultData) throws {
        let blob = try jsonEncoder.encode(data)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: blob] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData] = blob
            q[kSecAttrLabel] = "Keys vault"
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.error("write", status) }
    }

    public func erase() { SecItemDelete(query as CFDictionary) }

    static func error(_ what: String, _ status: OSStatus) -> KeysError {
        let why = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return KeysError("Cannot \(what) the vault in the Keychain: \(why)")
    }
}

/// Asks the person at the Mac. An agent cannot answer.
public protocol Approver {
    func approve(_ reason: String) throws
}

public struct TouchID: Approver {
    public init() {}
    public func approve(_ reason: String) throws {
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            throw KeysError("This needs your Touch ID or password, which is not available here: \(problem?.localizedDescription ?? "unknown reason")")
        }
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        var ok = false
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
            ok = success
            failure = error
            done.signal()
        }
        done.wait()
        guard ok else { throw KeysError("Not approved, so nothing was changed. (\(failure?.localizedDescription ?? "cancelled"))") }
    }
}

public final class Vault {
    let store: KeyStore
    let approver: Approver
    let places: Places

    public init(store: KeyStore, approver: Approver, places: Places) {
        self.store = store
        self.approver = approver
        self.places = places
    }

    public func read() throws -> VaultData { try store.load() }

    public func key(named name: String) throws -> Key {
        let keys = try read().keys
        if let key = keys.first(where: { $0.name == name }) { return key }
        let near = keys.filter { $0.variable == name || $0.name.lowercased().contains(name.lowercased()) }.map(\.name)
        throw KeysError("There is no key named “\(name)”." + (near.isEmpty ? "" : " Did you mean \(near.joined(separator: ", "))?"))
    }

    /// Changes the vault once the person has approved. The change is tried first, so that nobody
    /// is asked to approve something that cannot work, and made again on what is stored by then.
    public func change(_ reason: String, _ body: (inout VaultData) throws -> Void) throws {
        var trial = try read()
        try body(&trial)
        try approver.approve(reason)
        try write(body)
    }

    /// For a change that was already approved as part of a larger step.
    func write(_ body: (inout VaultData) throws -> Void) throws {
        try places.prepare()
        try withFileLock(places.support + "/vault.lock") {
            var data = try store.load()
            if data.fingerprintKey == nil {
                data.fingerprintKey = VaultData.generateFingerprintKey()
            }
            try body(&data)
            try store.save(data)
        }
    }

    public func approve(_ reason: String) throws { try approver.approve(reason) }

    // MARK: What can be changed

    public static func check(value: String) throws {
        guard value.utf8.count >= 8 else {
            throw KeysError("That value is shorter than 8 characters. It would match ordinary text when looking for copies, so it cannot be tracked.")
        }
        guard !value.utf8.contains(0) else { throw KeysError("A value cannot contain a zero byte.") }
        guard Set(value.utf8).count >= 4 else { throw KeysError("That value is too simple to be a key: it has fewer than 4 different characters.") }
    }

    public static func check(variable: String) throws {
        guard variable.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else {
            throw KeysError("“\(variable)” cannot be the name of an environment variable. Use letters, digits and _.")
        }
        let risky: Set = ["PATH", "HOME", "SHELL", "USER", "TMPDIR", "NODE_OPTIONS", "BASH_ENV", "ENV", "ZDOTDIR"]
        guard !risky.contains(variable), !variable.hasPrefix("DYLD_"), !variable.hasPrefix("LD_") else {
            throw KeysError("“\(variable)” changes how programs start, so it cannot hold a key.")
        }
    }

    /// Adds a key, or merges its folders (and any variable aliases) if the same value is already stored. Returns the name used.
    @discardableResult
    public static func add(_ key: Key, to data: inout VaultData) throws -> String {
        try check(value: key.value)
        try check(variable: key.variable)
        if let i = data.keys.firstIndex(where: { $0.value == key.value }) {
            for grant in key.grants {
                if !data.keys[i].grants.contains(grant) {
                    data.keys[i].grants.append(grant)
                }
                let grantVar = key.variable(for: grant)
                if grantVar != data.keys[i].variable {
                    var map = data.keys[i].aliases ?? [:]
                    map[grant] = grantVar
                    data.keys[i].aliases = map
                }
            }
            if let incomingAliases = key.aliases {
                for (grant, v) in incomingAliases where v != data.keys[i].variable {
                    var map = data.keys[i].aliases ?? [:]
                    map[grant] = v
                    data.keys[i].aliases = map
                }
            }
            if data.keys[i].note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !key.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                data.keys[i].note = key.note
            }
            return data.keys[i].name
        }
        guard !data.keys.contains(where: { $0.name == key.name }) else {
            throw KeysError("There is already a different key named “\(key.name)”. Choose another name with --name.")
        }
        data.keys.append(key)
        return key.name
    }

    /// A free name: `LANGFUSE_SECRET_KEY`, or `LANGFUSE_SECRET_KEY@my-app` if that is taken.
    public static func freeName(_ variable: String, folder: String, in data: VaultData) -> String {
        let used = Set(data.keys.map(\.name))
        if !used.contains(variable) { return variable }
        let base = variable + "@" + ((folder as NSString).lastPathComponent)
        if !used.contains(base) { return base }
        return (2...).lazy.map { "\(base)-\($0)" }.first { !used.contains($0) }!
    }
}
