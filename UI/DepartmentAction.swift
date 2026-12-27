import AppKit

enum DepartmentAction: Int, CaseIterable {
    case show, newDepartment, newConversation, togglePause, toggleAll, interject
    case goToTerminal, edit, openTab, end, remove
    case reply, handled, retry, assumeDelivered, sendNow, newMessages
    case recentConversations

    var title: String {
        switch self {
        case .show: "顯示往來紀錄"
        case .newDepartment: "新增部門…"
        case .newConversation: "新增對話…"
        case .togglePause: "暫停對話"
        case .toggleAll: "全部暫停"
        case .interject: "插話"
        case .goToTerminal: "前往終端機"
        case .edit: "編輯部門…"
        case .openTab: "重新開啟分頁"
        case .end: "結束對話…"
        case .remove: "移除部門…"
        case .reply: "回覆"
        case .handled: "已處理"
        case .retry: "再送一次"
        case .assumeDelivered: "當作已送達"
        case .sendNow: "立即送出"
        case .newMessages: "有新訊息"
        case .recentConversations: "最近的對話"
        }
    }

    static let immediateSendDraftWarning = "立即送出會連窗格裡還沒送出的字一起送。"

    var addressesDelivery: Bool {
        self == .retry || self == .assumeDelivered || self == .sendNow
    }

    @MainActor
    func menuItem(context: DepartmentActionContext = .selection) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(MainWindowController.performDepartmentMenuAction(_:)),
                              keyEquivalent: "")
        item.tag = rawValue
        item.representedObject = context
        if self == .sendNow { item.toolTip = Self.immediateSendDraftWarning }
        return item
    }
}

enum DepartmentActionContext {
    case selection
    case department(DepartmentID)
    case conversation(DepartmentConversationID)
    case message(DepartmentConversationID, DepartmentMessageID)
    case delivery(DepartmentDeliveryAddress)
}

/// 保留使用者在選單上看到的對象，點擊時沿用同一個收件者及訊息。
struct DepartmentDeliveryMenuChoice {
    let address: DepartmentDeliveryAddress
}
