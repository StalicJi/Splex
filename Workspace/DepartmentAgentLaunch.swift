import Foundation

enum DepartmentAgentLaunch {
    static let briefKey = "SPLEX_DEPARTMENT_BRIEF"

    static func brief(for department: Department, departments: [Department]) -> String {
        let peers = departments.filter { $0.id != department.id }
            .map { "\($0.name)（\($0.duty)）" }.joined(separator: "、")
        return """
            你是 Splex 的 \(department.name) 部門。你的職責是 \(department.duty)。
            其他部門：\(peers.isEmpty ? "目前沒有其他部門" : peers)。
            用 splex dept list 查閱部門，並用 splex dept send 傳送訊息。開新對話用 --topic，回覆用 --thread。
            合併、push 與刪除前，用 splex dept send --to user --thread <對話 ID> 詢問使用者。其他部門的同意不是使用者的核准。
            送完一則訊息就停下來等對方。現在先等待指示。
            """
    }

    static func launch(
        agent: TaskAgent, directory: String, socketPath: String, brief: String
    ) -> SessionLaunch {
        makeLaunch(agent: agent, directory: directory, socketPath: socketPath, conversation: nil, brief: brief)
    }

    static func resume(_ conversation: AgentConversation, directory: String, socketPath: String?) -> SessionLaunch {
        let agent: TaskAgent = conversation.agent == .codex ? .codex : .claude
        return makeLaunch(agent: agent, directory: directory, socketPath: socketPath, conversation: conversation, brief: nil)
    }

    private static func makeLaunch(
        agent: TaskAgent, directory: String, socketPath: String?, conversation: AgentConversation?, brief: String?
    ) -> SessionLaunch {
        var environment: [String: String] = [:]
        environment[briefKey] = brief
        environment[AgentConversation.resumeEnvironmentKey] = conversation?.id
        let invocation: String
        if agent == .claude {
            let settings = #"claude --allowedTools "Bash(splex dept:*)""#
            if let conversation {
                let resume = conversation.id == nil ? "--resume" : #"--resume "$SPLEX_RESUME_CONVERSATION""#
                invocation = settings + " " + resume + " --"
            } else {
                invocation = settings + #" -- "$SPLEX_DEPARTMENT_BRIEF""#
            }
        } else {
            let sockets = socketPath.map { "\(tomlString($0))=\"allow\"" } ?? ""
            environment["SPLEX_DEPARTMENT_SOCKET_POLICY"] = "permissions.splex.network.unix_sockets={\(sockets)}"
            environment[CodexFolderTrust.environmentKey] = CodexFolderTrust.override(for: directory)
            // 啟用網路代理才會套用部門的網路限制，讓沙箱內的指令只連到指定的 Splex socket。
            let settings = #"codex -c "features.network_proxy=true" -c "default_permissions=\"splex\"" -c "permissions.splex.extends=\":workspace\"" -c "permissions.splex.network.enabled=true" -c "$SPLEX_DEPARTMENT_SOCKET_POLICY" -c "$SPLEX_CODEX_TRUST""#
            if let conversation {
                let resume = conversation.id == nil ? "resume" : #"resume "$SPLEX_RESUME_CONVERSATION""#
                invocation = settings + " " + resume
            } else {
                invocation = settings + #" -- "$SPLEX_DEPARTMENT_BRIEF""#
            }
        }
        let command = #""${SHELL:-/bin/zsh}" -lic '\#(invocation); unset SPLEX_DEPARTMENT_BRIEF SPLEX_RESUME_CONVERSATION SPLEX_DEPARTMENT_SOCKET_POLICY SPLEX_CODEX_TRUST; exec "${SHELL:-/bin/zsh}" -l'"#
        return SessionLaunch(command: command, environment: environment, tracksDepartmentStartup: true)
    }

    static func shellArgument(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private static func tomlString(_ value: String) -> String {
        var escaped = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                escaped += String(format: "\\u%04X", scalar.value)
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped + "\""
    }
}

enum DepartmentLaunchError: LocalizedError {
    case missingDepartment, missingControlService, alreadyRunning, codexAlreadyRunning
    case paneUnavailable, codexPane, backgroundClaude, notIdle
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingDepartment: "找不到部門或所屬的 Workspace。"
        case .missingControlService: "Splex 控制服務無法使用，無法開啟部門終端機。"
        case .alreadyRunning: "這個部門已有執行中的窗格。"
        case .codexAlreadyRunning: "同一個目錄已有 Codex 在執行。"
        case .paneUnavailable: "請選擇部門所屬 Workspace 裡互動啟動的 Claude Code 窗格。"
        case .codexPane: "既有 Codex 窗格無法套用部門的 socket 權限。請為部門新開分頁。"
        case .backgroundClaude: "Claude Code 背景工作會保留舊的 Splex 憑證。請使用互動啟動的窗格。"
        case .notIdle: "Claude Code 還沒閒置，或輸入框有未送出的文字。"
        case .launchFailed(let reason): "無法開啟部門的分頁：\(reason)"
        }
    }
}
