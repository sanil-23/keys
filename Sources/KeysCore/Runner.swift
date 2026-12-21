import Foundation

/// Runs one program with a project's keys in its environment.
public enum Runner {
    public struct Output { public var code: Int32; public var out: Data; public var err: Data; public var cut = false; public var timedOut = false }

    /// The environment for the program: the project's keys, and none of the vault's other values,
    /// even if this shell was started with them.
    static func environment(_ base: [String: String], give: [Key], all: [Key], variables: [UUID: String] = [:]) -> [String: String] {
        let values = Set(all.map(\.value))
        var env = base.filter { !values.contains($0.value) }
        for key in give { env[variables[key.id] ?? key.variable] = key.value }
        return env
    }

    static func find(_ program: String, path: String, folder: String) throws -> String {
        func good(_ p: String) -> Bool {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: p, isDirectory: &isFolder) && !isFolder.boolValue && access(p, X_OK) == 0
        }
        if program.contains("/") {
            let full = program.hasPrefix("/") ? program : folder + "/" + program
            if good(full) { return full }
        } else {
            for part in path.split(separator: ":") where good(part + "/" + program) { return part + "/" + program }
        }
        throw KeysError("Cannot find a program called “\(program)”.")
    }

    private static func withStrings<T>(_ list: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> T) -> T {
        var pointers: [UnsafeMutablePointer<CChar>?] = list.map { strdup($0) } + [nil]
        defer { pointers.forEach { free($0) } }
        return body(&pointers)
    }

    private static func code(_ status: Int32) -> Int32 { status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f) }

    private static func pipePair() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw KeysError("Cannot make a pipe: \(String(cString: strerror(errno)))") }
        fds.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        return (fds[0], fds[1])
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { p in
            var at = 0
            while at < p.count {
                let n = write(fd, p.baseAddress! + at, p.count - at)
                if n < 0 { if errno == EINTR { continue }; return false }
                at += n
            }
            return true
        }
    }

    private static func read(_ fd: Int32) -> Data? {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            return n > 0 ? Data(buffer[..<n]) : nil
        }
    }

    /// For the command line. In a terminal the program takes our place, so it behaves as it always
    /// does. Where output goes anywhere else, such as to an agent, values in it are hidden.
    public static func inPlace(_ command: [String], env: [String: String], folder: String, hide: [Key]) throws -> Int32 {
        let program = try find(command[0], path: env["PATH"] ?? "/usr/bin:/bin", folder: folder)
        let list = env.map { "\($0)=\($1)" }
        let piped = [STDOUT_FILENO, STDERR_FILENO].filter { isatty($0) == 0 }
        if piped.isEmpty {
            let failure = withStrings(command) { a in withStrings(list) { e in execve(program, a, e) == -1 ? errno : 0 } }
            throw KeysError("Cannot start \(program): \(String(cString: strerror(failure)))")
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        var pipes: [(Int32, read: Int32, write: Int32)] = []
        for fd in piped {
            let p = try pipePair()
            pipes.append((fd, p.read, p.write))
            posix_spawn_file_actions_adddup2(&actions, p.write, fd)
        }
        // The terminal sends Ctrl-C to both of us. Let the program decide what it means.
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for s in [SIGINT, SIGQUIT, SIGTERM, SIGHUP] { sigaddset(&defaults, s); signal(s, SIG_IGN) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
        var pid: pid_t = 0
        let failure = withStrings(command) { a in withStrings(list) { e in posix_spawn(&pid, program, &actions, &attributes, a, e) } }
        pipes.forEach { close($0.write) }
        guard failure == 0 else { throw KeysError("Cannot start \(program): \(String(cString: strerror(failure)))") }
        let forward = [SIGTERM, SIGHUP].map { s in
            let source = DispatchSource.makeSignalSource(signal: s, queue: .global())
            source.setEventHandler { kill(pid, s) }
            source.resume()
            return source
        }
        let group = DispatchGroup()
        for p in pipes {
            DispatchQueue.global().async(group: group) {
                let masker = Masker(hide)
                while let data = read(p.read) { if !writeAll(p.0, masker.pass(data)) { break } }
                _ = writeAll(p.0, masker.pass(Data(), last: true))
                close(p.read)
            }
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        group.wait()
        withExtendedLifetime(forward) {}
        return code(status)
    }

    /// For the agent connection: collects the output, hides values, and stops after a time.
    public static func collect(_ command: [String], env: [String: String], folder: String, hide: [Key], seconds: Double,
                               limit: Int = 200_000, started: (pid_t) -> Void = { _ in }) throws -> Output {
        let program = try find(command[0], path: env["PATH"] ?? "/usr/bin:/bin", folder: folder)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        let out = try pipePair(), err = try pipePair()
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out.write, 1)
        posix_spawn_file_actions_adddup2(&actions, err.write, 2)
        posix_spawn_file_actions_addchdir_np(&actions, folder)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGPIPE)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        // Its own group, so that everything it starts can be stopped with it.
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
        var pid: pid_t = 0
        let failure = withStrings(command) { a in withStrings(env.map { "\($0)=\($1)" }) { e in posix_spawn(&pid, program, &actions, &attributes, a, e) } }
        close(out.write)
        close(err.write)
        guard failure == 0 else { close(out.read); close(err.read); throw KeysError("Cannot start \(program): \(String(cString: strerror(failure)))") }
        started(pid)

        final class Box { var data = Data(), cut = false; let lock = NSLock() }
        let boxes = [Box(), Box()]
        let group = DispatchGroup()
        for (fd, box) in zip([out.read, err.read], boxes) {
            DispatchQueue.global().async(group: group) {
                let masker = Masker(hide)
                func keep(_ d: Data) {
                    box.lock.withLock {
                        let room = limit - box.data.count
                        box.data += d.prefix(room)
                        if d.count > room { box.cut = true }
                    }
                }
                while let data = read(fd) { keep(masker.pass(data)) }
                keep(masker.pass(Data(), last: true))
                close(fd)
            }
        }
        let gone = DispatchSemaphore(value: 0)
        var status: Int32 = 0
        DispatchQueue.global().async {
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            gone.signal()
        }
        var late = false
        if gone.wait(timeout: .now() + seconds) == .timedOut {
            late = true
            kill(-pid, SIGTERM)
            if gone.wait(timeout: .now() + 3) == .timedOut { kill(-pid, SIGKILL); gone.wait() }
        }
        // Something left running in the background may keep the output open. Do not wait for it.
        _ = group.wait(timeout: .now() + 1)
        let parts = boxes.map { box in box.lock.withLock { (box.data, box.cut) } }
        return Output(code: code(status), out: parts[0].0, err: parts[1].0, cut: parts[0].1 || parts[1].1, timedOut: late)
    }
}
