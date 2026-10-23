import AppKit

/// 工具列通知 icon 的選單：列出所有需要注意的終端機（新的在前），點一筆切到那個終端機。
///
/// 每次打開時才依目前的提示重建，不必跟著每次提示變化更新。
@MainActor
final class AttentionMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    /// 點了某一筆時呼叫，由主視窗的 `reveal` 切過去並交出焦點；沒設定時只切到那個終端機。
    var onSelect: ((SessionID) -> Void)?

    private let manager: WorkspaceManager
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    init(manager: WorkspaceManager) {
        self.manager = manager
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let notices = manager.attentionNotices
        guard !notices.isEmpty else {
            let empty = NSMenuItem(title: "沒有需要注意的終端機", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }
        notices.forEach { menu.addItem(item(for: $0)) }
    }

    /// 兩行：「Workspace · 終端機」，下面是「時間 · 提示內容」。
    private func item(for notice: AttentionNotice) -> NSMenuItem {
        let heading = "\(manager.workspace(notice.workspaceID)?.name ?? "Splex") · \(manager.title(ofSession: notice.sessionID))"
        let detail = "\(Self.timeFormatter.string(from: notice.receivedAt)) · \(notice.reason.summary)"
        let item = NSMenuItem(title: "\(heading)：\(notice.reason.summary)", action: #selector(reveal(_:)), keyEquivalent: "")
        let title = NSMutableAttributedString(string: heading + "\n", attributes: [.font: Typography.textEmphasized])
        title.append(NSAttributedString(string: detail, attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        item.attributedTitle = title
        item.target = self
        item.representedObject = notice.sessionID
        return item
    }

    @objc private func reveal(_ sender: NSMenuItem) {
        guard let sessionID = sender.representedObject as? SessionID else { return }
        if let onSelect {
            onSelect(sessionID)
        } else {
            manager.revealSession(sessionID)
        }
    }
}
