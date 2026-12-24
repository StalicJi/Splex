import Darwin
import Foundation
import os

/// 初始化使用獨立程序群組，登入 shell 退出後仍能停止握著輸出 pipe 的背景程序。
struct WorktreeSetupProcess {
    private static let stderrCapacity = 64 * 1024

    let shell: String
    let command: String
    let environment: [String: String]
    let directory: String
    let timeout: TimeInterval

    func run() async throws -> ProcessResult {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try runBlocking(cancelled: cancelled) })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private func runBlocking(cancelled: OSAllocatedUnfairLock<Bool>) throws -> ProcessResult {
        let output = try OutputPipe()
        let error = try OutputPipe(captureCapacity: Self.stderrCapacity)
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        let child = try spawn(stdout: output.writer, stderr: error.writer)
        output.closeWriter()
        error.closeWriter()
        return try supervise(child, pipes: [output, error], cancelled: cancelled)
    }

    private func spawn(stdout: Int32, stderr: Int32) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        try Self.check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }

        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
        try Self.check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        var defaults = sigset_t()
        sigfillset(&defaults)
        try Self.check(posix_spawnattr_setsigdefault(&attributes, &defaults))
        var mask = sigset_t()
        sigemptyset(&mask)
        try Self.check(posix_spawnattr_setsigmask(&attributes, &mask))

        var actions: posix_spawn_file_actions_t?
        try Self.check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try Self.check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try Self.check(posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO))
        try Self.check(posix_spawn_file_actions_adddup2(&actions, stderr, STDERR_FILENO))
        try Self.check(posix_spawn_file_actions_addchdir_np(&actions, directory))

        let arguments = [shell, "-lc", command].map { strdup($0) }
        let variables = environment.map { strdup("\($0.key)=\($0.value)") }
        defer { (arguments + variables).forEach { free($0) } }
        guard !arguments.contains(nil), !variables.contains(nil) else {
            throw ProcessRunnerError.launchFailed(String(cString: strerror(ENOMEM)))
        }

        var child: pid_t = 0
        try Self.check(posix_spawn(&child, shell, &actions, &attributes, arguments + [nil], variables + [nil]))
        return child
    }

    private func supervise(
        _ child: pid_t, pipes: [OutputPipe], cancelled: OSAllocatedUnfairLock<Bool>
    ) throws -> ProcessResult {
        let timeoutAt = DispatchTime.now() + timeout
        let group = ProcessGroupSignals.system
        var descriptors = pipes.map { pollfd(fd: $0.reader, events: Int16(POLLIN), revents: 0) }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var exited = false
        var shutdown: Shutdown?

        // WNOWAIT 保留主程序的 PID，送完群組訊號後才回收，避免誤用已回收的程序群組 ID。
        while true {
            let now = DispatchTime.now()
            if !exited { exited = try Self.hasExited(child) }
            let outputsClosed = descriptors.allSatisfy { $0.fd < 0 }
            let hasLiveMembers = !exited || group.hasLiveMembers(child)
            if shutdown == nil {
                let reason: Shutdown.Reason?
                if cancelled.withLock({ $0 }) {
                    reason = .cancelled
                } else if exited {
                    reason = .completed
                } else if now >= timeoutAt {
                    reason = .timedOut
                } else {
                    reason = nil
                }
                if let reason {
                    group.send(child, SIGTERM)
                    shutdown = Shutdown(reason: reason, startedAt: now)
                }
            }
            if let cleanup = shutdown {
                if exited && !hasLiveMembers && outputsClosed { break }
                if hasLiveMembers && now >= cleanup.nextKillAt {
                    group.send(child, SIGKILL)
                    shutdown?.nextKillAt = now + .milliseconds(50)
                }
                // 即使有程序脫離群組還握著 pipe，收尾也有期限。
                if now >= cleanup.finishAt { break }
            }

            // 每輪都檢查取消、程序狀態與期限，輸出持續湧入時也能準時收尾。
            _ = poll(&descriptors, nfds_t(descriptors.count), 50)
            for index in descriptors.indices where descriptors[index].revents != 0 {
                if !pipes[index].read(into: &buffer) { descriptors[index].fd = -1 }
            }
        }

        let exitCode: Int32
        if exited {
            exitCode = Self.reap(child)
        } else {
            // 不可中斷的 I/O 可能延後 SIGKILL 生效，讓回滾先繼續。
            DispatchQueue.global(qos: .utility).async { _ = Self.reap(child) }
            exitCode = SIGKILL
        }
        if shutdown?.reason == .timedOut { throw ProcessRunnerError.timedOut }
        if cancelled.withLock({ $0 }) { throw CancellationError() }
        return ProcessResult(exitCode: exitCode, standardOutput: pipes[0].text, standardError: pipes[1].text)
    }

    private static func hasExited(_ child: pid_t) throws -> Bool {
        var info = siginfo_t()
        if waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT | WNOHANG) == 0 { return info.si_pid == child }
        if errno == EINTR { return false }
        throw ProcessRunnerError.launchFailed(String(cString: strerror(errno)))
    }

    private static func reap(_ child: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(child, &status, 0) == -1 {
            guard errno == EINTR else { return -1 }
        }
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : signal
    }

    private static func check(_ error: Int32) throws {
        if error != 0 { throw ProcessRunnerError.launchFailed(String(cString: strerror(error))) }
    }

    private struct Shutdown {
        enum Reason { case completed, timedOut, cancelled }

        let reason: Reason
        let finishAt: DispatchTime
        var nextKillAt: DispatchTime

        init(reason: Reason, startedAt: DispatchTime) {
            self.reason = reason
            nextKillAt = startedAt + .milliseconds(300)
            finishAt = nextKillAt + .milliseconds(500)
        }
    }

    private final class OutputPipe {
        let reader: Int32
        private(set) var writer: Int32
        private var tail: OutputTail?

        init(captureCapacity: Int? = nil) throws {
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { throw ProcessRunnerError.launchFailed(String(cString: strerror(errno))) }
            guard fcntl(fds[0], F_SETFD, FD_CLOEXEC) != -1, fcntl(fds[1], F_SETFD, FD_CLOEXEC) != -1,
                  fcntl(fds[0], F_SETFL, O_NONBLOCK) != -1 else {
                let error = errno
                for fd in fds { close(fd) }
                throw ProcessRunnerError.launchFailed(String(cString: strerror(error)))
            }
            reader = fds[0]
            writer = fds[1]
            tail = captureCapacity.map(OutputTail.init(capacity:))
        }

        deinit {
            closeWriter()
            close(reader)
        }

        func closeWriter() {
            if writer >= 0 { close(writer) }
            writer = -1
        }

        func read(into buffer: inout [UInt8]) -> Bool {
            let count = Darwin.read(reader, &buffer, buffer.count)
            if count > 0 {
                tail?.append(buffer[..<count])
                return true
            }
            return count < 0 && (errno == EAGAIN || errno == EINTR)
        }

        var text: String { tail?.text ?? "" }
    }

    /// 用固定大小的環形緩衝保留 stderr 尾段。stdout 只排空 pipe。
    private struct OutputTail {
        private var bytes: [UInt8]
        private var offset = 0
        private var filled = false

        init(capacity: Int) {
            bytes = [UInt8](repeating: 0, count: capacity)
        }

        mutating func append(_ chunk: ArraySlice<UInt8>) {
            let tail = chunk.suffix(bytes.count)
            let firstCount = min(tail.count, bytes.count - offset)
            bytes.replaceSubrange(offset..<(offset + firstCount), with: tail.prefix(firstCount))
            let remaining = tail.dropFirst(firstCount)
            bytes.replaceSubrange(..<remaining.count, with: remaining)
            offset += tail.count
            if offset >= bytes.count {
                offset -= bytes.count
                filled = true
            }
        }

        var text: String {
            if !filled { return String(decoding: bytes[..<offset], as: UTF8.self) }
            return String(decoding: bytes[offset...] + bytes[..<offset], as: UTF8.self)
        }
    }
}
