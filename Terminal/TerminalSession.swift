import AppKit

/// 建立終端機 Session 時的參數。所有欄位為 nil 或空值時，使用引擎與使用者設定的預設值。
struct TerminalSessionConfiguration: Equatable, Sendable {
    /// Shell 的起始目錄；nil 表示使用者家目錄。
    var workingDirectory: String?

    /// 要執行的指令；nil 表示使用者預設的登入 Shell。
    /// 注意：指定 command 時，指令結束後終端機會保留畫面並等待按鍵才關閉（libghostty 的固定行為）。
    var command: String?

    /// 額外附加給子程序的環境變數（會覆蓋同名變數）。
    var environment: [String: String] = [:]
}

@MainActor
protocol TerminalSessionDelegate: AnyObject {
    func terminalSession(_ session: TerminalSession, didChangeTitle title: String)

    /// Shell 程序已結束，或引擎要求關閉此 Session。
    func terminalSessionDidRequestClose(_ session: TerminalSession)
}

/// 單一終端機 Session：一個 Shell 程序與其顯示用的 AppKit View。
@MainActor
protocol TerminalSession: AnyObject {
    /// 放入視窗中的終端機 View，負責輸入、繪製與尺寸調整。
    var view: NSView { get }

    var title: String { get }

    var delegate: TerminalSessionDelegate? { get set }

    /// 關閉前是否需要向使用者確認（例如前景仍有程序在執行）。
    var needsCloseConfirmation: Bool { get }

    /// 結束 Shell 並釋放所有資源。可重複呼叫。
    func close()
}
