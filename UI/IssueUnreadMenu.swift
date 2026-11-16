import AppKit

/// 標題列「我的單」按鈕彈出的選單：開關清單、依 repo 列出未讀、全部標為已讀。
/// 每次按下才依目前的未讀與 Workspace 對應重建；內容由 `IssueUnreadMenuPlan` 算好，這裡只負責畫成選單項目。
@MainActor
final class IssueUnreadMenu: NSObject {
    var onToggleList: (() -> Void)?
    var onSelect: ((IssueUnreadMenuEntry) -> Void)?
    var onMarkAllSeen: (() -> Void)?

    private var entries: [IssueUnreadMenuEntry] = []

    func make(entries: [IssueUnreadMenuEntry], isListOpen: Bool) -> NSMenu {
        self.entries = entries
        let menu = NSMenu()
        // 項目自己決定能不能按；不讓系統沿 responder chain 去問 `validateMenuItem`（會替開關項目打勾）。
        menu.autoenablesItems = false
        menu.addItem(actionItem(isListOpen ? "關閉我的單" : "打開我的單", #selector(toggleList(_:)), isEnabled: true))
        menu.addItem(.separator())
        if entries.isEmpty {
            menu.addItem(Self.disabledItem("沒有未讀"))
        } else {
            menu.addItem(Self.sectionHeader("有未讀的專案"))
            entries.enumerated().forEach { menu.addItem(entryItem($1, index: $0)) }
        }
        menu.addItem(.separator())
        menu.addItem(actionItem("全部標為已讀", #selector(markAllSeen(_:)), isEnabled: !entries.isEmpty))
        return menu
    }

    /// 兩行：粗體 repo 名稱＋「新單 1 · 未讀留言 2」，下面是「GitLab · Workspace 名稱」或要去哪裡。
    private func entryItem(_ entry: IssueUnreadMenuEntry, index: Int) -> NSMenuItem {
        // 設了 attributedTitle 後 `title`（語音也念它）就是這兩行的純文字。
        let item = NSMenuItem(title: entry.title, action: #selector(select(_:)), keyEquivalent: "")
        let title = NSMutableAttributedString(string: entry.title, attributes: [.font: Typography.textEmphasized])
        title.append(NSAttributedString(string: "  \(entry.countText)\n", attributes: [
            .font: Typography.text, .foregroundColor: NSColor.labelColor,
        ]))
        title.append(NSAttributedString(string: entry.subtitle, attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        item.attributedTitle = title
        item.toolTip = entry.project.path
        item.target = self
        item.tag = index
        item.isEnabled = entry.target != .unavailable
        return item
    }

    private func actionItem(_ title: String, _ action: Selector, isEnabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = isEnabled
        return item
    }

    private static func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private static func sectionHeader(_ title: String) -> NSMenuItem {
        let header = disabledItem(title)
        header.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Typography.textEmphasized, .foregroundColor: NSColor.secondaryLabelColor,
        ])
        return header
    }

    @objc private func toggleList(_ sender: NSMenuItem) {
        onToggleList?()
    }

    @objc private func select(_ sender: NSMenuItem) {
        guard entries.indices.contains(sender.tag) else { return }
        onSelect?(entries[sender.tag])
    }

    @objc private func markAllSeen(_ sender: NSMenuItem) {
        onMarkAllSeen?()
    }
}
