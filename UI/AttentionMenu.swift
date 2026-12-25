import AppKit

/// 工具列「需要注意」的選單，集中查看各 Workspace 的終端機提示、任務與讀不到狀態的窗格。
///
/// 每次打開時才依當下的狀態重建。
@MainActor
final class AttentionMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    /// 點了某一筆時呼叫，由主視窗的 `reveal` 切過去並交出焦點；沒設定時只切到那個終端機。
    var onSelect: ((SessionID) -> Void)?
    var onSelectTask: ((AttentionInbox.TaskItem) -> Void)?

    private let manager: WorkspaceManager
    private let inbox: () -> AttentionInbox
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private let now: () -> Date

    init(
        manager: WorkspaceManager, inbox: @escaping () -> AttentionInbox = { AttentionInbox() },
        now: @escaping () -> Date = Date.init
    ) {
        self.manager = manager
        self.inbox = inbox
        self.now = now
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let notices = manager.attentionNotices
        let stillWaiting = manager.stillWaitingSessions
        let inbox = inbox()
        if notices.isEmpty && stillWaiting.isEmpty && inbox.isEmpty {
            menu.addItem(disabledItem("沒有需要注意的終端機"))
            menu.addItem(disabledItem("claude 在等你、回答完成、子代理失敗、長指令結束、響鈴或送出通知時會列在這裡"))
            menu.addItem(disabledItem("任務檢查失敗、等你審閱與讀不到狀態的窗格也會列在這裡"))
        }
        if !notices.isEmpty {
            menu.addItem(sectionHeader("新的（\(notices.count)）"))
            notices.forEach { menu.addItem(item(for: $0)) }
        }
        if !stillWaiting.isEmpty {
            menu.addItem(sectionHeader("看過、仍在等你（\(stillWaiting.count)）"))
            stillWaiting.forEach { sessionID in
                if let item = stillWaitingItem(for: sessionID) { menu.addItem(item) }
            }
        }
        if !inbox.tasks.isEmpty {
            menu.addItem(sectionHeader("任務（\(inbox.tasks.count)）"))
            for task in inbox.tasks {
                let detail = switch task.reason {
                case .failedCheck(let name): "檢查失敗：\(name)"
                case .awaitingReview: "等你審閱"
                }
                let heading = itemHeading(task.name, in: task.workspaceID)
                menu.addItem(makeItem(heading: heading, detail: detail, summary: detail, representedObject: task))
            }
        }
        if !inbox.unreadablePanes.isEmpty {
            menu.addItem(sectionHeader("讀不到狀態（\(inbox.unreadablePanes.count)）"))
            for pane in inbox.unreadablePanes {
                menu.addItem(makeItem(
                    sessionID: pane.sessionID, workspaceID: pane.workspaceID, detail: pane.reason, summary: pane.reason))
            }
        }
        menu.addItem(.separator())
        let jump = NSMenuItem(title: "跳到下一個需要注意的終端機", action: #selector(jumpToNext(_:)), keyEquivalent: "")
        jump.target = self
        jump.isEnabled = manager.nextAttentionTarget() != nil
        menu.addItem(jump)
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func sectionHeader(_ title: String) -> NSMenuItem {
        let header = disabledItem(title)
        header.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Typography.textEmphasized, .foregroundColor: NSColor.secondaryLabelColor,
        ])
        return header
    }

    /// 兩行：「Workspace · 終端機」，下面是「時間 · 提示內容」。
    private func item(for notice: AttentionNotice) -> NSMenuItem {
        makeItem(
            sessionID: notice.sessionID, workspaceID: notice.workspaceID,
            detail: "\(Self.timeFormatter.string(from: notice.receivedAt)) · \(notice.reason.summary)",
            summary: notice.reason.summary)
    }

    /// 第二行是「等待原因 · 已等 N 分鐘」；不足 1 分鐘寫「剛開始等」。
    private func stillWaitingItem(for sessionID: SessionID) -> NSMenuItem? {
        guard let waiting = manager.agentWaiting(for: sessionID),
              let workspaceID = manager.document.workspaces.first(where: { $0.sessions[sessionID] != nil })?.id
        else { return nil }
        let minutes = Int(now().timeIntervalSince(waiting.since) / 60)
        let duration = minutes >= 1 ? "已等 \(minutes) 分鐘" : "剛開始等"
        return makeItem(
            sessionID: sessionID, workspaceID: workspaceID,
            detail: "\(waiting.text) · \(duration)", summary: waiting.text)
    }

    private func makeItem(sessionID: SessionID, workspaceID: WorkspaceID, detail: String, summary: String) -> NSMenuItem {
        let heading = itemHeading(manager.title(ofSession: sessionID), in: workspaceID)
        return makeItem(heading: heading, detail: detail, summary: summary, representedObject: sessionID)
    }

    private func itemHeading(_ name: String, in workspaceID: WorkspaceID) -> String {
        "\(manager.workspace(workspaceID)?.name ?? "Splex") · \(name)"
    }

    private func makeItem(heading: String, detail: String, summary: String, representedObject: Any) -> NSMenuItem {
        let item = NSMenuItem(title: "\(heading)：\(summary)", action: #selector(reveal(_:)), keyEquivalent: "")
        let title = NSMutableAttributedString(string: heading + "\n", attributes: [.font: Typography.textEmphasized])
        title.append(NSAttributedString(string: detail, attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        item.attributedTitle = title
        item.target = self
        item.representedObject = representedObject
        return item
    }

    @objc private func jumpToNext(_ sender: NSMenuItem) {
        guard let target = manager.nextAttentionTarget() else { return }
        select(target)
    }

    @objc private func reveal(_ sender: NSMenuItem) {
        if let sessionID = sender.representedObject as? SessionID {
            select(sessionID)
        } else if let task = sender.representedObject as? AttentionInbox.TaskItem {
            onSelectTask?(task)
        }
    }

    private func select(_ sessionID: SessionID) {
        if let onSelect {
            onSelect(sessionID)
        } else {
            manager.revealSession(sessionID)
        }
    }
}
