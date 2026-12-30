import Foundation

/// 執行中的 AI CLI 程序，用來對應它目前的對話。
struct AgentProcess: Equatable, Sendable {
    let pid: Int32
    let startedAt: Date
    let workingDirectory: String

    /// 讀不到程序資訊（已結束、權限不足）時回傳 nil。
    static func inspect(pid: Int32) -> AgentProcess? {
        guard let startedAt = ProcessDetails.startDate(pid: pid),
              let directory = ProcessDetails.workingDirectory(pid: pid) else { return nil }
        return AgentProcess(pid: pid, startedAt: startedAt, workingDirectory: directory)
    }
}

/// 找出 AI CLI 程序目前的對話，讓重新開啟 App 時能接回。
///
/// 讀的是各 CLI 自己寫在家目錄的狀態檔，不是公開介面：讀不到、對不上，或對話還沒有任何內容時回傳 nil，
/// 重開後就是一般 Shell，不會接到別的對話。
/// - Claude Code：`~/.claude/sessions/<pid>.json` 記著 sessionId；對話檔是 `~/.claude/projects/*/<id>.jsonl`。
/// - Copilot：`~/.copilot/session-state/<id>/inuse.<pid>.lock`；送出過訊息才有 `events.jsonl`。
/// - Codex：對話由背景的 app-server daemon 寫入，用 pid 對不上；改從 `~/.codex/state_N.sqlite` 找同一個目錄、
///   程序啟動後有更新的對話。只有一段時接回；有好幾段分不出來時回傳不帶 id 的對話，接回時開 Codex 的選單。
struct AgentConversationLocator: Sendable {
    let homeDirectory: URL

    func conversation(of agent: CodingAgent, in process: AgentProcess) -> AgentConversation? {
        switch agent {
        case .claude: return claudeConversation(in: process)
        case .copilot: return copilotConversation(pid: process.pid).map { AgentConversation(agent: agent, id: $0) }
        case .codex: return codexConversation(in: process).map { AgentConversation(agent: agent, id: $0) }
        }
    }

    // MARK: - Claude Code

    /// 前景程序把對話停放成背景 job 時（2.1.319，見 `ClaudeActivityReader`），接回 fork 出來、仍在進行的那段；
    /// 找不到背景 job 或它還沒有對話內容時，退回前景自己的對話。
    private func claudeConversation(in process: AgentProcess) -> AgentConversation? {
        guard let own = claudeRegistration(pid: process.pid) else { return nil }
        let projects = home(".claude/projects")
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []

        func hasTranscript(_ sessionID: String, in folder: String) -> Bool {
            let file = projects.appendingPathComponent(folder).appendingPathComponent("\(sessionID).jsonl")
            return FileManager.default.fileExists(atPath: file.path)
        }

        if let jobId = own.parkedJobId,
           let job = claudeRegisteredPids().lazy.compactMap(claudeRegistration(pid:)).first(where: { $0.jobId == jobId }),
           folders.contains(where: { hasTranscript(job.sessionId, in: $0) }) {
            return AgentConversation(agent: .claude, id: job.sessionId)
        }

        let directory = process.workingDirectory
        let projectFolder = directory.unicodeScalars.map { scalar in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : "-"
        }.joined()
        // 檔案系統可能忽略大小寫，先比對實際列出的專案資料夾名稱。
        if directory != homeDirectory.path, folders.contains(projectFolder), hasTranscript(own.sessionId, in: projectFolder) {
            return AgentConversation(agent: .claude, id: own.sessionId, directory: directory)
        }
        guard folders.contains(where: { hasTranscript(own.sessionId, in: $0) }) else { return nil }
        return AgentConversation(agent: .claude, id: own.sessionId)
    }

    private struct ClaudeRegistration: Decodable {
        let sessionId: String
        let parkedJobId: String?
        let jobId: String?
    }

    private func claudeRegistration(pid: Int32) -> ClaudeRegistration? {
        guard let data = try? Data(contentsOf: home(".claude/sessions/\(pid).json")) else { return nil }
        return try? JSONDecoder().decode(ClaudeRegistration.self, from: data)
    }

