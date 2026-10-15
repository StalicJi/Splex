import AppKit

/// 右側內容區：Workspace 標頭、Tab 列與終端機區域。只顯示目前選取的 Workspace。
@MainActor
final class WorkspaceContentViewController: NSViewController {
    private let manager: WorkspaceManager

    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private lazy var restartAllButton = NSButton(
        title: "重新啟動已結束的終端機", target: self, action: #selector(restartStoppedSessions))
    private let tabStrip = TabStripView()
    private let terminalArea = TerminalAreaView()
    private let emptyStateLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var emptyStateButton = NSButton(title: "", target: self, action: #selector(emptyStateAction))

    /// Git branch 讀取結果的快取，避免每次重繪都讀檔。
    private var gitBranchCache: (directory: String, branch: String?)?

    init(manager: WorkspaceManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceContentViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        restartAllButton.bezelStyle = .rounded
        restartAllButton.controlSize = .small

        let titles = NSStackView(views: [titleLabel, detailLabel])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 1
        let header = NSStackView(views: [titles, restartAllButton])
        header.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        titles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        emptyStateLabel.alignment = .center
        emptyStateLabel.textColor = .secondaryLabelColor
        emptyStateButton.bezelStyle = .rounded
        let emptyState = NSStackView(views: [emptyStateLabel, emptyStateButton])
        emptyState.orientation = .vertical
        emptyState.spacing = 10
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        terminalArea.addSubview(emptyState)

        let root = NSStackView(views: [header, tabStrip, terminalArea])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .width
        root.setHuggingPriority(.defaultLow, for: .vertical)
        terminalArea.setContentHuggingPriority(.defaultLow, for: .vertical)
        NSLayoutConstraint.activate([
            emptyState.centerXAnchor.constraint(equalTo: terminalArea.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: terminalArea.centerYAnchor),
            emptyState.widthAnchor.constraint(lessThanOrEqualTo: terminalArea.widthAnchor, constant: -40),
        ])
        view = root

        tabStrip.onSelect = { [weak self] tabID in
            guard let self, let workspaceID = self.manager.selectedWorkspace?.id else { return }
            self.manager.selectTab(tabID, in: workspaceID)
            self.focusActiveTerminal(force: true)
        }
        tabStrip.onClose = { [weak self] tabID in
            guard let self, let window = self.view.window else { return }
            WorkspaceActions.closeTab(tabID, manager: self.manager, window: window)
        }
        tabStrip.onNewTab = { [weak self] in
            guard let self, let workspaceID = self.manager.selectedWorkspace?.id else { return }
            self.manager.newTab(in: workspaceID)
        }
        terminalArea.onDividerDrag = { [weak self] path, ratio in
            guard let self, let workspace = self.manager.selectedWorkspace, let tab = workspace.selectedTab else { return }
            self.manager.setSplitRatio(ratio, at: path, tab: tab.id, in: workspace.id)
        }
        terminalArea.onRestartPane = { [weak self] pane in
            guard let self, let workspaceID = self.manager.selectedWorkspace?.id else { return }
            self.manager.restartSession(in: pane, workspaceID: workspaceID)
            self.focusActiveTerminal(force: true)
        }
    }

    // MARK: - 重繪

    func reload() {
        guard let workspace = manager.selectedWorkspace else {
            showEmptyState(message: "還沒有任何 Workspace。", buttonTitle: "新增 Workspace…")
            titleLabel.stringValue = "DevMux"
            detailLabel.stringValue = ""
            restartAllButton.isHidden = true
            tabStrip.isHidden = true
            return
        }
        let tab = workspace.selectedTab
        reloadHeader(for: workspace, activeTab: tab)
        reloadTabStrip(for: workspace)

        if let tab {
            hideEmptyState()
            terminalArea.display(
                layout: tab.visibleLayout, panes: paneContents(of: tab, in: workspace), activePane: tab.activePaneID,
                isLive: { [manager] in manager.liveSession($0) != nil })
        } else {
            showEmptyState(message: "這個 Workspace 沒有開啟的終端機。", buttonTitle: "開啟終端機")
        }
        focusActiveTerminal(force: false)
    }

    /// 讓作用中的終端機取得鍵盤焦點。
    /// force 為 false 時，只在目前焦點本來就在終端機上（或沒有焦點）時移動，避免打斷 Sidebar 的鍵盤操作。
    func focusActiveTerminal(force: Bool) {
        guard let window = view.window, let target = terminalArea.activeTerminalView,
              window.firstResponder !== target else { return }
        let focusIsInTerminalArea = (window.firstResponder as? NSView)?.isDescendant(of: terminalArea) ?? true
        if force || focusIsInTerminalArea || window.firstResponder === window {
            window.makeFirstResponder(target)
        }
    }

    /// 只更新 Tab 列的「需要注意」標示，不重繪終端機區域，也不移動焦點。
    func reloadAttentionMarks() {
        guard let workspace = manager.selectedWorkspace else { return }
        reloadTabStrip(for: workspace)
    }

    /// 終端機區域的大小，調整分隔線時用來把點數換算成比例。
    var terminalAreaBounds: CGRect { terminalArea.bounds }

    /// 目前作用中終端機的標題（顯示在視窗副標題）。
    var activeTerminalTitle: String? {
        guard let workspace = manager.selectedWorkspace, let tab = workspace.selectedTab,
              let sessionID = tab.paneSessions[tab.activePaneID] else { return nil }
        return manager.liveSession(sessionID)?.title
    }

    // MARK: - 私有輔助

    private func reloadHeader(for workspace: WorkspaceModel, activeTab: TerminalTabModel?) {
        titleLabel.stringValue = workspace.name
        let directory = activeDirectory(in: workspace, tab: activeTab)
        var details = [(directory as NSString).abbreviatingWithTildeInPath]
        if let branch = gitBranch(for: directory) {
            details.append("⎇ \(branch)")
        }
        let running = manager.runningSessionCount(in: workspace.id)
        details.append("\(running) 個終端機執行中")
        if activeTab?.zoomedPaneID != nil {
            details.append("已放大窗格（⌘⇧↩ 還原）")
        }
        if let project = manager.project(workspace.projectID) {
            details.append("Project：\(project.name)")
        }
        detailLabel.stringValue = details.joined(separator: "  ·  ")
        restartAllButton.isHidden = !workspace.tabs.contains { tab in
            tab.paneSessions.values.contains { manager.liveSession($0) == nil }
        }
    }

    private func reloadTabStrip(for workspace: WorkspaceModel) {
        tabStrip.isHidden = workspace.tabs.count < 2
        let items = workspace.tabs.map { tab in
            TabStripView.Item(
                id: tab.id, title: title(of: tab, in: workspace),
                needsAttention: manager.tabNeedsAttention(tab.id, in: workspace.id))
        }
        tabStrip.update(items: items, selectedID: workspace.selectedTab?.id)
    }

    private func title(of tab: TerminalTabModel, in workspace: WorkspaceModel) -> String {
        guard let sessionID = tab.paneSessions[tab.activePaneID] else { return "終端機" }
        return manager.liveSession(sessionID)?.title ?? workspace.sessions[sessionID]?.lastTitle ?? "終端機"
    }

    private func paneContents(of tab: TerminalTabModel, in workspace: WorkspaceModel) -> [PaneID: PaneContent] {
        tab.paneSessions.mapValues { sessionID in
            if let session = manager.liveSession(sessionID) {
                return .live(sessionID, session)
            }
            return .stopped(workspace.sessions[sessionID])
        }
    }

    private func activeDirectory(in workspace: WorkspaceModel, tab: TerminalTabModel?) -> String {
        guard let tab, let sessionID = tab.paneSessions[tab.activePaneID] else { return workspace.workingDirectory }
        return manager.liveSession(sessionID)?.workingDirectory
            ?? workspace.sessions[sessionID]?.lastWorkingDirectory
            ?? workspace.workingDirectory
    }

    /// 回傳快取的 branch；目錄改變時在背景重新讀取，讀完再重繪標頭。
    private func gitBranch(for directory: String) -> String? {
        if let cache = gitBranchCache, cache.directory == directory {
            return cache.branch
        }
        gitBranchCache = (directory, nil)
        Task.detached(priority: .utility) { [weak self] in
            let branch = GitBranchReader.branch(at: directory)
            await MainActor.run {
                guard let self, self.gitBranchCache?.directory == directory, branch != nil else { return }
                self.gitBranchCache = (directory, branch)
                self.reload()
            }
        }
        return nil
    }

    private func showEmptyState(message: String, buttonTitle: String) {
        emptyStateLabel.stringValue = message
        emptyStateButton.title = buttonTitle
        emptyStateLabel.superview?.isHidden = false
        terminalArea.display(layout: nil, panes: [:], activePane: nil, isLive: { [manager] in
            manager.liveSession($0) != nil
        })
    }

    private func hideEmptyState() {
        emptyStateLabel.superview?.isHidden = true
    }

    @objc private func restartStoppedSessions() {
        guard let workspaceID = manager.selectedWorkspace?.id else { return }
        manager.restartStoppedSessions(in: workspaceID)
        focusActiveTerminal(force: true)
    }

    @objc private func emptyStateAction() {
        guard let window = view.window else { return }
        if let workspaceID = manager.selectedWorkspace?.id {
            manager.newTab(in: workspaceID)
            focusActiveTerminal(force: true)
        } else {
            WorkspaceActions.createWorkspace(manager: manager, window: window)
        }
    }
}
