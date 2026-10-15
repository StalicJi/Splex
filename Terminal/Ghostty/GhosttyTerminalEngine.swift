import AppKit

/// 以 libghostty 實作的終端機引擎。第一次建立 Session 時才初始化 libghostty。
@MainActor
final class GhosttyTerminalEngine: TerminalEngine {
    private var runtime: GhosttyRuntime?
    private var isShutDown = false

    func makeSession(configuration: TerminalSessionConfiguration) throws -> TerminalSession {
        try makeGhosttySession(configuration: configuration)
    }

    /// 回傳具體型別，供需要 Ghostty 專屬功能（例如自動化測試讀取畫面）的呼叫端使用。
    func makeGhosttySession(configuration: TerminalSessionConfiguration) throws -> GhosttyTerminalSession {
        guard !isShutDown else { throw GhosttyError.runtimeShutDown }
        let runtime = try self.runtime ?? GhosttyRuntime()
        self.runtime = runtime
        guard let app = runtime.app else { throw GhosttyError.runtimeShutDown }
        return try GhosttyTerminalSession(
            app: app, configuration: configuration, unfocusedPaneOverlay: runtime.unfocusedPaneOverlay)
    }

    var needsQuitConfirmation: Bool {
        runtime?.needsQuitConfirmation ?? false
    }

    func shutdown() {
        runtime?.shutdown()
        runtime = nil
        isShutDown = true
    }
}
