import AppKit

/// 建立終端機 Session 時的參數。所有欄位為 nil 或空值時，使用引擎與使用者設定的預設值。
struct TerminalSessionConfiguration: Equatable, Sendable, Codable {
    /// Shell 的起始目錄；nil 表示使用者家目錄。
    var workingDirectory: String?

    /// 要執行的指令；nil 表示使用者預設的登入 Shell。
    /// 注意：指定 command 時，指令結束後終端機會保留畫面並等待按鍵才關閉（libghostty 的固定行為）。
    var command: String?

    /// 額外附加給子程序的環境變數（會覆蓋同名變數）。
    var environment: [String: String] = [:]

    /// 登入 Shell 啟動後輸入的文字（含換行才會執行）；只在第一次啟動使用，不寫進 Session 紀錄。
    /// 與 command 不同，Shell 會照常載入設定與 shell integration，結束後也會正常關閉。
    var initialInput: String?
}

/// 終端機內部（例如使用者在 Ghostty 設定檔自訂的 keybind）要求上層執行的版面操作。
/// 引擎只負責回報，實際的 Tab / Split 由 Workspace 層處理。
enum TerminalSessionRequest: Equatable {
    case newTab
    case newSplit(SplitPlacement)
    case focusPane(PaneFocusTarget)
    /// 往指定方向移動分隔線，amount 單位為點。
    case resizeSplit(PaneDirection, amount: Double)
    case equalizeSplits
    case toggleSplitZoom
    case closeTab
}

/// 終端機容器提供分割版面的實際範圍，供引擎回報的縮放指令換算距離。
@MainActor
protocol TerminalSplitBoundsProviding: AnyObject {
    var terminalBounds: CGRect { get }
}

/// 終端機要求使用者注意的事件：響鈴（BEL）或程式送出的桌面通知（OSC 9 / OSC 777）。
enum TerminalAttention: Equatable {
    case bell
    case notification(title: String, body: String)

    /// 顯示在 Sidebar 的一行說明：通知優先顯示內文，沒有內文時顯示標題。
    var summary: String {
        switch self {
        case .bell:
            return "終端機響鈴"
        case .notification(let title, let body):
            return body.isEmpty ? title : body
        }
    }
}

/// 一個指令（需要 shell integration）執行完畢的結果。
struct CommandResult: Equatable, Sendable {
    /// nil 表示 Shell 沒有回報結束碼。
    let exitCode: Int?
    /// 指令從開始到結束經過的秒數。
    let duration: TimeInterval
}

@MainActor
protocol TerminalSessionDelegate: AnyObject {
    func terminalSession(_ session: TerminalSession, didChangeTitle title: String)

    /// Shell 回報目前工作目錄（需要 shell integration / OSC 7）。
    func terminalSession(_ session: TerminalSession, didChangeWorkingDirectory path: String)

    /// 終端機 View 取得鍵盤焦點。
    func terminalSessionDidBecomeFocused(_ session: TerminalSession)

    /// 使用者把輸入送進終端機（按鍵、貼上、拖放）；只按修飾鍵不算。程式用 `sendText` 送的不算。
    func terminalSessionDidReceiveUserInput(_ session: TerminalSession)

    /// 回傳 false 表示上層不處理，交回引擎預設行為。
    func terminalSession(_ session: TerminalSession, didRequest request: TerminalSessionRequest) -> Bool

    /// 回傳 true 表示 Workspace 接手辨識文字檔，並負責原有的系統開啟備援。
    func terminalSession(
        _ session: TerminalSession, open link: TerminalLink, fallback: @escaping (TerminalLink) -> Void
    ) -> Bool

    /// 終端機響鈴或送出桌面通知。回傳 true 表示已標示為「需要注意」；
    /// 回傳 false 表示使用者正在看這個終端機，引擎改用預設回饋（響鈴時發出系統提示音）。
    func terminalSession(_ session: TerminalSession, didRequestAttention attention: TerminalAttention) -> Bool

    /// 引擎要求關閉此 Session。processAlive 為 false 表示 Shell 程序已經結束。
    /// 一律在下一輪 run loop 才呼叫，接收端可以安全地在這裡呼叫 `close()`。
    func terminalSessionDidRequestClose(_ session: TerminalSession, processAlive: Bool)

    /// Shell 回報一個指令執行完畢（需要 shell integration）。
    func terminalSession(_ session: TerminalSession, didFinishCommand result: CommandResult)
}

extension TerminalSessionDelegate {
    func terminalSession(_ session: TerminalSession, didChangeTitle title: String) {}
    func terminalSession(_ session: TerminalSession, didChangeWorkingDirectory path: String) {}
    func terminalSessionDidBecomeFocused(_ session: TerminalSession) {}
    func terminalSessionDidReceiveUserInput(_ session: TerminalSession) {}
    func terminalSession(_ session: TerminalSession, didRequest request: TerminalSessionRequest) -> Bool { false }
    func terminalSession(
        _ session: TerminalSession, open link: TerminalLink, fallback: @escaping (TerminalLink) -> Void
    ) -> Bool { false }
    func terminalSession(_ session: TerminalSession, didRequestAttention attention: TerminalAttention) -> Bool { false }
    func terminalSession(_ session: TerminalSession, didFinishCommand result: CommandResult) {}
}

