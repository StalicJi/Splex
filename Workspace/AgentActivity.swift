import Foundation

/// 一個 Claude Code 窗格目前的狀態，全部來自 Claude Code 自己寫的檔案（見 `ClaudeActivityReader`），
/// 不需要 mod、hook 或改使用者的設定。
struct AgentActivity: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case busy
        case idle
        /// 在等使用者；附上 Claude Code 寫的 waitingFor 原文（例如 `permission prompt`）。
        case waiting(String)

        /// 這一輪還沒結束（在忙或在等你）；從這裡變成閒置就是一輪回答完成。
        var isWorking: Bool { self != .idle }
    }

    static let answerPreviewLength = 200

    let sessionId: String
    /// 舊版 Claude Code 沒有 status 欄位時為 nil。
    let status: Status?
    let statusChangedAt: Date?
    /// 主對話最後一則有文字的 assistant 訊息，已整理成預覽（`preview(_:)`）。
    let lastAnswer: String?
    let subagents: [Subagent]
    /// 最近一輪完整的回覆，保留換行與 Markdown（Codex：`CodexRollout.lastReply`；Claude Code：最後一筆 user 之後的文字）。
    var lastReply: String? = nil

    /// 通知用的預覽：先移除 Markdown 標記（`**`、反引號、程式碼區塊開頭的語言標籤），
    /// 再把連續空白（含換行）合併成一個空格、去掉控制字元，太長時截斷加「…」。空字串回傳 nil。
    /// 先去標記再截斷，上限算的是看得到的字，也不會在截斷處留下半個標記。
    static func preview(_ text: String) -> String? {
        let collapsed = withoutMarkdownMarkers(text)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[\x00-\x1f\x7f]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count <= answerPreviewLength ? collapsed : collapsed.prefix(answerPreviewLength) + "…"
    }

    /// 只處理粗體與程式碼標記；單一 `*`、`_` 可能是乘號、檔名或清單符號，不動。
    private static func withoutMarkdownMarkers(_ text: String) -> String {
        withoutCodeFences(text)
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
    }

    /// 照 CommonMark 分辨圍欄：只有行首（最多縮排 3 格）的 ``` 能開始程式碼區塊，拿掉緊接的語言標籤；
    /// 區塊裡下一個 ``` 是結尾圍欄，只拿掉反引號，後面緊接的文字（例如「```。」「```Done」）是回答內容，要保留。
    /// 行中的 ``` 是行內程式碼的界線，只拿掉反引號、每個字都保留；同一行後面的 ``` 是它的結尾，一起拿掉，
    /// 不會被當成區塊圍欄而打亂後面區塊的開頭、結尾配對。
    ///
    /// 語言標籤是緊接在開頭圍欄後、後面跟著空白或行尾的那個字；直接接著結尾圍欄（「```make```」）時那是內容，不是標籤。
    /// 開頭圍欄那一行沒有結尾圍欄時，標籤後到行尾都是資訊字串（例如 `title=x`），不是程式碼，一併拿掉；
    /// 同一行有結尾圍欄（「```swift let a = 1```」）時後面是程式碼，保留。
    private static func withoutCodeFences(_ text: String) -> String {
        let fence = "```"
        var result = ""
        var rest = Substring(text)
        var isInsideBlock = false
        while let fenceRange = rest.range(of: fence) {
            result += rest[..<fenceRange.lowerBound]
            rest = rest[fenceRange.upperBound...]
            if isInsideBlock {
                isInsideBlock = false
                continue
            }
            guard isAtLineStart(result) else {
                if let inlineClosing = rest.prefix(while: { !$0.isNewline }).range(of: fence) {
                    result += rest[..<inlineClosing.lowerBound]
                    rest = rest[inlineClosing.upperBound...]
                }
                continue
            }
            isInsideBlock = true
            let tag = rest.prefix { !$0.isWhitespace && $0 != "`" }
            let afterTag = rest.dropFirst(tag.count)
            guard afterTag.first?.isWhitespace ?? true else { continue }
            let lineRemainder = afterTag.prefix { !$0.isNewline }
            rest = lineRemainder.contains(fence) ? afterTag : afterTag.dropFirst(lineRemainder.count)
        }
        return result + rest
    }

    /// 文字結尾那一行只有最多 3 個空格（或是空字串），下一個字算在行首。
    private static func isAtLineStart(_ text: String) -> Bool {
        let indent = text.reversed().prefix { !$0.isNewline }
        return indent.count <= 3 && indent.allSatisfy { $0 == " " }
    }
}

