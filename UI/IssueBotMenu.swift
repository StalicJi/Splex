import AppKit

/// 保留 mouseDown 的原事件供主視窗彈出選單，鍵盤與語音仍走按鈕的 action。
@MainActor
final class IssueBotButton: NSButton {
    private final class Cell: NSButtonCell {
        override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
            let offset: CGFloat = controlView.isFlipped ? -1.5 : 1.5
            super.drawInterior(withFrame: cellFrame.offsetBy(dx: 0, dy: offset), in: controlView)
        }
    }

    override class var cellClass: AnyClass? {
        get { Cell.self }
        set { }
    }

    private(set) var menuEvent: NSEvent?

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return super.mouseDown(with: event) }
        menuEvent = event
        defer { menuEvent = nil }
        sendAction(action, to: target)
    }
}

@MainActor
enum IssueBotMenu {
    struct Entry {
        let selection: BotSelection
        let name: String
        let project: ProjectModel

        var isGroup: Bool {
            if case .group = selection { return true }
            return false
        }
    }

    struct Choice {
        let selection: BotSelection
        let handoff: IssueHandoff
    }

    static func make(entries: [Entry], pending: Bool, item: GitLabItem, target: MainWindowController) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let font = NSFont.menuFont(ofSize: 0)
        func width(_ title: String) -> CGFloat { ceil((title as NSString).size(withAttributes: [.font: font]).width) }
        let nameWidth = entries.map { width($0.name) }.max() ?? 0
        let projectWidth = entries.map { width($0.project.name) }.max() ?? 0
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: nameWidth + 28 + projectWidth)]

        func addSection(_ title: String, entries: [Entry], handoff: IssueHandoff?) {
            guard !entries.isEmpty, let handoff else { return }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let header = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            header.attributedTitle = NSAttributedString(string: title, attributes: [.font: Typography.textEmphasized])
            for entry in entries {
                let option = NSMenuItem(title: entry.name, action: #selector(MainWindowController.chooseIssueBot(_:)), keyEquivalent: "")
                option.target = target
                option.representedObject = Choice(selection: entry.selection, handoff: handoff)
                option.attributedTitle = NSAttributedString(string: "\(entry.name)\t\(entry.project.name)",
                    attributes: [.font: font, .paragraphStyle: style])
                menu.addItem(option)
            }
        }

        addSection("小組（會開任務動手做）", entries: entries.filter(\.isGroup),
                   handoff: IssueHandoff.forBot(item, isGroup: true))
        addSection("單獨的 Bot（只能讀檔、回答）", entries: entries.filter { !$0.isGroup },
                   handoff: IssueHandoff.forBot(item, isGroup: false))
        if pending || entries.isEmpty {
            let status = pending ? "正在確認其他 Bot 的專案…" : "沒有負責這個專案的 Bot"
            menu.addItem(withTitle: status, action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "新增 Bot…", action: #selector(MainWindowController.newBot(_:)), keyEquivalent: "").target = target
        return menu
    }
}