enum TerminalPromptKey: Equatable {
    case down
    case `return`
}

extension TerminalSession {
    var hasUserInteraction: Bool { false }
    func activeScreenText() -> String { "" }
    func sendPromptKey(_ key: TerminalPromptKey) -> Bool { false }
    var focusView: NSView { view }
    var unfocusedPaneOverlay: NSColor? { nil }
    /// 預設取不到；Ghostty 的實作從 surface 讀取。
    var foregroundProcessID: Int32? { nil }
    var isAtShellPrompt: Bool { false }
    var sshCommand: SSHCommand? { nil }
    var foregroundArguments: [String]? { nil }
    var isForegroundIdle: Bool { isAtShellPrompt || sshCommand != nil }
    var hasOtherProcessesOnTerminal: Bool { true }
    var searchTarget: TerminalSearchTarget? { nil }
    var makeContextMenu: TerminalContextMenuProvider? {
        get { nil }
        set {}
    }
    func canPerform(_ command: TerminalCommand, selectionBeforeClick: Bool?) -> Bool { false }
    func perform(_ command: TerminalCommand) {}
}

/// 單一終端機 Session：一個 Shell 程序與其顯示用的 AppKit View。
///
/// Session 的生命週期與 View 是否顯示無關：View 被隱藏或移出畫面時，Shell 仍持續執行，
/// 只有呼叫 `close()` 才會結束程序。
@MainActor
protocol TerminalSession: AnyObject {
    /// 放入版面中的終端機 View，由終端機區域設定 frame、圓角與顯示狀態。
    var view: NSView { get }

    /// 這次啟動以來是否有人用過窗格，包括未送出文字的滑鼠操作。
    var hasUserInteraction: Bool { get }

    /// 終端機目前作用中的畫面，與使用者將 viewport 捲到哪裡無關。
    func activeScreenText() -> String

    /// 受到快捷鍵攔截或沒有 surface 時回傳 false，並且不送出按鍵。
    func sendPromptKey(_ key: TerminalPromptKey) -> Bool


    /// 接收鍵盤焦點的 View，必定是 `view` 本身或它的子孫。
    var focusView: NSView { get }

    var title: String { get }

    /// Shell 最後回報的工作目錄；尚未回報時為 nil。
    var workingDirectory: String? { get }

    var delegate: TerminalSessionDelegate? { get set }

    /// 關閉前是否需要向使用者確認（例如前景仍有程序在執行）。
    var needsCloseConfirmation: Bool { get }

    /// 是否在畫面上可見。不可見時引擎可以暫停繪製以節省資源，但程序照常執行。
    var isVisible: Bool { get set }

    /// 有多個窗格時，非作用中窗格上要覆蓋的半透明顏色；nil 表示不變暗。
    var unfocusedPaneOverlay: NSColor? { get }

    /// 前景正在執行的 AI CLI；回到 Shell 或執行其他程式時為 nil。每次讀取都重新判斷。
    var codingAgent: CodingAgent? { get }

    /// PTY 前景行程群組的 leader（使用者在 Shell 裡執行的指令）；取不到時為 nil。
    /// 用來對應 AI CLI 自己用 pid 記下的狀態檔，例如 Claude Code 的 `~/.claude/sessions/<pid>.json`。
    var foregroundProcessID: Int32? { get }

    /// 前景是 Shell 本身（停在提示字元，沒有在跑指令）；取不到前景程序時為 false。
    var isAtShellPrompt: Bool { get }

    /// 前景程序的原始 argv；讀不到時為 nil。每次讀取都重新判斷。
    var foregroundArguments: [String]? { get }

    /// 前景正在執行的互動式 ssh；回到 Shell 或執行其他程式時為 nil。每次讀取都重新判斷。
    var sshCommand: SSHCommand? { get }

    /// 前景沒有東西在本機跑：停在 Shell 提示字元，或正在 ssh 到別台主機（工作在遠端）。
    var isForegroundIdle: Bool { get }

    /// 結束這個 Session 會連帶結束別的程序：PTY 上有前景程序與它的祖先（login、外層 Shell）以外的程序，
    /// 例如 Shell 的背景或暫停中的工作、巢狀 Shell 時外層的背景工作；前景程序有子程序也算。
    /// 查不出來時為 true，結束 Shell 前才不會誤判成沒事。
    var hasOtherProcessesOnTerminal: Bool { get }

    /// 標題列搜尋列綁定這個窗格時用的接線；nil 表示不支援捲動緩衝搜尋。
    var searchTarget: TerminalSearchTarget? { get }

    /// 引擎確認可以開啟右鍵選單後，向 UI 取得該窗格的選單。
    var makeContextMenu: TerminalContextMenuProvider? { get set }

    /// 建立右鍵選單時，傳入按下右鍵前的選取狀態。
    func canPerform(_ command: TerminalCommand, selectionBeforeClick: Bool?) -> Bool
    func perform(_ command: TerminalCommand)

    /// 以貼上的方式送出文字：遵循 bracketed paste，不會自動執行（不含 Return）。
    func sendText(_ text: String)

    /// 結束 Shell 並釋放所有資源。可重複呼叫。
    func close()
}
