import Foundation

enum TabAgentCloseError: Error, Equatable {
    /// 不是發出請求的終端機開的。
    case notOpener
    case agentNotStopped(agent: String, reason: String?)
}

/// `tab.close` 的商業規則：只能關自己用 `tab.new` 開的，而且 agent 要確定已經停下來；沒有強制關閉。
///
/// 關閉會直接結束窗格裡的程式，所以比 `tab.wait` 的「停下來」嚴格：`waiting`、`unknown`、`starting`
/// 對 `wait` 算停下來，這裡一律拒絕。
@MainActor
final class TabAgentCloser {
    private let workspaces: WorkspaceManager
    private let agentState: AgentStopState

    init(workspaces: WorkspaceManager, agentState: AgentStopState) {
        self.workspaces = workspaces
        self.agentState = agentState
    }

    /// 只關 agent 那一格；Tab 裡沒有別的窗格時 Tab 一併關閉。
    /// 從檢查到關閉之間不得有 `await`，否則 agent 可能在檢查後又開始工作。
    func close(_ tab: TabAgentModel, by requesterPane: PaneID) throws(TabAgentCloseError) {
        guard tab.origin.paneID == requesterPane else { throw .notOpener }
        guard let location = workspaces.location(ofTabAgent: tab) else { return }
        try checkStopped(tab, sessionID: location.sessionID)
        workspaces.closePane(tab.paneID, in: location.workspaceID)
    }

    private func checkStopped(_ tab: TabAgentModel, sessionID: SessionID) throws(TabAgentCloseError) {
        let evaluation = agentState.evaluate(tab)
        switch evaluation.agent {
        case "idle":
            guard evaluation.hasStopped else {
                throw .agentNotStopped(agent: "idle", reason: "剛啟動，可能還沒開始工作")
            }
        case "exited":
            guard isTerminalQuiet(sessionID) else {
                throw .agentNotStopped(agent: "exited", reason: "終端機裡還有別的程式在執行")
            }
        default:
            throw .agentNotStopped(agent: evaluation.agent ?? "unknown", reason: evaluation.reason)
        }
    }

    /// `exited` 不保證窗格裡沒有程式：響鈴或通知會讓終端機狀態變成 WAIT／FAIL，`AgentStopState` 就看不出
    /// 前景還有程式在跑；Shell 的背景工作（`npm run dev &`）也看不出來。
    private func isTerminalQuiet(_ sessionID: SessionID) -> Bool {
        guard let session = workspaces.liveSession(sessionID) else { return true }
        return session.isAtShellPrompt && !session.hasOtherProcessesOnTerminal
    }
}
