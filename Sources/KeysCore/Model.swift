import CryptoKit
import Foundation

/// One key. Its value never appears in `description`, so it cannot be printed by accident.
public struct Key: Codable, Identifiable, Equatable, CustomStringConvertible {
    public var id: UUID
    /// A name that no other key has. Often the same as `variable`.
    public var name: String
    /// The environment variable that programs read.
    public var variable: String
    public var value: String
    public var note: String
    public var added: Date
    public var valueChanged: Date
    /// Folders that may use this key. See `Access` for what a folder covers.
    public var grants: [String]
    /// Optional per-folder environment variable overrides when repos share one key value under different variable names.
    public var aliases: [String: String]?

    public init(name: String, variable: String, value: String, note: String = "", grants: [String] = [], aliases: [String: String]? = nil) {
        id = UUID()
        self.name = name
        self.variable = variable
        self.value = value
        self.note = note
        added = Date()
        valueChanged = added
        self.grants = grants
        self.aliases = aliases?.isEmpty == true ? nil : aliases
    }

    public func variable(for grant: String) -> String {
        aliases?[grant] ?? variable
    }

    public var description: String { "Key(\(name))" }
}

public struct RunPolicy: Codable, Equatable {
    /// Allow shell wrappers (`sh -c`, `bash -c`, `zsh -c`, etc.) in `keys run` / `keys_run`.
    public var allowShell: Bool
    /// Block direct environment-dumping commands (`env`, `printenv`).
    public var blockEnvDumpers: Bool
    /// Optional per-project allowed program names/paths (key = project root). Empty means any non-blocked command is allowed.
    public var allowedCommands: [String: [String]]

    public init(allowShell: Bool = true, blockEnvDumpers: Bool = true, allowedCommands: [String: [String]] = [:]) {
        self.allowShell = allowShell
        self.blockEnvDumpers = blockEnvDumpers
        self.allowedCommands = allowedCommands
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allowShell = try c.decodeIfPresent(Bool.self, forKey: .allowShell) ?? true
        blockEnvDumpers = try c.decodeIfPresent(Bool.self, forKey: .blockEnvDumpers) ?? true
        allowedCommands = try c.decodeIfPresent([String: [String]].self, forKey: .allowedCommands) ?? [:]
    }
}

public struct VaultData: Codable, Equatable {
    public var version = 1
    /// Vault-local secret for keyed HMAC-SHA256 value fingerprints (stored only inside Keychain).
    public var fingerprintKey: Data?
    /// Touch ID–protected execution rules for `keys run` / `keys_run`.
    public var runPolicy: RunPolicy
    public var keys: [Key] = []

    public init(version: Int = 1, fingerprintKey: Data? = nil, runPolicy: RunPolicy = RunPolicy(), keys: [Key] = []) {
        self.version = version
        self.fingerprintKey = fingerprintKey
        self.runPolicy = runPolicy
        self.keys = keys
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        fingerprintKey = try c.decodeIfPresent(Data.self, forKey: .fingerprintKey)
        runPolicy = try c.decodeIfPresent(RunPolicy.self, forKey: .runPolicy) ?? RunPolicy()
        keys = try c.decodeIfPresent([Key].self, forKey: .keys) ?? []
    }

    public static func generateFingerprintKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// Safe non-reversible 12-hex fingerprint (`fp:...`) for identifying identical key values without exposing secrets.
    public func fingerprint(for value: String) -> String {
        let bytes: [UInt8]
        if let fingerprintKey, !fingerprintKey.isEmpty {
            let mac = HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: fingerprintKey))
            bytes = Array(mac.prefix(6))
        } else {
            let digest = SHA256.hash(data: Data(value.utf8))
            bytes = Array(digest.prefix(6))
        }
        return "fp:" + bytes.map { String(format: "%02x", $0) }.joined()
    }

    public func fingerprint(for key: Key) -> String {
        fingerprint(for: key.value)
    }
}

public struct KeysError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Where the app keeps its files. None of them ever holds a key's value.
public struct Places {
    public let home: String
    public let support: String

    public init(home: String, support: String) {
        self.home = home
        self.support = support
    }

    public static var standard: Places {
        // The account's real home folder, whatever HOME says, so that nobody can move the log away.
        let home = getpwuid(getuid()).flatMap { String(validatingUTF8: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return Places(home: home, support: home + "/Library/Application Support/Keys")
    }

    public var log: String { support + "/activity.jsonl" }
    public var scan: String { support + "/scan.json" }
    public var requests: String { support + "/requests.json" }
    public var config: String { support + "/config.json" }

    public func prepare() throws {
        try FileManager.default.createDirectory(
            atPath: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// `~/Projects/x` instead of the full path.
    public func short(_ path: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    public func full(_ path: String) -> String {
        path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst(1) : path
    }
}

/// Holds an exclusive lock on a file while `body` runs, across processes.
public func withFileLock<T>(_ path: String, wait: Bool = true, _ body: () throws -> T) throws -> T {
    let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw KeysError("Cannot open the lock file \(path): \(String(cString: strerror(errno)))") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | (wait ? 0 : LOCK_NB)) == 0 else { throw KeysError("Another copy of keys is busy with this.") }
    return try body()
}

func writePrivate(_ data: Data, to path: String) throws {
    let temporary = path + ".\(UUID().uuidString).tmp"
    let fd = open(temporary, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw KeysError("Cannot write \(path): \(String(cString: strerror(errno)))") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
    } catch {
        unlink(temporary)
        throw error
    }
    guard rename(temporary, path) == 0 else {
        unlink(temporary)
        throw KeysError("Cannot replace \(path): \(String(cString: strerror(errno)))")
    }
}

let jsonEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return e
}()

let jsonDecoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
}()
