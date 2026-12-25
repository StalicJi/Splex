import AppKit

@MainActor
enum TerminalContextMenu {
    struct PaneCommand {
        let pane: PaneID
        let action: PaneHeaderAction
    }

    struct SessionCommand {
        weak var session: (any TerminalSession)?
        let command: TerminalCommand
    }

    static func make(
        for session: TerminalSession, pane: PaneID, in area: TerminalAreaView, request: TerminalContextMenuRequest
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        // 快捷鍵是右欄文字，按鍵仍由主選單與 Ghostty 處理。
        let paragraph = NSMutableParagraphStyle()
        let font = NSFont.menuFont(ofSize: 0)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let titleWidth = ("使用所選範圍尋找" as NSString).size(withAttributes: attributes).width
        let shortcutWidth = ("⇧⌘W" as NSString).size(withAttributes: attributes).width
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: ceil(titleWidth + shortcutWidth + 24))]

        func add(
            _ title: String, _ shortcut: String, action: Selector, value: Any, isEnabled: Bool = true
        ) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            if !shortcut.isEmpty {
                item.attributedTitle = NSAttributedString(
                    string: title + "\t" + shortcut, attributes: [.font: font, .paragraphStyle: paragraph])
            }
            item.target = area
            item.representedObject = value
            item.isEnabled = isEnabled
            menu.addItem(item)
        }

        func addCommand(_ title: String, _ shortcut: String, _ command: TerminalCommand) {
            add(title, shortcut, action: #selector(TerminalAreaView.performContextMenuCommand(_:)),
                value: SessionCommand(session: session, command: command),
                isEnabled: session.canPerform(command, selectionBeforeClick: request.hadSelection))
        }

        func addPaneAction(_ title: String, _ shortcut: String, action: PaneHeaderAction) {
            add(title, shortcut, action: #selector(TerminalAreaView.performContextMenuPaneAction(_:)),
                value: PaneCommand(pane: pane, action: action))
        }

        addCommand("拷貝", "⌘C", .copy)
        addCommand("貼上", "⌘V", .paste)
        addCommand("全選", "⌘A", .selectAll)
        menu.addItem(.separator())
        addCommand("尋找…", "⌘F", .startSearch)
        addCommand("使用所選範圍尋找", "⌘E", .searchSelection)

        if let link = request.link {
            menu.addItem(.separator())
            addCommand("開啟連結", "", .openLink(link))
        }

        menu.addItem(.separator())
        addPaneAction("向右分割", "⌘D", action: .splitRight)
        addPaneAction("向下分割", "⇧⌘D", action: .splitDown)
        menu.addItem(.separator())
        addCommand("清除畫面", "⌘K", .clearScreen)
        menu.addItem(.separator())
        addPaneAction("關閉窗格", "⌘W", action: .close)
        return menu
    }
}
