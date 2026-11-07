import AppKit

/// 選單項目帶的資料：要對哪個 Workspace 的哪個 SSH 項目、用哪種方式開。
struct SSHMenuSelection: Equatable {
    let workspaceID: WorkspaceID
    let entryID: SSHEntry.ID
    var mode: SSHOpenMode = .jumpOrOpen
}

/// 填入 SSH 選單的內容（spec 5.5）。`⌥⌘S` 彈出的選單與「終端機 › SSH 連線」子選單共用。
@MainActor
enum SSHMenuBuilder {
    /// - Parameters:
    ///   - entries: 目前 Workspace 的所有 SSH 項目。
    ///   - activePaneEntry: 作用中窗格所屬的項目；是未保存項目時才能保存。
    ///   - target: 所有項目的 action 都送給它（`MainWindowController`）。
    static func fill(
        _ menu: NSMenu, workspaceID: WorkspaceID?, entries: [SSHEntry], activePaneEntry: SSHEntry?, target: AnyObject
    ) {
        menu.removeAllItems()
        // 啟用狀態由這裡決定，不交給 target 驗證：選單項目是否可用只取決於傳進來的狀態。
        menu.autoenablesItems = false
        let hasWorkspace = workspaceID != nil
        if entries.isEmpty {
            menu.addItem(disabledItem("這個 Workspace 還沒有 SSH 連線"))
        }
        if let workspaceID {
            for entry in entries {
                menu.addItem(openItem(for: entry, in: workspaceID, mode: .jumpOrOpen, target: target))
                menu.addItem(openItem(for: entry, in: workspaceID, mode: .openAnother, target: target))
            }
        }
        menu.addItem(.separator())
        let save = item("保存目前窗格的連線", #selector(MainWindowController.saveActivePaneSSH(_:)), target)
        save.isEnabled = activePaneEntry.map { !$0.isSaved } ?? false
        menu.addItem(save)
        let new = item("新增 SSH 連線…", #selector(MainWindowController.newSSHConnection(_:)), target)
        new.isEnabled = hasWorkspace
        menu.addItem(new)
        let saved = entries.filter(\.isSaved)
        menu.addItem(managementItem(
            "編輯", action: #selector(MainWindowController.editSSHConnection(_:)), saved: saved,
            workspaceID: workspaceID, target: target))
        menu.addItem(managementItem(
            "刪除", action: #selector(MainWindowController.deleteSSHConnection(_:)), saved: saved,
            workspaceID: workspaceID, target: target))
    }

    /// 按住 ⌥ 時，同一位置的替代項取代原項目，改成「再開一個區塊」。
    private static func openItem(
        for entry: SSHEntry, in workspaceID: WorkspaceID, mode: SSHOpenMode, target: AnyObject
    ) -> NSMenuItem {
        let isAlternate = mode == .openAnother
        let menuItem = item(
            isAlternate ? "再開一個區塊：\(entry.name)" : entry.name,
            #selector(MainWindowController.openSSHMenuItem(_:)), target)
        menuItem.representedObject = SSHMenuSelection(workspaceID: workspaceID, entryID: entry.id, mode: mode)
        if isAlternate {
            menuItem.keyEquivalentModifierMask = [.option]
            menuItem.isAlternate = true
        }
        return menuItem
    }

    /// 「編輯」「刪除」只列保存的項目：未保存的項目不在清單裡，沒有東西可改或刪。
    private static func managementItem(
        _ title: String, action: Selector, saved: [SSHEntry], workspaceID: WorkspaceID?, target: AnyObject
    ) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        if let workspaceID {
            for entry in saved {
                let child = item(entry.name, action, target)
                child.representedObject = SSHMenuSelection(workspaceID: workspaceID, entryID: entry.id)
                submenu.addItem(child)
            }
        }
        parent.submenu = submenu
        parent.isEnabled = !submenu.items.isEmpty
        return parent
    }

    private static func item(_ title: String, _ action: Selector, _ target: AnyObject) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = target
        return menuItem
    }

    private static func disabledItem(_ title: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menuItem.isEnabled = false
        return menuItem
    }
}
