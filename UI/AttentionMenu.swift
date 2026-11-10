import AppKit

/// 工具列「需要注意」的選單：分「新的」與「看過、仍在等你」兩段，點一筆切到那個終端機。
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

    private let now: () -> Date

    init(manager: WorkspaceManager, now: @escaping () -> Date = Date.init) {
        self.manager = manager
        self.now = now
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let notices = manager.attentionNotices
        let stillWaiting = manager.stillWaitingSessions
        if notices.isEmpty && stillWaiting.isEmpty {
            menu.addItem(disabledItem("沒有需要注意的終端機"))
            menu.addItem(disabledItem("claude 在等你、回答完成、子代理失敗、長指令結束、響鈴或送出通知時會列在這裡"))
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
        let heading = "\(manager.workspace(workspaceID)?.name ?? "Splex") · \(manager.title(ofSession: sessionID))"
        let item = NSMenuItem(title: "\(heading)：\(summary)", action: #selector(reveal(_:)), keyEquivalent: "")
        let title = NSMutableAttributedString(string: heading + "\n", attributes: [.font: Typography.textEmphasized])
        title.append(NSAttributedString(string: detail, attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        item.attributedTitle = title
        item.target = self
        item.representedObject = sessionID
        return item
    }

    @objc private func jumpToNext(_ sender: NSMenuItem) {
        guard let target = manager.nextAttentionTarget() else { return }
        select(target)
    }

    @objc private func reveal(_ sender: NSMenuItem) {
        guard let sessionID = sender.representedObject as? SessionID else { return }
        select(sessionID)
    }

    private func select(_ sessionID: SessionID) {
        if let onSelect {
            onSelect(sessionID)
        } else {
            manager.revealSession(sessionID)
        }
    }
}
