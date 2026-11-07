import Foundation

/// Sidebar 上的一個 SSH 項目：保存的連線，或正在跑 `ssh` 的未保存窗格（參數相同的合成一列）。
struct SSHEntry: Equatable {
    enum ID: Hashable {
        case saved(SSHConnectionID)
        case unsaved(SSHCommand)
    }

    let id: ID
    let name: String
    let command: SSHCommand
    let sessions: [SessionID]

    /// 有窗格連線中。未保存的項目一定來自某個窗格，所以永遠是連線中。
    var isConnected: Bool { !sessions.isEmpty }

    var isSaved: Bool {
        if case .saved = id { return true }
        return false
    }
}

/// Splex 自己開的 `ssh` 窗格，只存在執行期。
/// `hasStarted` 區分「還沒讀到 ssh」與「讀到過又結束」：前者靠逾時移除，後者讀到 nil 就移除。
struct LaunchedSSH: Equatable {
    var connection: SSHConnectionID?
    var command: SSHCommand
    var startedAt: Date
    var hasStarted: Bool
}
