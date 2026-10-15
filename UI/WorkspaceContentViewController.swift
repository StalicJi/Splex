import AppKit

/// 中央內容區：Tab 列、終端機區域與底部狀態列。只顯示目前選取的 Workspace。
///
/// 終端機是畫面主角，所以沒有獨立標頭：Workspace 名稱在工具列副標題，
/// branch 與目錄放在狀態列右側。Focus Mode 時隱藏狀態列，只有一個 Tab 時也隱藏 Tab 列。
@MainActor
final class WorkspaceContentViewController: NSViewController {
    private let manager: WorkspaceManager

    private let statusDot = NSImageView()
    private let statusTerminalLabel = NSTextField(labelWithString: "")
    private let zoomLabel = NSTextField(labelWithString: "已放大窗格（⌘⇧↩ 還原）")
    private let branchIcon = NSImageView()
    private let branchLabel = NSTextField(labelWithString: "")
    private lazy var branchGroup = NSStackView(views: [branchIcon, branchLabel])
    private let pathLabel = NSTextField(labelWithString: "")
    private lazy var restartAllButton = NSButton(
        title: "重新啟動已結束的終端機", target: self, action: #selector(restartStoppedSessions))
    private var statusBar = NSView()
    private let tabStrip = TabStripView()
    private let tabStripSeparator = WorkspaceContentViewController.separator()
    private let statusBarSeparator = WorkspaceContentViewController.separator()
    private let terminalArea = TerminalAreaView()
    private let emptyStateLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var emptyStateButton = NSButton(title: "", target: self, action: #selector(emptyStateAction))

    /// 目錄的 Git branch 讀取狀態。讀取中不顯示任何東西，避免先顯示錯的結果。
    private enum BranchLookup {
        case loading
        case resolved(String?)
    }

    private var branchCache: (directory: String, lookup: BranchLookup)?

    init(manager: WorkspaceManager, terminalBackground: NSColor? = nil) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
        terminalArea.paneBackground = terminalBackground
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceContentViewController 不支援從 Interface Builder 建立")
    }

    /// Focus Mode：隱藏狀態列；只有一個 Tab 時也隱藏 Tab 列。
    var isChromeHidden = false {
        didSet {
            guard isChromeHidden != oldValue else { return }
            reload()
        }
    }

    override func loadView() {
        statusBar = makeStatusBar()

        emptyStateLabel.alignment = .center
        emptyStateLabel.textColor = .secondaryLabelColor
        emptyStateButton.bezelStyle = .rounded
        let emptyState = NSStackView(views: [emptyStateLabel, emptyStateButton])
        emptyState.orientation = .vertical
        emptyState.spacing = Spacing.small
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        terminalArea.addSubview(emptyState)

        let root = NSStackView(views: [tabStrip, tabStripSeparator, terminalArea, statusBarSeparator, statusBar])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .width
        root.setHuggingPriority(.defaultLow, for: .vertical)
        terminalArea.setContentHuggingPriority(.defaultLow, for: .vertical)
        root.translatesAutoresizingMaskIntoConstraints = false

        // 視窗內容會延伸到半透明工具列底下，NSStackView 不會自己避開，
        // 所以上緣貼齊 safe area，Tab 列才不會被工具列蓋住。
        let container = NSView()
        container.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            emptyState.centerXAnchor.constraint(equalTo: terminalArea.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: terminalArea.centerYAnchor),
            emptyState.widthAnchor.constraint(lessThanOrEqualTo: terminalArea.widthAnchor, constant: -Spacing.section * 2),
        ])
        view = container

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
            setChrome(tabStripVisible: false, statusBarVisible: false)
            return
        }
        let tab = workspace.selectedTab
        reloadStatusBar(for: workspace, activeTab: tab)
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

    // MARK: - 狀態列

    /// 左側：作用中終端機的狀態與標題。右側：放大提示、branch、目錄、重新啟動按鈕。
    private func makeStatusBar() -> NSView {
        statusDot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        statusDot.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 7, weight: .regular)
        statusDot.setAccessibilityElement(false)
        branchIcon.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
        branchIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
        branchIcon.contentTintColor = .secondaryLabelColor
        branchIcon.setAccessibilityElement(false)
        branchGroup.spacing = Spacing.hairline
        branchGroup.setAccessibilityElement(true)
        branchGroup.setAccessibilityRole(.staticText)

        for label in [statusTerminalLabel, zoomLabel, branchLabel, pathLabel] {
            label.font = Typography.caption
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
        }
        zoomLabel.textColor = .tertiaryLabelColor
        pathLabel.textColor = .tertiaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        // 視窗變窄時依序讓出空間：目錄 → 終端機標題 → branch。
        pathLabel.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        statusTerminalLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 無邊框文字按鈕，高度與文字相同；有邊框的按鈕會把狀態列撐高。
        restartAllButton.isBordered = false
        restartAllButton.font = Typography.caption
        restartAllButton.contentTintColor = .controlAccentColor

        let leading = NSStackView(views: [statusDot, statusTerminalLabel])
        leading.spacing = Spacing.tight
        let trailing = NSStackView(views: [zoomLabel, branchGroup, pathLabel, restartAllButton])
        trailing.spacing = Spacing.small
        let bar = NSStackView(views: [leading, NSView(), trailing])
        bar.spacing = Spacing.small
        bar.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.gutter, bottom: 0, right: Spacing.gutter)
        // 固定高度：狀態列內容變動（例如出現重新啟動按鈕）時，終端機不會跟著重新調整大小。
        bar.heightAnchor.constraint(equalToConstant: Self.statusBarHeight).isActive = true
        return bar
    }

    private static let statusBarHeight: CGFloat = 24

    private static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private func setChrome(tabStripVisible: Bool, statusBarVisible: Bool) {
        tabStrip.isHidden = !tabStripVisible
        tabStripSeparator.isHidden = !tabStripVisible
        statusBar.isHidden = !statusBarVisible
        statusBarSeparator.isHidden = !statusBarVisible
    }

    private func reloadStatusBar(for workspace: WorkspaceModel, activeTab: TerminalTabModel?) {
        let activeSession = activeTab.flatMap { $0.paneSessions[$0.activePaneID] }
        let isRunning = activeSession.map { manager.liveSession($0) != nil } ?? false
        let state = isRunning ? "執行中" : "已結束"
        statusDot.isHidden = activeTab == nil
        statusDot.contentTintColor = isRunning ? .systemGreen : .tertiaryLabelColor
        statusTerminalLabel.stringValue = activeTab.map { "\(title(of: $0, in: workspace))  ·  \(state)" } ?? ""

        zoomLabel.isHidden = activeTab?.zoomedPaneID == nil
        let directory = activeDirectory(in: workspace, tab: activeTab)
        let branch = gitBranch(for: directory)
        branchGroup.isHidden = branch == nil
        branchLabel.stringValue = branch ?? ""
        branchGroup.setAccessibilityLabel(branch.map { "Branch：\($0)" })
        let path = (directory as NSString).abbreviatingWithTildeInPath
        pathLabel.stringValue = path
        pathLabel.toolTip = path
        restartAllButton.isHidden = !workspace.tabs.contains { tab in
            tab.paneSessions.values.contains { manager.liveSession($0) == nil }
        }
    }

    private func reloadTabStrip(for workspace: WorkspaceModel) {
        // 一律顯示，方便看出目前的 Tab 並用 ＋ 新增；Focus Mode 下只有一個 Tab 時才隱藏。
        setChrome(
            tabStripVisible: !(isChromeHidden && workspace.tabs.count < 2),
            statusBarVisible: !isChromeHidden)
        let items = workspace.tabs.map { tab in
            TabStripView.Item(
                id: tab.id, title: title(of: tab, in: workspace),
                needsAttention: manager.tabNeedsAttention(tab.id, in: workspace.id))
        }
        tabStrip.update(items: items, selectedID: workspace.selectedTab?.id)
    }

    // MARK: - 私有輔助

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

    /// 回傳 branch；不在 Git repository 內或還在讀取時回傳 nil。目錄改變時在背景重新讀取，讀完再重繪。
    private func gitBranch(for directory: String) -> String? {
        if let cache = branchCache, cache.directory == directory {
            if case .resolved(let branch) = cache.lookup { return branch }
            return nil
        }
        branchCache = (directory, .loading)
        Task.detached(priority: .utility) { [weak self] in
            let branch = GitBranchReader.branch(at: directory)
            await MainActor.run {
                guard let self, self.branchCache?.directory == directory else { return }
                self.branchCache = (directory, .resolved(branch))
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