/// Claude Code 派出的子代理。
struct Subagent: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case running
        case completed
        /// 附上失敗原因（背景子代理的通知摘要，或工具結果的錯誤文字）；可能沒有。
        case failed(String?)
        /// 被使用者或 Claude Code 停止。
        case stopped
    }

    let id: String
    /// 派出時的描述；沒有時是「子代理」。
    let name: String
    let state: State
    /// 最後一個工具呼叫的摘要（例如 `Read App.swift`）；還沒有工具呼叫時是「思考中」。
    let activity: String
    /// 子代理紀錄第一行的時間。
    let startedAt: Date?
    /// 子代理紀錄最後一行的時間；結束的子代理用它當結束時間。
    let lastActivityAt: Date?
}

/// 窗格標題列 AI icon 旁的計數。
struct AgentBadge: Equatable, Sendable {
    /// 執行中的子代理數。
    let running: Int

    var isEmpty: Bool { running == 0 }
}

/// 需要使用者處理或知道的事，會進「需要注意」（Sidebar、Dock 數字、⇧⌘U、系統通知）。
enum AgentAlert: Hashable, Sendable {
    /// 主對話在等使用者；附上顯示用的文字（例如「等你授權」）。
    case waiting(String)
    /// 子代理失敗；reason 可能沒有。
    case failed(agentID: String, name: String, reason: String?)
    /// 一輪回答結束：回答預覽與 status 變成 idle 的時間（同一次回答只提示一次）。
    case answered(String, at: Date)

    var summary: String {
        switch self {
        case .waiting(let text):
            return "在等你：\(text)"
        case .failed(_, let name, let reason):
            return reason.map { "子代理失敗：\(name)（\($0)）" } ?? "子代理失敗：\(name)"
        case .answered(let preview, _):
            return "回答完成：\(preview)"
        }
    }
}

extension AgentActivity {
    /// 主對話閒置，也沒有子代理在跑：狀態欄位與終端機狀態都顯示 IDLE。
    var isIdle: Bool { status == .idle && !hasRunningSubagent }

    var hasRunningSubagent: Bool { subagents.contains { $0.state == .running } }

    /// 沒有執行中的子代理時為 nil，不顯示。等你由 `agentWaiting` 表達，不在計數裡。
    var badge: AgentBadge? {
        let badge = AgentBadge(running: subagents.filter { $0.state == .running }.count)
        return badge.isEmpty ? nil : badge
    }

    /// 目前成立的提示。`AgentMonitor` 比對前後兩輪，只提示新出現的。
    ///
    /// 回答完成要看到上一輪還在忙（或在等你）、這一輪變成閒置才算：只看「現在閒置」的話，
    /// 重開 App 接回對話、或第一次讀到登記檔時，很久以前的回答也會被當成剛完成。
    func alerts(after previous: AgentActivity?) -> Set<AgentAlert> {
        var alerts = Set(subagents.compactMap { subagent -> AgentAlert? in
            guard case .failed(let reason) = subagent.state else { return nil }
            return .failed(agentID: subagent.id, name: subagent.name, reason: reason)
        })
        switch status {
        case .waiting(let waitingFor):
            alerts.insert(.waiting(Self.waitingText(waitingFor)))
        case .idle:
            if previous?.status?.isWorking == true, let lastAnswer, let statusChangedAt {
                alerts.insert(.answered(lastAnswer, at: statusChangedAt))
            }
        case .busy, nil:
            break
        }
        return alerts
    }

    /// Claude Code 的 waitingFor 原文轉成提示文字；不認得的保留原文。
    static func waitingText(_ waitingFor: String) -> String {
        switch waitingFor {
        case "permission prompt": "等你授權"
        case "input needed": "等你回覆"
        case "": "等你處理"
        default: "等你處理（\(waitingFor)）"
        }
    }
}
