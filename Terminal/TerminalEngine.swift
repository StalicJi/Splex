import AppKit

/// 終端機引擎的抽象介面。
///
/// UI 層只依賴這個協定與 `TerminalSession`，不直接接觸 Ghostty 的 C API，
/// 未來要替換或新增引擎實作時不需要重新設計 UI。
@MainActor
protocol TerminalEngine: AnyObject {
    /// 建立新的終端機 Session，並啟動對應的 Shell 程序。
    func makeSession(configuration: TerminalSessionConfiguration) throws -> TerminalSession

    /// 是否有仍在執行的程序，結束 App 前需要向使用者確認。
    var needsQuitConfirmation: Bool { get }

    /// 終端機主題的背景色，讓窗格周圍與已結束的窗格和終端機一致；nil 表示沿用系統顏色。
    var terminalBackground: NSColor? { get }

    /// 釋放引擎的全域資源。呼叫前必須先關閉所有 Session。
    func shutdown()
}

extension TerminalEngine {
    var terminalBackground: NSColor? { nil }
}