    private func claudeRegisteredPids() -> [Int32] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home(".claude/sessions").path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(".json") else { return nil }
            return Int32(name.dropLast(".json".count))
        }
    }

    // MARK: - Copilot

    private func copilotConversation(pid: Int32) -> String? {
        let states = home(".copilot/session-state")
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: states.path)) ?? []
        return ids.first { id in
            let folder = states.appendingPathComponent(id)
            return FileManager.default.fileExists(atPath: folder.appendingPathComponent("inuse.\(pid).lock").path)
                && FileManager.default.fileExists(atPath: folder.appendingPathComponent("events.jsonl").path)
        }
    }

    // MARK: - Codex

    /// nil：沒有可以接回的對話；.some(nil)：有好幾段分不出來。
    private func codexConversation(in process: AgentProcess) -> String?? {
        guard case .success(let candidates) = CodexStateDatabase(home: homeDirectory).candidateThreads(for: process) else {
            return nil
        }
        switch candidates.count {
        case 0: return nil
        case 1: return .some(candidates[0].id)
        default: return .some(nil)
        }
    }

    private func home(_ path: String) -> URL {
        homeDirectory.appendingPathComponent(path)
    }
}

extension AgentConversation {
    static let resumeEnvironmentKey = "SPLEX_RESUME_CONVERSATION"

    /// 重新開啟 App 時窗格的第一個指令：接回對話，AI CLI 結束後回到一般 Shell。
    /// 對話 ID 用環境變數傳入，不拼進指令字串；用 `-i` 啟動，使用者為 CLI 設的 alias 也會生效。
    ///
    /// 開頭不能寫 `exec`：Ghostty 在 macOS 會把指令包成 `bash -c "exec -l <指令>"`，
    /// 再加一個 `exec` 會變成去執行名為 exec 的程式而失敗（`exec: exec: not found`）。
    var resumeLaunch: SessionLaunch {
        let resume = switch (agent, id) {
        case (.claude, .some): #"claude --resume "$SPLEX_RESUME_CONVERSATION""#
        case (.claude, nil): "claude --resume"
        case (.copilot, .some): #"copilot --resume "$SPLEX_RESUME_CONVERSATION""#
        case (.copilot, nil): "copilot --resume"
        case (.codex, .some): #"codex resume "$SPLEX_RESUME_CONVERSATION""#
        case (.codex, nil): "codex resume"
        }
        let command = #""${SHELL:-/bin/zsh}" -lic '\#(resume); unset SPLEX_RESUME_CONVERSATION; exec "${SHELL:-/bin/zsh}" -l'"#
        return SessionLaunch(command: command, environment: id.map { [Self.resumeEnvironmentKey: $0] } ?? [:])
    }

    /// 暫時切到已記錄的 Claude Code 對話目錄，離開後回到 Shell 實際啟動的位置。
    func resumeLaunch(startingIn startingDirectory: String) -> SessionLaunch {
        guard agent == .claude, let id, let directory, directory != startingDirectory else { return resumeLaunch }
        let command = #"""
            "${SHELL:-/bin/zsh}" -lic '
            splex_shell_directory=$PWD
            builtin cd -q "$SPLEX_RESUME_DIRECTORY" 2>/dev/null || builtin cd "$SPLEX_RESUME_DIRECTORY" 2>/dev/null || :
            claude --resume "$SPLEX_RESUME_CONVERSATION"
            builtin cd -q "$splex_shell_directory" 2>/dev/null || builtin cd "$splex_shell_directory" 2>/dev/null || :
            unset SPLEX_RESUME_CONVERSATION SPLEX_RESUME_DIRECTORY
            exec "${SHELL:-/bin/zsh}" -l'
            """#
        return SessionLaunch(command: command, environment: [
            Self.resumeEnvironmentKey: id,
            "SPLEX_RESUME_DIRECTORY": directory,
        ])
    }
}
