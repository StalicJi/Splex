import AppKit

/// 以 libghostty 實作的終端機引擎。第一次建立 Session 時才初始化 libghostty。
@MainActor
final class GhosttyTerminalEngine: TerminalEngine {
    private var runtime: GhosttyRuntime?
    private var isShutDown = false
    private let configSource: GhosttyConfigSource

    init(configSource: GhosttyConfigSource = .userFiles) {
        self.configSource = configSource
    }

    func makeSession(configuration: TerminalSessionConfiguration) throws -> TerminalSession {
        try makeGhosttySession(configuration: configuration)
    }

    /// 回傳具體型別，供需要 Ghostty 專屬功能（例如自動化測試讀取畫面）的呼叫端使用。
    func makeGhosttySession(configuration: TerminalSessionConfiguration) throws -> GhosttyTerminalSession {
        let runtime = try activeRuntime()
        guard let app = runtime.app else { throw GhosttyError.runtimeShutDown }
        let session = try GhosttyTerminalSession(app: app, configuration: configuration)
        runtime.register(session)
        return session
    }

    var onTerminalThemeChange: ((TerminalTheme) -> Void)? {
        didSet { runtime?.onTerminalThemeChange = onTerminalThemeChange }
    }

    /// 需要讀取設定檔，所以還沒有 Session 時（例如重開 App 後窗格都是已結束）也會先初始化 libghostty。
    var terminalTheme: TerminalTheme {
        (try? activeRuntime())?.terminalTheme ?? TerminalTheme()
    }

    private func activeRuntime() throws -> GhosttyRuntime {
        guard !isShutDown else { throw GhosttyError.runtimeShutDown }
        if let runtime { return runtime }
        let runtime = try GhosttyRuntime(configSource: configSource)
        runtime.onTerminalThemeChange = onTerminalThemeChange
        self.runtime = runtime
        return runtime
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
