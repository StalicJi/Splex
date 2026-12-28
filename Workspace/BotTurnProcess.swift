import Darwin
import Foundation

enum BotProcessFailure: LocalizedError {
    case system(Int32)
    case stopped

    var errorDescription: String? {
        switch self {
        case .system(let code): "\(String(cString: strerror(code)))"
        case .stopped: "已停止。"
        }
    }

    static func check(_ code: Int32) throws {
        if code != 0 { throw Self.system(code) }
    }
}

final class BotPipe {
    private(set) var reader: Int32
    private(set) var writer: Int32

    init() throws {
        var fds: [Int32] = [-1, -1]
        let opened: Int32
        if #available(macOS 27.0, *) {
            opened = pipe2(&fds, O_CLOEXEC)
        } else {
            // 舊系統的同時啟動由 spawn 的 CLOEXEC_DEFAULT 限制子程序能繼承的 fd。
            opened = pipe(&fds)
        }
        guard opened == 0 else { throw BotProcessFailure.system(errno) }
        do {
            for index in fds.indices {
                let fd = fds[index]
                if fd <= 3 {
                    // 0～3 是子程序的目的 fd，來源不能被前面的 dup2 蓋掉。
                    let moved = fcntl(fd, F_DUPFD_CLOEXEC, 4)
                    guard moved >= 0 else { throw BotProcessFailure.system(errno) }
                    close(fd)
                    fds[index] = moved
                } else {
                    guard fcntl(fd, F_SETFD, FD_CLOEXEC) != -1 else { throw BotProcessFailure.system(errno) }
                }
            }
        } catch {
            fds.forEach { close($0) }
            throw error
        }
        (reader, writer) = (fds[0], fds[1])
    }

    func closeReader() {
        if reader >= 0 { close(reader); reader = -1 }
    }

    func closeWriter() {
        if writer >= 0 { close(writer); writer = -1 }
    }

    deinit {
        closeReader()
        closeWriter()
    }
}

struct BotProcessIO {
    struct Child: Sendable {
        let input: Int32
        let output: Int32
        let error: Int32
        let lifeline: Int32
    }

    let input: BotPipe
    let output: BotPipe
    let error: BotPipe
    let lifeline: BotPipe

    init() throws {
        input = try BotPipe()
        output = try BotPipe()
        error = try BotPipe()
        lifeline = try BotPipe()
        for fd in [input.writer, output.reader, error.reader] {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw BotProcessFailure.system(errno) }
        }
        guard fcntl(input.writer, F_SETNOSIGPIPE, 1) != -1 else { throw BotProcessFailure.system(errno) }
    }

    var child: Child {
        Child(input: input.reader, output: output.writer, error: error.writer, lifeline: lifeline.reader)
    }

    func closeChildEnds() {
        input.closeReader()
        output.closeWriter()
        error.closeWriter()
        lifeline.closeReader()
    }
}

enum BotTurnProcess {
    // 監看的 shell 繼承忽略 TERM，App 在寬限期內死亡仍能觸發 EOF。主程序 exec
    // 前恢復 TERM 並關掉讀端。env 移除 shell 自行加入的 PWD 與 SHLVL。
    private static let wrapper = #"""
    trap '' TERM
    (read -r _ <&3; kill -KILL 0) >/dev/null 2>&1 &
    trap - TERM
    exec /usr/bin/env -u PWD -u SHLVL "$@" 3<&-
    """#

    static func spawn(
        arguments: [String], environment: [String: String], directory: URL, io: BotProcessIO.Child
    ) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        try BotProcessFailure.check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
        try BotProcessFailure.check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        var signals = sigset_t()
        sigfillset(&signals)
        try BotProcessFailure.check(posix_spawnattr_setsigdefault(&attributes, &signals))
        sigemptyset(&signals)
        try BotProcessFailure.check(posix_spawnattr_setsigmask(&attributes, &signals))

        var actions: posix_spawn_file_actions_t?
        try BotProcessFailure.check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (source, target) in [(io.input, STDIN_FILENO), (io.output, STDOUT_FILENO),
                                 (io.error, STDERR_FILENO), (io.lifeline, 3)] {
            try BotProcessFailure.check(posix_spawn_file_actions_adddup2(&actions, source, target))
        }
        try BotProcessFailure.check(posix_spawn_file_actions_addchdir_np(&actions, directory.path))

        let shell = "/bin/sh"
        let argv = ([shell, "-c", wrapper, "sh"] + arguments).map { strdup($0) }
        let envp = environment.map { strdup("\($0.key)=\($0.value)") }
        defer { (argv + envp).forEach { free($0) } }
        guard !argv.contains(nil), !envp.contains(nil) else { throw BotProcessFailure.system(ENOMEM) }

        var child: pid_t = 0
        try BotProcessFailure.check(posix_spawn(&child, shell, &actions, &attributes, argv + [nil], envp + [nil]))
        return child
    }

    static func hasExited(_ child: pid_t) -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT | WNOHANG) == 0 && info.si_pid == child
    }

    static func reap(_ child: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(child, &status, 0) == -1 {
            guard errno == EINTR else { return -1 }
        }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }
}
