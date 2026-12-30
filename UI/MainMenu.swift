import AppKit

/// 以程式碼建立主選單（不使用 Storyboard / XIB）。
///
/// Workspace、終端機選單的 action 送往 responder chain，由 `MainWindowController` 處理。
/// ⌘ 組合鍵會先由選單處理，所以這裡的快捷鍵優先於 Ghostty 設定檔中的同名 keybind；
/// 選單沒有綁定的組合鍵仍會送進終端機，由 libghostty 處理（例如 ⌘K 清除畫面）。
enum MainMenu {
    /// 只建立選單，不改動 App 的全域狀態（測試會反覆呼叫）；裝到 App 上用 `install(on:)`。
    @MainActor
    static func make() -> NSMenu {
        makeMenus().main
    }

    /// 裝上主選單，並把視窗、說明選單交給 App，讓系統自動補上視窗清單與說明搜尋。
    @MainActor
    static func install(on app: NSApplication) {
        let menus = makeMenus()
        app.mainMenu = menus.main
        app.windowsMenu = menus.window
        app.helpMenu = menus.help
    }

    @MainActor
    private static func makeMenus() -> (main: NSMenu, window: NSMenu, help: NSMenu) {
        let mainMenu = NSMenu()
        mainMenu.addItem(submenuItem(makeApplicationMenu()))
        mainMenu.addItem(submenuItem(makeWorkspaceMenu()))
        mainMenu.addItem(submenuItem(makeTaskMenu()))
        mainMenu.addItem(submenuItem(makeEditMenu()))
        mainMenu.addItem(submenuItem(makeTerminalMenu()))
        mainMenu.addItem(submenuItem(makeViewMenu()))
        mainMenu.addItem(submenuItem(makeBotMenu()))
        let windowMenu = makeWindowMenu()
        mainMenu.addItem(submenuItem(windowMenu))
        let helpMenu = makeHelpMenu()
        mainMenu.addItem(submenuItem(helpMenu))
        return (mainMenu, windowMenu, helpMenu)
    }

