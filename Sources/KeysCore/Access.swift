import Foundation

public func canonical(_ path: String) -> String {
    let url = URL(fileURLWithPath: path).standardizedFileURL
    if let real = try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath { return real }
    return url.path
}

/// The project that a folder belongs to: its git repository, shared by all worktrees of it, or the
/// folder itself outside of git.
public struct Project: Equatable {
    public let folder: String
    /// The top of the checkout that `folder` is in.
    public let checkout: String
    /// The top of the main checkout. The same as `checkout` unless this is a worktree.
    public let root: String
    public let isGit: Bool

    public var isWorktree: Bool { checkout != root }

    /// Reads git's own files and runs nothing, so a repository cannot make it run a program.
    public static func of(_ path: String) -> Project {
        let folder = canonical(path)
        var at = folder
        while true {
            let dot = at + "/.git"
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: dot, isDirectory: &isFolder) {
                if isFolder.boolValue { return Project(folder: folder, checkout: at, root: at, isGit: true) }
                return Project(folder: folder, checkout: at, root: mainCheckout(dot, from: at) ?? at, isGit: true)
            }
            if at == "/" { break }
            at = (at as NSString).deletingLastPathComponent
        }
        return Project(folder: folder, checkout: folder, root: folder, isGit: false)
    }

    private static func mainCheckout(_ dotGit: String, from checkout: String) -> String? {
        guard let line = try? String(contentsOfFile: dotGit, encoding: .utf8), line.hasPrefix("gitdir:") else { return nil }
        func resolve(_ p: String, _ base: String) -> String {
            let t = p.trimmingCharacters(in: .whitespacesAndNewlines)
            return canonical(t.hasPrefix("/") ? t : base + "/" + t)
        }
        let gitdir = resolve(String(line.dropFirst(7)), checkout)
        // Only a worktree has this file. A submodule does not, and is a project of its own.
        guard let common = try? String(contentsOfFile: gitdir + "/commondir", encoding: .utf8) else { return nil }
        let shared = resolve(common, gitdir)
        // The repository must know this worktree too, so a made-up .git file cannot claim a project.
        guard let back = try? String(contentsOfFile: gitdir + "/gitdir", encoding: .utf8),
              resolve(back, gitdir) == canonical(dotGit) else { return nil }
        return (shared as NSString).lastPathComponent == ".git" ? (shared as NSString).deletingLastPathComponent : shared
    }

    /// Folders whose rules apply here, the closest first.
    ///
    /// Rules made for this very worktree come before those of the main checkout. A rule never
    /// reaches into another repository that merely lies inside its folder.
    public var ruleFolders: [String] {
        var out: [String] = []
        var at = folder
        while true {
            out.append(at)
            if at == "/" || (isGit && at == checkout) { break }
            at = (at as NSString).deletingLastPathComponent
        }
        if isWorktree { out += out.map { root + $0.dropFirst(checkout.count) } }
        return out
    }
}

public struct Access {
    /// The keys that a program gets here, one for each variable.
    public var keys: [Key] = []
    /// Per-key environment variable name for this project (supports shared keys with per-repo variable aliases).
    public var variables: [UUID: String] = [:]
    /// Variables for which several keys are equally close, so that a person has to choose.
    public var unclear: [String: [String]] = [:]

    public func variable(for key: Key) -> String {
        variables[key.id] ?? key.variable
    }

    public init(_ data: VaultData, project: Project, use: [String] = []) throws {
        let rank = Dictionary(project.ruleFolders.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        var best: [String: [(rank: Int, key: Key)]] = [:]
        for key in data.keys {
            let matches = key.grants.compactMap { grant in rank[grant].map { (rank: $0, grant: grant) } }
            guard let closestGrant = matches.min(by: { $0.rank < $1.rank }) else { continue }
            let effectiveVar = key.variable(for: closestGrant.grant)
            best[effectiveVar, default: []].append((closestGrant.rank, key))
        }
        for name in use {
            guard let entry = best.first(where: { $0.value.contains { $0.key.name == name } }),
                  let pick = entry.value.first(where: { $0.key.name == name }) else {
                throw KeysError("“\(name)” is not allowed in \(project.root).")
            }
            best[entry.key] = [pick]
        }
        for (variable, list) in best {
            let minRank = list.map(\.rank).min()
            let closest = list.filter { $0.rank == minRank }
            if closest.count == 1 {
                let picked = closest[0].key
                keys.append(picked)
                variables[picked.id] = variable
            } else {
                unclear[variable] = closest.map(\.key.name).sorted()
            }
        }
        keys.sort { (variables[$0.id] ?? $0.variable) < (variables[$1.id] ?? $1.variable) }
    }
}
