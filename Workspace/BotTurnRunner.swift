import Darwin
import Foundation
import os

final class BotTurnRunner: BotTurnRunning {
    static let terminationWait: DispatchTimeInterval = .seconds(2)

    private struct State: Sendable {
        var child: pid_t?
        var cleanup: DispatchGroup?
        var stopped = false
        var timedOut = false
        var killAt: ContinuousClock.Instant?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let environment: AgentCommandEnvironment
    private let temporaryRoot: URL
    private let group: ProcessGroupSignals

    init(environment: AgentCommandEnvironment = .init(), temporaryRoot: URL = FileManager.default.temporaryDirectory,
         group: ProcessGroupSignals = .system) {
        self.environment = environment
        self.temporaryRoot = temporaryRoot
        self.group = group
    }

    func run(_ request: BotTurnRequest, onTimeout: @escaping @Sendable () -> Void) async -> BotTurnResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: self.runBlocking(request, onTimeout: onTimeout))
                }
            }
        } onCancel: {
            stop(force: false)
        }
    }

    func stop(force: Bool) {
        let cleanup = signalStop(force: force)
        if force { _ = cleanup?.wait(timeout: .now() + Self.terminationWait) }
    }

    func requestForceStop() -> DispatchGroup? { signalStop(force: true) }

    private func signalStop(force: Bool) -> DispatchGroup? {
        state.withLock { state in
            if !state.stopped, !state.timedOut { state.stopped = true }
            if force || state.killAt == nil {
                if let child = state.child { group.send(child, force ? SIGKILL : SIGTERM) }
                state.killAt = force ? .now : .now + .seconds(5)
            }
            return state.cleanup
        }
    }

    private func runBlocking(_ request: BotTurnRequest, onTimeout: @escaping @Sendable () -> Void) -> BotTurnResult {
        guard request.agent == .codex || request.permission == .readOnly else {
            return .failed("只有 Codex 能使用可寫權限。")
        }
        let temporary = temporaryRoot.appendingPathComponent("SplexBotTurn-\(UUID())", isDirectory: true)
        let cleanup = DispatchGroup()
        cleanup.enter()
        defer {
            try? FileManager.default.removeItem(at: temporary)
            cleanup.leave()
        }
        do {
            try state.withLock { state in
                guard !state.stopped else { throw BotProcessFailure.stopped }
                state.cleanup = cleanup
            }
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let arguments = try Self.arguments(for: request, temporary: temporary)
            let io = try BotProcessIO()
            let variables = environment.variables(temporaryDirectory: temporary)
            let descriptors = io.child
            // 停止請求與 spawn 共用鎖，避免在檢查停止後才啟動程序。
            let child = try state.withLock { state in
                guard !state.stopped else { throw BotProcessFailure.stopped }
                let child = try BotTurnProcess.spawn(arguments: arguments, environment: variables,
                                                     directory: request.directory, io: descriptors)
                state.child = child
                return child
            }
            io.closeChildEnds()
            return supervise(child, io: io, request: request, onTimeout: onTimeout)
        } catch BotProcessFailure.stopped {
            return .stopped
        } catch {
            let reason = WorktreeSetupCredentialRedaction.redact("無法啟動 CLI：\(error.localizedDescription)")
            return .failed(String(reason.prefix(500)))
        }
    }

    private func supervise(
        _ child: pid_t, io: BotProcessIO, request: BotTurnRequest, onTimeout: @escaping @Sendable () -> Void
    ) -> BotTurnResult {
        let deadline = ContinuousClock.now + request.timeout
        var parser = BotTurnParser(agent: request.agent, schema: request.schema)
        var stdin = Data(request.prompt.utf8)
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var exitedAt: ContinuousClock.Instant?
        var incompleteOutput = false

        while true {
            let now = ContinuousClock.now
            if exitedAt == nil, BotTurnProcess.hasExited(child) {
                exitedAt = now
                group.send(child, SIGKILL)
                io.input.closeWriter()
            }
            if let exitedAt {
                if group.hasLiveMembers(child) {
                    group.send(child, SIGKILL)
                } else {
                    if io.output.reader < 0, io.error.reader < 0 { break }
                    // 若另開 session 的程序還持有輸出，輸出未讀完的回合不能算成功。
                    if now >= exitedAt + .milliseconds(400) {
                        incompleteOutput = true
                        break
                    }
                }
            }
            let notify = state.withLock { [hasExited = exitedAt != nil, violation = parser.violation] state in
                if !hasExited, state.killAt == nil, violation == nil, now >= deadline {
                    group.send(child, SIGTERM)
                    state.timedOut = true
                    state.killAt = now + .seconds(5)
                    return true
                }
                if violation != nil || state.killAt.map({ now >= $0 }) == true {
                    group.send(child, SIGKILL)
                }
                return false
            }
            if notify { DispatchQueue.global(qos: .userInitiated).async(execute: onTimeout) }

            if stdin.isEmpty { io.input.closeWriter() }
            var descriptors = [
                pollfd(fd: io.output.reader, events: Int16(POLLIN), revents: 0),
                pollfd(fd: io.error.reader, events: Int16(POLLIN), revents: 0),
                pollfd(fd: io.input.writer, events: Int16(POLLOUT), revents: 0),
            ]
            _ = poll(&descriptors, nfds_t(descriptors.count), 20)
            for (descriptor, pipe, isError) in [(descriptors[0], io.output, false), (descriptors[1], io.error, true)] {
                if descriptor.revents != 0 {
                    let count = read(descriptor.fd, &buffer, buffer.count)
                    if count > 0 {
                        parser.append(Data(buffer.prefix(count)), stderr: isError)
                    } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                        if count < 0 { incompleteOutput = true }
                        pipe.closeReader()
                    }
                }
            }
            if descriptors[2].revents != 0 {
                let count = stdin.withUnsafeBytes { write(io.input.writer, $0.baseAddress, $0.count) }
                if count > 0 {
                    stdin.removeFirst(count)
                } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                    io.input.closeWriter()
                }
            }
        }

        // WNOWAIT 保留 PID 到群組清空，之後禁止送訊號，才能安全回收主程序。
        let ending = state.withLock { state in
            state.child = nil
            return (state.stopped, state.timedOut)
        }
        let exitCode = BotTurnProcess.reap(child)
        io.lifeline.closeWriter()
        if ending.0 { return .stopped }
        if ending.1 { return parser.failure("CLI 回覆逾時。") }
        if incompleteOutput { return parser.failure("CLI 輸出未完整讀取。") }
        return parser.finish(exitCode: exitCode)
    }

    private static func arguments(for request: BotTurnRequest, temporary: URL) throws -> [String] {
        switch request.agent {
        case .claude:
            return ["claude", "-p", "--output-format", "stream-json", "--verbose", "--restricted",
                    "--tools", "Read,Glob,Grep", "--strict-mcp-config", "--disallowedTools", "mcp__*",
                    "--no-session-persistence", "--json-schema", request.schema.json]
        case .codex:
            let schema = temporary.appendingPathComponent("schema.json")
            try Data(request.schema.json.utf8).write(to: schema, options: .atomic)
            let sandbox = switch request.permission {
            case .readOnly: ["-s", "read-only", "--skip-git-repo-check"]
            case .workspaceWrite: ["-s", "workspace-write", "-c", "sandbox_workspace_write.exclude_slash_tmp=true"]
            }
            let disabled = ["apps", "hooks", "plugins", "browser_use", "browser_use_external", "in_app_browser",
                            "computer_use", "image_generation", "multi_agent", "multi_agent_v2", "memories"]
            return ["codex", "exec", "--json", "--ephemeral", "--ignore-user-config", "--ignore-rules",
                    "--no-subagents", "--web-search", "disabled"] + sandbox
                + ["-c", #"approval_policy="never""#, "-c", "mcp_servers={}", "--output-schema", schema.path,
                   "-C", request.directory.path] + disabled.flatMap { ["--disable", $0] } + ["-"]
        }
    }
}
