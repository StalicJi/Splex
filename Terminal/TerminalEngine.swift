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

    /// 終端機主題的顏色，讓外框與終端機配色一致。
    var terminalTheme: TerminalTheme { get }

    /// 終端機主題改變時呼叫，例如切換淺色／深色後 `theme = light:X,dark:Y` 換了主題。
    var onTerminalThemeChange: ((TerminalTheme) -> Void)? { get set }

    /// 釋放引擎的全域資源。呼叫前必須先關閉所有 Session。
    func shutdown()
}

extension TerminalEngine {
    var terminalTheme: TerminalTheme { TerminalTheme() }
}

/// 終端機主題中外框會用到的顏色；欄位為 nil 表示沿用系統顏色。
struct TerminalTheme: Equatable {
    /// 背景色：窗格周圍與已結束的窗格跟著它。
    var background: NSColor?
    /// ANSI 色盤：狀態欄位（WAIT／RUN／FAIL／EXIT）的顏色取自這裡，外框才會和終端機同一套配色。
    var palette: ANSIPalette?
}

/// ANSI 16 色中狀態會用到的四個顏色。
struct ANSIPalette: Equatable {
    var red: NSColor
    var green: NSColor
    var yellow: NSColor
    /// 亮黑（ANSI 8），終端機慣用的「淡化」顏色。
    var brightBlack: NSColor
}
