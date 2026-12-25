import Foundation
import OSLog

/// Claude Code 2.1.358 的背景工作 ID、窗格指令和停止操作。
enum ClaudeBackgroundSession {
    static let nameEnvironmentKey = "SPLEX_CLAUDE_BACKGROUND_NAME"
    static let jobEnvironmentKey = "SPLEX_CLAUDE_BACKGROUND_JOB"
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Splex", category: "Workspace")

    @MainActor
    static func launch(name: String, prompt: String) -> SessionLaunch {
        SessionLaunch(
            command: launchCommand,
            environment: [nameEnvironmentKey: name, TaskManager.promptEnvironmentKey: prompt],
            tracksClaudeBackgroundSession: true)
    }

    // 用指令替換保留 --bg 的結束碼，再解析第一行。attach 自己的結束碼不影響啟動時的互動備援。
    static let launchCommand = #"""
        "${SHELL:-/bin/zsh}" -lic '
        if splex_bg_output=$(claude --bg -n "$SPLEX_CLAUDE_BACKGROUND_NAME" -- "$SPLEX_TASK_PROMPT") &&
           splex_bg_job=$(printf "%s\n" "$splex_bg_output" | LC_ALL=C /usr/bin/sed -nE "1s/^backgrounded · ([0-9a-f]{8})( · .*)?$/\1/p") &&
           [ -n "$splex_bg_job" ]; then
            claude attach "$splex_bg_job"
        else
            claude -- "$SPLEX_TASK_PROMPT"
        fi
        unset SPLEX_CLAUDE_BACKGROUND_NAME
        exec "${SHELL:-/bin/zsh}" -l'
        """#

    @MainActor
    static func restore(jobID: String, conversation: AgentConversation?) -> SessionLaunch {
        let sessionID = conversation?.agent == .claude ? conversation?.id : nil
        let resume = sessionID == nil ? "claude --resume" : #"claude --resume "$SPLEX_RESUME_CONVERSATION""#
        let command = #""${SHELL:-/bin/zsh}" -lic 'claude attach "$SPLEX_CLAUDE_BACKGROUND_JOB" || \#(resume); unset SPLEX_CLAUDE_BACKGROUND_JOB SPLEX_RESUME_CONVERSATION; exec "${SHELL:-/bin/zsh}" -l'"#
        var environment = [jobEnvironmentKey: jobID]
        environment[AgentConversation.resumeEnvironmentKey] = sessionID
        return SessionLaunch(command: command, environment: environment, tracksClaudeBackgroundSession: true)
    }

    static func stop(_ jobID: String, runner: any ProcessRunning) async {
        guard isValidJobID(jobID) else { return }
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        do {
            let result = try await runner.run(
                URL(fileURLWithPath: shell), ["-lic", "exec claude stop \(jobID)"], timeout: .seconds(5))
            if result.exitCode != 0 {
                logger.error("停止 Claude Code 背景工作失敗，結束碼 \(result.exitCode)")
            }
        } catch ProcessRunnerError.timedOut {
            logger.error("停止 Claude Code 背景工作逾時")
        } catch {
            logger.error("無法執行 Claude Code 背景停止指令")
        }
    }

    /// 背景工作的 attach client 沒有自己的登記檔，從 argv 取得它正在接的工作 ID。
    static func attachJobID(_ arguments: [String]) -> String? {
        guard arguments.count >= 3, let id = arguments.last,
              arguments[arguments.count - 2] == "attach",
              isValidJobID(id) else { return nil }
        let executable = Array(arguments.dropLast(2))
        guard executable.count <= 2, CodingAgent.detect(arguments: executable) == .claude else { return nil }
        return id
    }

    static func isValidJobID(_ id: String) -> Bool {
        id.wholeMatch(of: /[0-9a-f]{8}/) != nil
    }
}
