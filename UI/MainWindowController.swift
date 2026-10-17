import AppKit

/// Splex 主視窗：左側 Workspace Sidebar、中央 Workspace 內容、右側 Inspector（預設收起）。
///
/// 工具列：標題為目前的 Workspace；右側是分割選單與 Sidebar / Inspector 切換。
/// Focus Mode 收起 Sidebar、Inspector 與內容區的標頭和狀態列，只留終端機；結束時還原原本的狀態。
///
/// 所有選單指令都在這裡處理（視窗 delegate 位於 responder chain 上），並轉給 `WorkspaceManager`
/// 或需要確認的 `WorkspaceActions`。UI 只依賴 `TerminalSession` 協定，不接觸終端機引擎。
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, NSToolbarDelegate {
    private static let splitToolbarItem = NSToolbarItem.Identifier("Splex.split")
    private static let inspectorToolbarItem = NSToolbarItem.Identifier("Splex.inspector")
    static let gitHistoryToolbarItem = NSToolbarItem.Identifier("Splex.gitHistory")

    private let manager: WorkspaceManager
    private let sidebar: WorkspaceSidebarViewController
    private let content: WorkspaceContentViewController
    private let inspector: InspectorViewController
    /// 讀取 Agent Supervisor 快照：窗格標題列的子代理計數，以及在等你、子代理失敗的提示。
    private let supervisorMonitor: SupervisorMonitor
    private let sidebarItem: NSSplitViewItem
    private let inspectorItem: NSSplitViewItem
    /// 進入 Focus Mode 前 Sidebar 與 Inspector 是否收起；nil 表示不在 Focus Mode。
    private var stateBeforeFocusMode: (sidebarCollapsed: Bool, inspectorCollapsed: Bool)?
    /// 上次更新 Dock 時的需要注意數量，用來判斷是否有新的提示。
    private var lastAttentionCount = 0
    /// 工具列的 Git 歷史切換按鈕；開啟時呈現按下狀態。
    private let gitHistoryButton = NSButton()
    private lazy var settingsWindowController = SettingsWindowController()
    private var tabNumberShortcut: NumberKeyShortcut?

    /// `terminalTheme`：終端機主題的顏色；窗格區域跟著背景色，狀態欄位跟著 ANSI 色盤。
    /// `makeGitRepository`：Git 歷史檢視讀取 repo 的方式，測試時換成假的實作。
    /// `supervisorStore`：Agent Supervisor 快照的資料夾，測試時指向暫存目錄。
    init(
        manager: WorkspaceManager, terminalTheme: TerminalTheme = TerminalTheme(),
        makeGitRepository: @escaping (String) -> GitRepository = { GitCLIRepository(directory: $0) },
        supervisorStore: SupervisorSnapshotStore = .standard
    ) {
        self.manager = manager
        supervisorMonitor = SupervisorMonitor(manager: manager, store: supervisorStore)
        AppearanceMode.current.apply()
        StatusBadge.palette = terminalTheme.palette
        sidebar = WorkspaceSidebarViewController(manager: manager)
        content = WorkspaceContentViewController(
            manager: manager, terminalBackground: terminalTheme.background, makeGitRepository: makeGitRepository)
        inspector = InspectorViewController(manager: manager, supervisorStore: supervisorStore)

        let splitViewController = NSSplitViewController()
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        // 狀態欄位固定佔 52pt，再窄名稱與 branch 就放不下。
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 360
        // 系統的 inspector 項目需要 macOS 14，這裡用一般可收合的項目，預設收起。
        inspectorItem = NSSplitViewItem(viewController: inspector)
        inspectorItem.canCollapse = true
        inspectorItem.minimumThickness = 200
        inspectorItem.maximumThickness = 320
        inspectorItem.holdingPriority = .defaultLow + 10
        inspectorItem.isCollapsed = true
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(NSSplitViewItem(viewController: content))
        splitViewController.addSplitViewItem(inspectorItem)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
            // NSSplitViewController 會在內容頂端放工具列的模糊底層，預期內容延伸到工具列底下；
            // 少了 fullSizeContentView，那層模糊會落在內容區最上方並蓋住 Tab 列。
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.title = "Splex"
        window.minSize = NSSize(width: 640, height: 360)
        window.isReleasedWhenClosed = false
        // Splex 的 Tab 由 Workspace 管理，停用系統自動分頁。
        window.tabbingMode = .disallowed
        window.toolbarStyle = .unified
        window.contentViewController = splitViewController
        // 設定 contentViewController 會把視窗縮成內容的最小尺寸，需重新指定預設大小；
        // 之後若有使用者調整過的大小，setFrameAutosaveName 會還原它。
        window.setContentSize(NSSize(width: 1180, height: 720))
        window.center()
        window.setFrameAutosaveName("SplexMainWindow")
        super.init(window: window)

        window.delegate = self
        let toolbar = NSToolbar(identifier: "SplexMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        sidebar.onActivateTerminal = { [weak self] in self?.content.focusActiveTerminal(force: true) }
        content.onGitHistoryVisibilityChange = { [weak self] in self?.updateGitHistoryButton() }
        manager.onChange = { [weak self] change in self?.handle(change) }
        content.supervisorBadge = { [supervisorMonitor] in supervisorMonitor.badge(for: $0) }
        supervisorMonitor.onBadgesChange = { [weak self] in self?.content.reload() }
        supervisorMonitor.start()
        tabNumberShortcut = NumberKeyShortcut(window: window, modifier: .control) { [weak self] number in
            self?.selectTab(number: number)
        }
        reloadAll()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MainWindowController 不支援從 Interface Builder 建立")
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        content.focusActiveTerminal(force: true)
    }

    // MARK: - 資料變更

    private func handle(_ change: WorkspaceChange) {
        switch change {
        case .list:
            reloadAll()
        case .content(let id):
            sidebar.reload()
            if id == manager.selectedWorkspace?.id {
                content.reload()
                inspector.reload()
                updateWindowTitle()
            }
        case .attention:
            sidebar.reload()
            content.reloadAttentionMarks()
            inspector.reload()
            updateDockAttention()
        }
    }

    /// Dock 圖示顯示需要注意的數量；Splex 在背景且有新的提示時跳動一次。
    /// 同一個終端機重複響鈴不會增加數量，也就不會一直跳動。
    private func updateDockAttention() {
        let count = manager.attentionCount
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        if count > lastAttentionCount && !NSApp.isActive {
            NSApp.requestUserAttention(.informationalRequest)
        }
        lastAttentionCount = count
    }

    private func reloadAll() {
        sidebar.reload()
        content.reload()
        inspector.reload()
        updateWindowTitle()
    }

    /// 標題是目前的 Workspace（視窗標題說明內容，App 名稱已在選單列）；
    /// branch 與目錄在狀態列，終端機標題在 Tab 列，不在標題列重複。
    private func updateWindowTitle() {
        window?.title = manager.selectedWorkspace?.name ?? "Splex"
        window?.subtitle = ""
    }

    // MARK: - 版面：Sidebar、Inspector、Focus Mode

    var isSidebarVisible: Bool { !sidebarItem.isCollapsed }
    var isInspectorVisible: Bool { !inspectorItem.isCollapsed }
    var isFocusModeOn: Bool { stateBeforeFocusMode != nil }

    @objc func toggleInspectorPanel(_ sender: Any?) {
        inspectorItem.animator().isCollapsed.toggle()
        if isInspectorVisible {
            inspector.reload()
        }
    }

    /// ⇧⌘L：把焦點移到 Workspace 清單（不用 ⌘0，那是 Ghostty 的重設字型大小）。
    /// 在 Focus Mode 中先離開 Focus Mode，否則之後還原時 Sidebar 又會被收起；
    /// Sidebar 收起時直接展開（不加動畫，才能立即取得焦點）。
    @objc func focusWorkspaceList(_ sender: Any?) {
        if isFocusModeOn {
            toggleFocusMode(nil)
        }
        if sidebarItem.isCollapsed {
            sidebarItem.isCollapsed = false
        }
        sidebar.focusWorkspaceList()
    }

    @objc func openFromProject(_ sender: Any?) {
        sidebar.presentProjectsMenu()
    }

    @objc func openFromWorktree(_ sender: Any?) {
        sidebar.presentWorktreesMenu()
    }

    // MARK: - 外觀

    /// 選單項目的 tag 是 `AppearanceMode.allCases` 的索引。
    @objc func selectAppearance(_ sender: NSMenuItem) {
        guard AppearanceMode.allCases.indices.contains(sender.tag) else { return }
        AppearanceMode.select(AppearanceMode.allCases[sender.tag])
    }

    /// Splex › 設定…（⌘,）：外觀等 App 層級的設定。
    @objc func showSettings(_ sender: Any?) {
        settingsWindowController.showWindow(sender)
    }

    var settingsWindow: NSWindow? { settingsWindowController.window }

    /// 終端機主題改變時（例如切換淺色／深色後換了主題），窗格背景與狀態色跟著更新。
    func applyTerminalTheme(_ theme: TerminalTheme) {
        StatusBadge.palette = theme.palette
        content.terminalBackground = theme.background
    }

    // MARK: - Git 歷史

    var isGitHistoryVisible: Bool { content.isShowingGitHistory }

    /// ⇧⌘G：中央區塊在終端機與 Git 歷史之間切換；每個 Workspace 各自記住。
    @objc func toggleGitHistory(_ sender: Any?) {
        content.toggleGitHistory()
    }

    private func updateGitHistoryButton() {
        gitHistoryButton.state = content.isShowingGitHistory ? .on : .off
        gitHistoryButton.isEnabled = manager.selectedWorkspace != nil
    }

    /// Git 歷史開著時，作用在終端機上的指令停用：被蓋住的終端機看不到結果，也避免誤關。
    private static let terminalActions: Set<Selector> = [
        #selector(newTab(_:)), #selector(closeTab(_:)), #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)),
        #selector(splitRight(_:)), #selector(splitDown(_:)), #selector(focusNextPane(_:)),
        #selector(focusPreviousPane(_:)), #selector(focusPaneInDirection(_:)), #selector(resizePane(_:)),
        #selector(equalizePanes(_:)), #selector(togglePaneZoom(_:)), #selector(closePane(_:)),
    ]

    @objc func toggleFocusMode(_ sender: Any?) {
        if let previous = stateBeforeFocusMode {
            stateBeforeFocusMode = nil
            sidebarItem.animator().isCollapsed = previous.sidebarCollapsed
            inspectorItem.animator().isCollapsed = previous.inspectorCollapsed
            content.isChromeHidden = false
        } else {
            stateBeforeFocusMode = (sidebarItem.isCollapsed, inspectorItem.isCollapsed)
            sidebarItem.animator().isCollapsed = true
            inspectorItem.animator().isCollapsed = true
            content.isChromeHidden = true
        }
        content.focusActiveTerminal(force: true)
    }

    // MARK: - 工具列

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.splitToolbarItem, Self.gitHistoryToolbarItem,
         Self.inspectorToolbarItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case Self.splitToolbarItem:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "分割")
            item.label = "分割"
            item.toolTip = "分割窗格"
            let menu = NSMenu()
            menu.addItem(withTitle: "向右分割", action: #selector(splitRight(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "向下分割", action: #selector(splitDown(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "放大窗格", action: #selector(togglePaneZoom(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "平均分配窗格大小", action: #selector(equalizePanes(_:)), keyEquivalent: "")
            item.menu = menu
            item.showsIndicator = true
            return item
        case Self.gitHistoryToolbarItem:
            // 用可切換的按鈕當 View，開啟時呈現按下狀態；一般的工具列項目沒有選取狀態可顯示。
            gitHistoryButton.image = NSImage(
                systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: "Git 歷史")
            gitHistoryButton.setButtonType(.pushOnPushOff)
            gitHistoryButton.bezelStyle = .texturedRounded
            gitHistoryButton.target = self
            gitHistoryButton.action = #selector(toggleGitHistory(_:))
            gitHistoryButton.toolTip = "Git 歷史（⇧⌘G）"
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.view = gitHistoryButton
            item.label = "Git 歷史"
            updateGitHistoryButton()
            return item
        case Self.inspectorToolbarItem:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Inspector")
            item.label = "Inspector"
            item.toolTip = "顯示或隱藏 Inspector（⌃⌘I）"
            item.action = #selector(toggleInspectorPanel(_:))
            item.isBordered = true
            return item
        default:
            return nil
        }
    }

    // MARK: - 視窗

    /// 關閉主視窗等同結束 App；是否需要確認由 AppDelegate 統一處理。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    // MARK: - 選單指令：Workspace

    @objc func newWorkspace(_ sender: Any?) {
        guard let window else { return }
        WorkspaceActions.createWorkspace(manager: manager, window: window)
    }

    @objc func renameWorkspace(_ sender: Any?) {
        guard let window, let id = manager.selectedWorkspace?.id else { return }
        WorkspaceActions.renameWorkspace(id, manager: manager, window: window)
    }

    @objc func editWorkspaceSettings(_ sender: Any?) {
        guard let window, let id = manager.selectedWorkspace?.id else { return }
        WorkspaceActions.editSettings(id, manager: manager, window: window)
    }

    @objc func closeWorkspace(_ sender: Any?) {
        guard let window, let id = manager.selectedWorkspace?.id else { return }
        WorkspaceActions.closeWorkspaceSessions(id, manager: manager, window: window)
    }

    @objc func deleteWorkspace(_ sender: Any?) {
        guard let window, let id = manager.selectedWorkspace?.id else { return }
        WorkspaceActions.deleteWorkspace(id, manager: manager, window: window)
    }

    @objc func selectNextWorkspace(_ sender: Any?) {
        manager.selectAdjacentWorkspace(offset: 1)
    }

    @objc func selectPreviousWorkspace(_ sender: Any?) {
        manager.selectAdjacentWorkspace(offset: -1)
    }

    /// 選單項目的 tag 為 1~9。
    @objc func selectWorkspaceByNumber(_ sender: NSMenuItem) {
        manager.selectWorkspace(atIndex: sender.tag - 1)
        content.focusActiveTerminal(force: true)
    }

    @objc func jumpToAttention(_ sender: Any?) {
        guard manager.jumpToLatestAttention() else { return }
        // 要處理的是終端機，Git 歷史開著就先收起來。
        content.setGitHistoryVisible(false)
        content.focusActiveTerminal(force: true)
    }

    @objc func restartStoppedSessions(_ sender: Any?) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.restartStoppedSessions(in: id)
        content.focusActiveTerminal(force: true)
    }

    // MARK: - 選單指令：Tab / Pane

    @objc func newTab(_ sender: Any?) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.newTab(in: id)
        content.focusActiveTerminal(force: true)
    }

    @objc func closeTab(_ sender: Any?) {
        guard let window, let tabID = manager.selectedWorkspace?.selectedTab?.id else { return }
        WorkspaceActions.closeTab(tabID, manager: manager, window: window)
    }

    @objc func selectNextTab(_ sender: Any?) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.selectAdjacentTab(offset: 1, in: id)
        content.focusActiveTerminal(force: true)
    }

    @objc func selectPreviousTab(_ sender: Any?) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.selectAdjacentTab(offset: -1, in: id)
        content.focusActiveTerminal(force: true)
    }

    /// 選單項目的 tag 為 1~9。快捷鍵平常由 `NumberKeyShortcut` 先處理，這裡是從選單點選的情況。
    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        selectTab(number: sender.tag)
    }

    private func selectTab(number: Int) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.selectTab(atIndex: number - 1, in: id)
        content.focusActiveTerminal(force: true)
    }

    @objc func splitRight(_ sender: Any?) {
        split(.right)
    }

    @objc func splitDown(_ sender: Any?) {
        split(.down)
    }

    @objc func focusNextPane(_ sender: Any?) {
        focusPane(.next)
    }

    @objc func focusPreviousPane(_ sender: Any?) {
        focusPane(.previous)
    }

    /// 選單項目的 tag 為 `PaneDirection.allCases` 的索引。
    @objc func focusPaneInDirection(_ sender: NSMenuItem) {
        guard let direction = Self.direction(fromTag: sender.tag) else { return }
        focusPane(.direction(direction))
    }

    /// 選單項目的 tag 為 `PaneDirection.allCases` 的索引；每次移動與 Ghostty 預設 keybind 相同的 10 點。
    @objc func resizePane(_ sender: NSMenuItem) {
        guard let id = manager.selectedWorkspace?.id, let direction = Self.direction(fromTag: sender.tag) else { return }
        manager.resizeSplit(direction, by: 10, in: content.terminalAreaBounds, workspaceID: id)
    }

    @objc func equalizePanes(_ sender: Any?) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.equalizeSplits(in: id)
    }

    @objc func togglePaneZoom(_ sender: Any?) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.toggleZoom(in: id)
        content.focusActiveTerminal(force: true)
    }

    @objc func closePane(_ sender: Any?) {
        guard let window, let pane = manager.selectedWorkspace?.selectedTab?.activePaneID else { return }
        WorkspaceActions.closePane(pane, manager: manager, window: window)
    }

    private func split(_ placement: SplitPlacement) {
        guard let workspace = manager.selectedWorkspace, let pane = workspace.selectedTab?.activePaneID else { return }
        manager.split(pane, placement: placement, in: workspace.id)
        content.focusActiveTerminal(force: true)
    }

    private static func direction(fromTag tag: Int) -> PaneDirection? {
        PaneDirection.allCases.indices.contains(tag) ? PaneDirection.allCases[tag] : nil
    }

    private func focusPane(_ target: PaneFocusTarget) {
        guard let id = manager.selectedWorkspace?.id else { return }
        manager.focusAdjacentPane(target, in: id)
        content.focusActiveTerminal(force: true)
    }

    // MARK: - 選單啟用狀態

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let workspace = manager.selectedWorkspace
        let tab = workspace?.selectedTab
        if content.isShowingGitHistory, let action = menuItem.action, Self.terminalActions.contains(action) {
            return false
        }
        switch menuItem.action {
        case #selector(renameWorkspace(_:)), #selector(deleteWorkspace(_:)), #selector(newTab(_:)),
             #selector(editWorkspaceSettings(_:)), #selector(openFromWorktree(_:)):
            return workspace != nil
        case #selector(closeWorkspace(_:)):
            return workspace.map { manager.runningSessionCount(in: $0.id) > 0 } ?? false
        case #selector(selectNextWorkspace(_:)), #selector(selectPreviousWorkspace(_:)):
            return manager.workspaces.count > 1
        case #selector(selectWorkspaceByNumber(_:)):
            return manager.workspaces.indices.contains(menuItem.tag - 1)
        case #selector(jumpToAttention(_:)):
            return manager.attentionCount > 0
        case #selector(restartStoppedSessions(_:)):
            return workspace.map { workspace in
                workspace.tabs.contains { $0.paneSessions.values.contains { manager.liveSession($0) == nil } }
            } ?? false
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)):
            return (workspace?.tabs.count ?? 0) > 1
        case #selector(selectTabByNumber(_:)):
            return workspace?.tabs.indices.contains(menuItem.tag - 1) ?? false
        case #selector(focusNextPane(_:)), #selector(focusPreviousPane(_:)), #selector(focusPaneInDirection(_:)),
             #selector(resizePane(_:)), #selector(equalizePanes(_:)):
            return (tab?.layout.paneIDs.count ?? 0) > 1
        case #selector(toggleInspectorPanel(_:)):
            menuItem.state = isInspectorVisible ? .on : .off
            return !isFocusModeOn
        case #selector(selectAppearance(_:)):
            menuItem.state = AppearanceMode.allCases.indices.contains(menuItem.tag)
                && AppearanceMode.allCases[menuItem.tag] == AppearanceMode.current ? .on : .off
            return true
        case #selector(toggleGitHistory(_:)):
            menuItem.state = content.isShowingGitHistory ? .on : .off
            return workspace != nil
        case #selector(toggleFocusMode(_:)):
            menuItem.state = isFocusModeOn ? .on : .off
            return true
        case #selector(togglePaneZoom(_:)):
            menuItem.state = tab?.zoomedPaneID != nil ? .on : .off
            return (tab?.layout.paneIDs.count ?? 0) > 1
        case #selector(closeTab(_:)), #selector(closePane(_:)):
            return tab != nil
        case #selector(splitRight(_:)), #selector(splitDown(_:)):
            return tab.flatMap { $0.paneSessions[$0.activePaneID] }.map { manager.liveSession($0) != nil } ?? false
        default:
            return true
        }
    }
}
