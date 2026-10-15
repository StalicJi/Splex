import AppKit

/// DevMux 主視窗：左側 Workspace Sidebar、右側 Workspace 內容。
///
/// 所有選單指令都在這裡處理（視窗 delegate 位於 responder chain 上），並轉給 `WorkspaceManager`
/// 或需要確認的 `WorkspaceActions`。UI 只依賴 `TerminalSession` 協定，不接觸終端機引擎。
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    private let manager: WorkspaceManager
    private let sidebar: WorkspaceSidebarViewController
    private let content: WorkspaceContentViewController
    /// 上次更新 Dock 時的需要注意數量，用來判斷是否有新的提示。
    private var lastAttentionCount = 0

    init(manager: WorkspaceManager) {
        self.manager = manager
        sidebar = WorkspaceSidebarViewController(manager: manager)
        content = WorkspaceContentViewController(manager: manager)

        let splitViewController = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 360
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(NSSplitViewItem(viewController: content))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = "DevMux"
        window.minSize = NSSize(width: 640, height: 360)
        window.isReleasedWhenClosed = false
        // DevMux 的 Tab 由 Workspace 管理，停用系統自動分頁。
        window.tabbingMode = .disallowed
        window.contentViewController = splitViewController
        // 設定 contentViewController 會把視窗縮成內容的最小尺寸，需重新指定預設大小；
        // 之後若有使用者調整過的大小，setFrameAutosaveName 會還原它。
        window.setContentSize(NSSize(width: 1180, height: 720))
        window.center()
        window.setFrameAutosaveName("DevMuxMainWindow")
        super.init(window: window)

        window.delegate = self
        sidebar.onActivateTerminal = { [weak self] in self?.content.focusActiveTerminal(force: true) }
        manager.onChange = { [weak self] change in self?.handle(change) }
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
                updateWindowTitle()
            }
        case .attention:
            sidebar.reload()
            content.reloadAttentionMarks()
            updateDockAttention()
        }
    }

    /// Dock 圖示顯示需要注意的數量；DevMux 在背景且有新的提示時跳動一次。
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
        updateWindowTitle()
    }

    /// 視窗標題顯示目前終端機的標題；Workspace 名稱已顯示在內容區標頭。
    private func updateWindowTitle() {
        window?.title = content.activeTerminalTitle ?? manager.selectedWorkspace?.name ?? "DevMux"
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
        switch menuItem.action {
        case #selector(renameWorkspace(_:)), #selector(deleteWorkspace(_:)), #selector(newTab(_:)),
             #selector(editWorkspaceSettings(_:)):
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
        case #selector(focusNextPane(_:)), #selector(focusPreviousPane(_:)), #selector(focusPaneInDirection(_:)),
             #selector(resizePane(_:)), #selector(equalizePanes(_:)):
            return (tab?.layout.paneIDs.count ?? 0) > 1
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
