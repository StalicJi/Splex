import AppKit

@MainActor
enum TerminalContextMenu {
    struct PaneCommand {
        let pane: PaneID
        let action: PaneHeaderAction
    }

    static func make(
        for terminal: GhosttyTerminalContainerView, pane: PaneID, in area: TerminalAreaView,
        link: TerminalLink?, hadSelection: Bool
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let surface = terminal.surfaceView

        // 快捷鍵是右欄文字，按鍵仍由主選單與 Ghostty 處理。
        let paragraph = NSMutableParagraphStyle()
        let font = NSFont.menuFont(ofSize: 0)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let titleWidth = ("使用所選範圍尋找" as NSString).size(withAttributes: attributes).width
        let shortcutWidth = ("⇧⌘W" as NSString).size(withAttributes: attributes).width
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: ceil(titleWidth + shortcutWidth + 24))]

        @discardableResult
        func add(
            _ title: String, _ shortcut: String = "", action: Selector, target: NSObject,
            requiresSelection: Bool = false
        ) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            if !shortcut.isEmpty {
                item.attributedTitle = NSAttributedString(
                    string: title + "\t" + shortcut, attributes: [.font: font, .paragraphStyle: paragraph])
            }
            item.target = target
            item.isEnabled = (!requiresSelection || hadSelection)
                && ((target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true)
            menu.addItem(item)
            return item
        }

        func addPaneAction(_ title: String, _ shortcut: String, action: PaneHeaderAction) {
            let item = add(title, shortcut, action: #selector(TerminalAreaView.performContextMenuPaneAction(_:)),
                           target: area)
            item.representedObject = PaneCommand(pane: pane, action: action)
        }

        add("拷貝", "⌘C", action: #selector(GhosttySurfaceView.copy(_:)), target: surface, requiresSelection: true)
        add("貼上", "⌘V", action: #selector(GhosttySurfaceView.paste(_:)), target: surface)
        add("全選", "⌘A", action: #selector(GhosttySurfaceView.selectAll(_:)), target: surface)
        menu.addItem(.separator())
        add("尋找…", "⌘F", action: #selector(GhosttyTerminalContainerView.startSearch(_:)), target: terminal)
        add("使用所選範圍尋找", "⌘E", action: #selector(GhosttyTerminalContainerView.searchSelection(_:)),
            target: terminal, requiresSelection: true)

        if let link {
            menu.addItem(.separator())
            let item = add("開啟連結", action: #selector(GhosttyTerminalContainerView.openContextLink(_:)), target: terminal)
            item.representedObject = link
        }

        menu.addItem(.separator())
        addPaneAction("向右分割", "⌘D", action: .splitRight)
        addPaneAction("向下分割", "⇧⌘D", action: .splitDown)
        menu.addItem(.separator())
        add("清除畫面", "⌘K", action: #selector(GhosttySurfaceView.clearScreen(_:)), target: surface)
        menu.addItem(.separator())
        addPaneAction("關閉窗格", "⌘W", action: .close)
        return menu
    }
}