    @MainActor
    private static func makeApplicationMenu() -> NSMenu {
        let appName = ProcessInfo.processInfo.processName
        let menu = NSMenu(title: appName)
        menu.addItem(withTitle: "關於 \(appName)",
                     action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(item("設定…", #selector(MainWindowController.showSettings(_:)), ","))
        menu.addItem(.separator())
        menu.addItem(withTitle: "隱藏 \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        menu.addItem(item("隱藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(withTitle: "顯示全部", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "結束 \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    @MainActor
    private static func makeWorkspaceMenu() -> NSMenu {
        let menu = NSMenu(title: "Workspace")
        menu.addItem(item("新增 Workspace…", #selector(MainWindowController.newWorkspace(_:)), "n"))
        menu.addItem(item("重新命名…", #selector(MainWindowController.renameWorkspace(_:)), "r", [.command, .shift]))
        menu.addItem(item("Workspace 設定…", #selector(MainWindowController.editWorkspaceSettings(_:)), "i"))
        menu.addItem(.separator())
        menu.addItem(item("從 Project 開啟…", #selector(MainWindowController.openFromProject(_:)), "o",
                          [.command, .shift]))
        menu.addItem(item("從 Worktree 開啟…", #selector(MainWindowController.openFromWorktree(_:)), "o",
                          [.command, .option]))
        menu.addItem(item("快速跳轉…", #selector(MainWindowController.presentQuickJump(_:)), "p"))
        menu.addItem(item("移到 Workspace 清單", #selector(MainWindowController.focusWorkspaceList(_:)), "l",
                          [.command, .shift]))
        menu.addItem(item("展開／收合目前的群組", #selector(MainWindowController.toggleSelectedGroup(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item("上一個 Workspace", #selector(MainWindowController.selectPreviousWorkspace(_:)), "[",
                          [.command, .control]))
        menu.addItem(item("下一個 Workspace", #selector(MainWindowController.selectNextWorkspace(_:)), "]",
                          [.command, .control]))
        for number in 1...9 {
            let switchItem = item("切換到 Workspace \(number)",
                                  #selector(MainWindowController.selectWorkspaceByNumber(_:)), "\(number)")
            switchItem.tag = number
            menu.addItem(switchItem)
        }
        menu.addItem(item("跳到下一個需要注意的終端機", #selector(MainWindowController.jumpToAttention(_:)), "u",
                          [.command, .shift]))
        menu.addItem(item("顯示需要注意清單", #selector(MainWindowController.showAttentionMenu(_:)), "u",
                          [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("重新啟動已結束的終端機", #selector(MainWindowController.restartStoppedSessions(_:)), ""))
        menu.addItem(item("關閉 Workspace（結束其中的終端機）",
                          #selector(MainWindowController.closeWorkspace(_:)), "w", [.command, .shift]))
        menu.addItem(item("刪除 Workspace…", #selector(MainWindowController.deleteWorkspace(_:)), ""))
        return menu
    }

    /// 任務的動作都作用在目前選取的 Workspace 的任務，啟用條件與任務列按鈕相同（見 `MainWindowController.validateMenuItem`）。
    @MainActor
    private static func makeTaskMenu() -> NSMenu {
        let menu = NSMenu(title: "任務")
        menu.addItem(item("新任務…", #selector(MainWindowController.newTask(_:)), "n", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("審閱變更", #selector(MainWindowController.toggleReview(_:)), "r", [.command, .option]))
        menu.addItem(item("貼上審閱意見", #selector(MainWindowController.pasteReviewFeedback(_:)), ""))
        // 標題依狀態在「執行檢查」與「停止檢查」之間切換（`validateMenuItem`）。
        menu.addItem(item("執行檢查", #selector(MainWindowController.toggleTaskCheck(_:)), "k", [.command, .option]))
        menu.addItem(item("編輯檢查…", #selector(MainWindowController.editTaskChecks(_:)), ""))
        menu.addItem(item("Worktree 初始化…", #selector(MainWindowController.editWorktreeSetup(_:)), ""))
        menu.addItem(item("合併…", #selector(MainWindowController.mergeSelectedTask(_:)), "m", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("重試清理", #selector(MainWindowController.retrySelectedTaskCleanup(_:)), ""))
        menu.addItem(item("丟棄任務…", #selector(MainWindowController.discardSelectedTask(_:)), ""))
        menu.addItem(item("只移除紀錄…", #selector(MainWindowController.forgetSelectedTask(_:)), ""))
        return menu
    }

    @MainActor
    private static func makeBotMenu() -> NSMenu {
        let menu = NSMenu(title: "Bot")
        menu.addItem(withTitle: "顯示或隱藏 Bot", action: #selector(MainWindowController.toggleBot(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "新增 Bot…", action: #selector(MainWindowController.newBot(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "編輯 Bot…", action: #selector(MainWindowController.editBot(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "修改記憶…", action: #selector(MainWindowController.editBotMemory(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "停止", action: #selector(MainWindowController.stopBot(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "刪除 Bot…", action: #selector(MainWindowController.deleteBot(_:)), keyEquivalent: "")
        for action in BotAction.allCases where !action.groupTitle.isEmpty {
            let item = menu.addItem(withTitle: action.groupTitle, action: #selector(MainWindowController.groupBotAction(_:)),
                                    keyEquivalent: "")
            item.representedObject = action
        }
        return menu
    }

    @MainActor
    private static func makeEditMenu() -> NSMenu {
        // action 送往 first responder（終端機 View），由它轉成 libghostty 的 binding action；
        // 「尋找」項目由終端機的容器 View 處理，沒有搜尋可導覽時項目會停用；
        // 「我的單」開著時「尋找…」（⌘F）改由主視窗接，焦點移到清單的搜尋框。
        let menu = NSMenu(title: "編輯")
        // `undo:`／`redo:` 由 AppKit 的文字欄與視窗實作，沒有公開宣告可以用 #selector。
        menu.addItem(item("還原", Selector(("undo:")), "z"))
        menu.addItem(item("重做", Selector(("redo:")), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(withTitle: "剪下", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "拷貝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "貼上", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "全選", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(.separator())
        menu.addItem(submenuItem(makeFindMenu()))
        return menu
    }

    @MainActor
    private static func makeFindMenu() -> NSMenu {
        let menu = NSMenu(title: "尋找")
        menu.addItem(item("尋找…", #selector(GhosttyTerminalContainerView.startSearch(_:)), "f"))
        menu.addItem(item("尋找下一個", #selector(GhosttyTerminalContainerView.findNext(_:)), "g"))
        menu.addItem(item("尋找上一個", #selector(GhosttyTerminalContainerView.findPrevious(_:)), "g",
                          [.command, .shift]))
        menu.addItem(item("使用所選範圍尋找", #selector(GhosttyTerminalContainerView.searchSelection(_:)), "e"))
        return menu
    }

    @MainActor
    private static func makeTerminalMenu() -> NSMenu {
        let menu = NSMenu(title: "終端機")
        menu.addItem(item("新增 Tab", #selector(MainWindowController.newTab(_:)), "t"))
        menu.addItem(item("上一個 Tab", #selector(MainWindowController.selectPreviousTab(_:)), "[", [.command, .shift]))
        menu.addItem(item("下一個 Tab", #selector(MainWindowController.selectNextTab(_:)), "]", [.command, .shift]))
        for number in 1...9 {
            let switchItem = item("切換到 Tab \(number)",
                                  #selector(MainWindowController.selectTabByNumber(_:)), "\(number)", .control)
            switchItem.tag = number
            menu.addItem(switchItem)
        }
        menu.addItem(item("重新命名 Tab…", #selector(MainWindowController.renameTab(_:)), ""))
        menu.addItem(item("關閉 Tab", #selector(MainWindowController.closeTab(_:)), "w", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("向右分割", #selector(MainWindowController.splitRight(_:)), "d"))
        menu.addItem(item("向下分割", #selector(MainWindowController.splitDown(_:)), "d", [.command, .shift]))
        menu.addItem(item("上一個窗格", #selector(MainWindowController.focusPreviousPane(_:)), "["))
        menu.addItem(item("下一個窗格", #selector(MainWindowController.focusNextPane(_:)), "]"))
        menu.addItem(submenuItem(makeDirectionMenu(
            title: "選擇窗格", itemTitle: "選擇%@方窗格",
            action: #selector(MainWindowController.focusPaneInDirection(_:)), modifiers: [.command, .option])))
        menu.addItem(submenuItem(makeDirectionMenu(
            title: "調整窗格大小", itemTitle: "分隔線往%@移",
            action: #selector(MainWindowController.resizePane(_:)), modifiers: [.command, .control])))
        menu.addItem(item("平均分配窗格大小", #selector(MainWindowController.equalizePanes(_:)), "=",
                          [.command, .control]))
        menu.addItem(item("放大窗格", #selector(MainWindowController.togglePaneZoom(_:)), "\r", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("關閉窗格", #selector(MainWindowController.closePane(_:)), "w"))
        menu.addItem(.separator())
        // ⌘↑／⌘↓ 由 Ghostty 處理，讓多行文字框保留移到文件開頭／結尾的按鍵。
        menu.addItem(item("跳到上一個提示列", #selector(MainWindowController.jumpToPreviousPrompt(_:)), ""))
        menu.addItem(item("跳到下一個提示列", #selector(MainWindowController.jumpToNextPrompt(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item("選擇 SSH 連線…", #selector(MainWindowController.presentSSHMenu(_:)), "s",
                          [.command, .option]))
        // 內容在選單打開時由 `MainWindowController` 填入（見 `attachSSHSubmenu`）。
        menu.addItem(submenuItem(NSMenu(title: "SSH 連線")))
        return menu
    }

    /// 上下左右四個項目，tag 為 `PaneDirection.allCases` 的索引；快捷鍵為方向鍵，與 Ghostty 預設相同。
    @MainActor
    private static func makeDirectionMenu(
        title: String, itemTitle: String, action: Selector, modifiers: NSEvent.ModifierFlags
    ) -> NSMenu {
        let menu = NSMenu(title: title)
        for (index, direction) in PaneDirection.allCases.enumerated() {
            let (name, key): (String, Int) = switch direction {
            case .up: ("上", NSUpArrowFunctionKey)
            case .down: ("下", NSDownArrowFunctionKey)
            case .left: ("左", NSLeftArrowFunctionKey)
            case .right: ("右", NSRightArrowFunctionKey)
            }
            let keyEquivalent = String(Character(UnicodeScalar(key)!))
            let menuItem = item(String(format: itemTitle, name), action, keyEquivalent, modifiers)
            menuItem.tag = index
            menu.addItem(menuItem)
        }
        return menu
    }

    @MainActor
    private static func makeViewMenu() -> NSMenu {
        let menu = NSMenu(title: "顯示方式")
        menu.addItem(item("顯示或隱藏 Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "b"))
        menu.addItem(item("顯示或隱藏 Inspector", #selector(MainWindowController.toggleInspectorPanel(_:)), "i",
                          [.command, .control]))
        menu.addItem(item("Git 歷史", #selector(MainWindowController.toggleGitHistory(_:)), "g", [.command, .option]))
        menu.addItem(submenuItem(makeGitLabMenu()))
        // ⌥⌘B 是 Git 歷史「收合／展開日誌欄」的快捷鍵，簡報用 ⌃⌘B。
        menu.addItem(item("顯示／隱藏簡報", #selector(MainWindowController.toggleTaskBrief(_:)), "b",
                          [.command, .control]))
        menu.addItem(.separator())
        menu.addItem(item("重新讀取用量", #selector(MainWindowController.refreshUsage(_:)), ""))
        menu.addItem(item("啟用 Claude 用量…", #selector(MainWindowController.connectClaudeUsage(_:)), ""))
        menu.addItem(.separator())
        for (index, mode) in AppearanceMode.allCases.enumerated() {
            let appearanceItem = item("外觀：\(mode.title)", #selector(MainWindowController.selectAppearance(_:)), "")
            appearanceItem.tag = index
            menu.addItem(appearanceItem)
        }
        menu.addItem(.separator())
        menu.addItem(item("Focus Mode（只顯示終端機）", #selector(MainWindowController.toggleFocusMode(_:)), "f",
                          [.command, .option]))
        return menu
    }

    /// 「我的單」的動作（spec 4.1）；啟用條件見 `MainWindowController.validateMenuItem`。
    /// 停用的項目仍會攔下同一個快捷鍵，所以清單關著時 ⌘R、⌘↩、⌥⌘C 也不會送進終端機。
    @MainActor
    private static func makeGitLabMenu() -> NSMenu {
        let menu = NSMenu(title: "我的單")
        menu.addItem(item("顯示或隱藏我的單", #selector(MainWindowController.toggleGitLab(_:)), "g",
                          [.command, .control]))
        // 和標題列「我的單」按鈕同一份選單（依 repo 列出未讀），從這裡叫出時貼在視窗右上。
        menu.addItem(item("有未讀的專案…", #selector(MainWindowController.showIssueProjectsMenu(_:)), ""))
        menu.addItem(item("重新整理", #selector(MainWindowController.refreshGitLab(_:)), "r"))
        menu.addItem(item("開任務…", #selector(MainWindowController.openIssueTask(_:)), ""))
        menu.addItem(item("交給 Bot…", #selector(MainWindowController.showIssueBotMenu(_:)), ""))
        menu.addItem(item("前往最近的交辦", #selector(MainWindowController.goToLatestIssueHandoff(_:)), ""))
        menu.addItem(item("在瀏覽器開啟", #selector(MainWindowController.openGitLabItemInBrowser(_:)), "\r"))
        menu.addItem(item("拷貝連結", #selector(MainWindowController.copyGitLabLink(_:)), ""))
        menu.addItem(item("拷貝成 prompt", #selector(MainWindowController.copyGitLabPrompt(_:)), "c",
                          [.command, .option]))
        // 無快捷鍵：⌘↩ 在輸入框裡是送出，不能再給這個項目。
        menu.addItem(item("新增留言…", #selector(MainWindowController.addIssueComment(_:)), ""))
        menu.addItem(item("套用 AI 草稿", #selector(MainWindowController.adoptIssueSuggestion(_:)), ""))
        menu.addItem(item("全部標為已讀", #selector(MainWindowController.markAllIssuesSeen(_:)), ""))
        // 勾選＝已關閉的單展開；和清單裡的「已關閉 N」子標題同一個開關。
        menu.addItem(item("顯示已關閉的單", #selector(MainWindowController.toggleClosedIssues(_:)), ""))
        menu.addItem(.separator())
        for filter in IssueListFilter.allCases {
            let filterItem = item(filter.title, #selector(MainWindowController.selectIssueListFilter(_:)), "")
            filterItem.tag = filter.rawValue
            menu.addItem(filterItem)
        }
        return menu
    }

    @MainActor
    private static func makeWindowMenu() -> NSMenu {
        let menu = NSMenu(title: "視窗")
        menu.addItem(withTitle: "縮到最小", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "縮放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        return menu
    }

    @MainActor
    private static func makeHelpMenu() -> NSMenu {
        let menu = NSMenu(title: "說明")
        menu.addItem(withTitle: "狀態與數字說明…", action: #selector(MainWindowController.showStatusLegend(_:)), keyEquivalent: "")
        return menu
    }

    @MainActor
    private static func item(
        _ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.keyEquivalentModifierMask = modifiers
        return menuItem
    }

    @MainActor
    private static func submenuItem(_ submenu: NSMenu) -> NSMenuItem {
        let menuItem = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        menuItem.submenu = submenu
        return menuItem
    }
}
