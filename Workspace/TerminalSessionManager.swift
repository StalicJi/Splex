import Foundation

/// 管理「執行中」的終端機 Session（實際的 Shell 程序），以 `SessionID` 對應。
///
/// 只負責程序的啟動、查詢與結束，不知道 Workspace、Tab 或版面；
/// 終端機 View 是否顯示也不影響這裡的 Session，只有呼叫 `terminate` 才會結束程序。
@MainActor
final class TerminalSessionManager {
    private let engine: TerminalEngine
    private var liveSessions: [SessionID: TerminalSession] = [:]

    init(engine: TerminalEngine) {
        self.engine = engine
    }

    /// 啟動新的 Session。失敗時拋出引擎的錯誤，不會留下半初始化的狀態。
    func start(
        _ id: SessionID,
        configuration: TerminalSessionConfiguration,
        delegate: TerminalSessionDelegate
    ) throws -> TerminalSession {
        let session = try engine.makeSession(configuration: configuration)
        session.delegate = delegate
        liveSessions[id] = session
        return session
    }

    func session(for id: SessionID) -> TerminalSession? {
        liveSessions[id]
    }

    func sessionID(of session: TerminalSession) -> SessionID? {
        liveSessions.first { $0.value === session }?.key
    }

    func isLive(_ id: SessionID) -> Bool {
        liveSessions[id] != nil
    }

    /// 是否有任何 Session 前景仍有程序在執行，需要使用者確認才能結束。
    func needsCloseConfirmation(_ ids: some Sequence<SessionID>) -> Bool {
        ids.contains { liveSessions[$0]?.needsCloseConfirmation ?? false }
    }

    /// 結束 Shell 程序並釋放終端機資源。對已結束的 Session 呼叫不會有任何作用。
    func terminate(_ id: SessionID) {
        liveSessions.removeValue(forKey: id)?.close()
    }

    /// 結束所有 Session 後釋放引擎全域資源（結束 App 時呼叫）。
    func shutdown() {
        liveSessions.values.forEach { $0.close() }
        liveSessions.removeAll()
        engine.shutdown()
    }
}
