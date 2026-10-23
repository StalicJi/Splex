import AppKit

/// 右側 Inspector：目前 Workspace 的摘要與終端機名冊。預設收起，需要時再展開（⌃⌘I）。
///
/// 由上而下三張分組卡片（`InspectorGroupView`）：
/// 1. Workspace（沒有外部標題，名稱本身就是標題）：名稱、目錄、Branch／Project。
/// 2. TERMINALS 名冊：每個窗格一列，與 Sidebar 用同一個狀態欄位，作用中那列是無彩灰底；
///    需要注意的窗格第二行是通知內容。點一列就切換到那個窗格。
/// 3. 作用中窗格 · Tab N（`AgentSectionView`）：主對話與子代理，資料由 `AgentMonitor` 每 2 秒更新。
///
/// 名冊最多占 Inspector 高度的 `rosterMaximumShare`，超過時在卡片內捲動；作用中窗格卡片跟內容一樣高，
/// 超過剩下的高度時才在卡片內捲動，下方留白。內容多寡不影響視窗高度，視窗不會被撐到超出螢幕。
/// Inspector 窄於 `InspectorGroup.compactWidth` 時改用精簡版面（狀態欄位只有符號、Branch／Project 分兩行）。
@MainActor
final class InspectorViewController: NSViewController {
    private let manager: WorkspaceManager
    private let branches = GitBranchCache()
    /// 點名冊的一列時呼叫，主視窗接到共用的 `reveal`。
    var onRevealSession: ((SessionID) -> Void)?

    private let workspaceName = NSTextField(labelWithString: "—")
    private let workspaceDirectory = Typography.dataLabel()
    private let branchValue = Typography.dataLabel()
    private let projectValue = NSTextField(labelWithString: "—")
    private lazy var branchRow = keyValueRow("Branch", branchValue)
    private lazy var projectRow = keyValueRow("Project", projectValue)
    /// Branch 與 Project：寬的時候並排成一行，精簡版面時分兩行。
    private let locationRow = NSStackView()
    /// 分兩行時鍵名固定寬度，值才會從同一條線開始；並排時不需要。
    private var keyWidthConstraints: [NSLayoutConstraint] = []
    private let terminalCount = Typography.dataLabel()
    private let roster = NSStackView()
    private let agentSection = AgentSectionView()
    // Workspace 名稱本身就是標題，卡片外不另加區段名稱。
    private lazy var workspaceSection = NSStackView(views: [workspaceName, workspaceDirectory, locationRow])
    private lazy var workspaceGroup = InspectorGroupView(content: workspaceSection)
    private lazy var rosterScroll = VerticalScrollView(content: roster)
    private lazy var terminalsGroup = InspectorGroupView(
        title: "TERMINALS", accessory: terminalCount, contentInset: .rows, content: rosterScroll)
    /// Inspector 很窄時的精簡版面；寬度改變時（`viewDidLayout`）切換。
    private var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            applyCompact()
        }
    }
    /// 某個終端機目前的 Claude Code 狀態（來自 `AgentMonitor`）；預設都沒有。
    private let agentActivity: (SessionID) -> AgentActivity?
    static let rosterMaximumShare: CGFloat = 1.0 / 3
    /// 打開時的寬度，也是可以拖到的最寬。
    static let preferredWidth: CGFloat = 320

    init(manager: WorkspaceManager, agentActivity: @escaping (SessionID) -> AgentActivity? = { _ in nil }) {
        self.manager = manager
        self.agentActivity = agentActivity
        super.init(nibName: nil, bundle: nil)
        branches.onUpdate = { [weak self] in self?.reload() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("InspectorViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        workspaceName.font = Typography.textEmphasized
        workspaceName.lineBreakMode = .byTruncatingTail
        workspaceDirectory.lineBreakMode = .byTruncatingHead
        projectValue.font = Typography.text
        projectValue.lineBreakMode = .byTruncatingTail
        terminalCount.setContentHuggingPriority(.required, for: .horizontal)
        terminalCount.identifier = NSUserInterfaceItemIdentifier("inspectorTerminalCount")

        locationRow.setViews([branchRow, projectRow], in: .leading)
        workspaceSection.orientation = .vertical
        workspaceSection.alignment = .leading
        workspaceSection.spacing = Spacing.hairline
        workspaceSection.setCustomSpacing(Spacing.small, after: workspaceDirectory)
        workspaceGroup.setAccessibilityLabel("Workspace")

        roster.orientation = .vertical
        roster.alignment = .width
        roster.spacing = Spacing.hairline
        roster.setAccessibilityElement(true)
        roster.setAccessibilityRole(.list)
        roster.setAccessibilityLabel("終端機")

        rosterScroll.prefersContentHeight()

        let stack = NSStackView(views: [workspaceGroup, terminalsGroup, agentSection])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.distribution = .fill
        stack.spacing = Spacing.gutter
        stack.edgeInsets = NSEdgeInsets(
            top: Spacing.gutter, left: Spacing.gutter, bottom: Spacing.gutter, right: Spacing.gutter)
        // 垂直 NSStackView 的 .width 只讓子 View 彼此等寬，不保證撐滿；明確指定每一段的寬度。
        for section in stack.arrangedSubviews {
            section.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -Spacing.gutter * 2).isActive = true
        }
        for row in [workspaceName, workspaceDirectory] {
            row.widthAnchor.constraint(lessThanOrEqualTo: workspaceSection.widthAnchor).isActive = true
        }
        locationRow.widthAnchor.constraint(equalTo: workspaceSection.widthAnchor).isActive = true

        // 與 Sidebar 相同的側欄材質，左右兩側欄看起來是同一套。
        let background = NSVisualEffectView()
        background.material = .sidebar
        background.blendingMode = .behindWindow
        background.state = .followsWindowActiveState
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            // 視窗內容延伸到工具列底下，上緣貼齊 safe area 才不會被工具列蓋住。
            stack.topAnchor.constraint(equalTo: background.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            // 卡片跟內容一樣高，下方留白；內容再多也只用到 Inspector 的下緣。
            stack.bottomAnchor.constraint(lessThanOrEqualTo: background.bottomAnchor),
            rosterScroll.heightAnchor.constraint(
                lessThanOrEqualTo: background.heightAnchor, multiplier: Self.rosterMaximumShare),
        ])
        view = background
        view.setAccessibilityLabel("Inspector")
        applyCompact()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // 收起時寬度是 0，不算變窄。
        guard view.bounds.width > 0 else { return }
        isCompact = view.bounds.width < InspectorGroup.compactWidth
    }

    private func applyCompact() {
        workspaceGroup.isCompact = isCompact
        terminalsGroup.isCompact = isCompact
        agentSection.isCompact = isCompact
        locationRow.orientation = isCompact ? .vertical : .horizontal
        locationRow.alignment = isCompact ? .leading : .firstBaseline
        locationRow.distribution = isCompact ? .fill : .fillEqually
        locationRow.spacing = isCompact ? Spacing.hairline : Spacing.gutter
        keyWidthConstraints.forEach { $0.isActive = isCompact }
        for case let row as RosterRowView in roster.arrangedSubviews {
            row.isCompact = isCompact
        }
    }

    func reload() {
        guard isViewLoaded else { return }
        guard let workspace = manager.selectedWorkspace else {
            set(workspaceName, "—")
            set(workspaceDirectory, "")
            set(projectValue, "—")
            branchRow.isHidden = true
            terminalCount.stringValue = ""
            setRoster([])
            agentSection.isHidden = true
            return
        }
        set(workspaceName, workspace.name)
        let directory = manager.currentDirectory(in: workspace.id) ?? workspace.workingDirectory
        set(workspaceDirectory, (directory as NSString).abbreviatingWithTildeInPath)
        let branch = branches.branch(for: directory)
        branchRow.isHidden = branch == nil
        set(branchValue, branch ?? "")
        set(projectValue, manager.project(workspace.projectID)?.name ?? "未關聯")

        let entries = rosterEntries(of: workspace, workspaceDirectory: directory)
        let count = manager.sessionCounts(in: workspace.id)
        terminalCount.stringValue = count.text
        terminalCount.setAccessibilityLabel(count.spokenText)
        setRoster(entries)
        refreshAgents()
    }

    // MARK: - 作用中窗格

    /// 顯示作用中窗格的 Claude Code 狀態；`AgentMonitor` 每讀完一輪、切換窗格時呼叫。沒有 Workspace 時不顯示卡片。
    func refreshAgents() {
        guard isViewLoaded else { return }
        guard let workspace = manager.selectedWorkspace, let tab = workspace.selectedTab,
              let tabIndex = workspace.tabs.firstIndex(where: { $0.id == tab.id })
        else {
            agentSection.isHidden = true
            return
        }
        agentSection.isHidden = false
        let sessionID = tab.paneSessions[tab.activePaneID]
        let session = sessionID.flatMap { manager.liveSession($0) }
        let pane = AgentSectionView.PaneContext(
            tabNumber: tabIndex + 1, title: sessionID.map { paneTitle(of: $0, in: workspace) } ?? "終端機",
            codingAgent: session?.codingAgent)
        guard let sessionID, let agent = session?.codingAgent, AgentMonitor.monitoredAgents.contains(agent) else {
            agentSection.show(.notAgent, pane: pane, now: Date())
            return
        }
        agentSection.show(agentActivity(sessionID).map { .activity($0) } ?? .noActivity, pane: pane, now: Date())
    }

    /// 窗格標題，拿掉 AI CLI 加在前面的狀態符號（例如 Claude Code 工作中的 ◐）：
    /// 卡片已經用 icon 與狀態欄位表示，名冊也有狀態欄位，再顯示一次會變成兩個圖示。
    private func paneTitle(of sessionID: SessionID, in workspace: WorkspaceModel) -> String {
        let live = manager.liveSession(sessionID)
        let title = live?.title ?? workspace.sessions[sessionID]?.lastTitle ?? "終端機"
        return live?.codingAgent?.headerTitle(from: title) ?? title
    }

    // MARK: - 名冊

    fileprivate struct RosterEntry: Equatable {
        let pane: PaneID
        let sessionID: SessionID
        let tabNumber: Int
        let title: String
        let status: SessionStatus
        /// 需要注意時是通知內容；目錄與 Workspace 不同時是目錄；都不是時為 nil，這列只有一行。
        let detail: String?
        let isActive: Bool
    }

    private var entries: [RosterEntry] = []

    private func rosterEntries(of workspace: WorkspaceModel, workspaceDirectory: String) -> [RosterEntry] {
        let activePane = workspace.selectedTab?.activePaneID
        return workspace.tabs.enumerated().flatMap { index, tab in
            tab.layout.paneIDs.compactMap { pane -> RosterEntry? in
                guard let sessionID = tab.paneSessions[pane] else { return nil }
                let live = manager.liveSession(sessionID)
                let metadata = workspace.sessions[sessionID]
                let directory = live?.workingDirectory ?? metadata?.lastWorkingDirectory
                    ?? metadata?.configuration.workingDirectory ?? workspace.workingDirectory
                return RosterEntry(
                    pane: pane, sessionID: sessionID, tabNumber: index + 1,
                    title: paneTitle(of: sessionID, in: workspace),
                    status: manager.status(of: sessionID, in: workspace.id),
                    detail: manager.attention(for: sessionID)?.reason.summary
                        ?? (directory == workspaceDirectory ? nil : (directory as NSString).abbreviatingWithTildeInPath),
                    isActive: pane == activePane)
            }
        }
    }

    private func setRoster(_ newEntries: [RosterEntry]) {
        guard newEntries != entries else { return }
        entries = newEntries
        roster.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in newEntries {
            let row = RosterRowView(entry: entry)
            row.isCompact = isCompact
            row.onActivate = { [weak self] in self?.activate(entry) }
            roster.addArrangedSubview(row)
        }
    }

    /// 有接主視窗的 `reveal` 時交給它（離開審閱、交出焦點）；沒接時只切換作用中窗格。
    private func activate(_ entry: RosterEntry) {
        if let onRevealSession {
            onRevealSession(entry.sessionID)
        } else if let workspaceID = manager.selectedWorkspace?.id {
            manager.setActivePane(entry.pane, in: workspaceID)
        }
    }

    // MARK: - 版面輔助

    /// 值只顯示一行，過長時截斷；完整內容放在 tooltip。
    private func set(_ label: NSTextField, _ value: String) {
        label.stringValue = value
        label.toolTip = value.isEmpty ? nil : value
    }

    /// 「名稱　值」一行；分兩行時名稱固定寬度，值從同一條線開始（見 `applyCompact`）。
    private func keyValueRow(_ key: String, _ value: NSTextField) -> NSStackView {
        let keyLabel = NSTextField(labelWithString: key)
        keyLabel.font = Typography.text
        keyLabel.textColor = .secondaryLabelColor
        keyLabel.setContentHuggingPriority(.required, for: .horizontal)
        keyWidthConstraints.append(keyLabel.widthAnchor.constraint(equalToConstant: 52))
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [keyLabel, value])
        row.spacing = Spacing.small
        row.alignment = .firstBaseline
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.group)
        row.setAccessibilityLabel(key)
        return row
    }
}

/// 名冊的一列：狀態欄位、Tab 編號與標題；第二行是目錄或通知內容。可以點選或用 VoiceOver 按下。
/// 作用中的窗格是無彩灰底（與選取中的 Tab 相同），VoiceOver 念成已選取。
@MainActor
private final class RosterRowView: NSView {
    var onActivate: (() -> Void)?

    /// Inspector 很窄時狀態欄位只有符號。
    var isCompact = false {
        didSet { badge.style = isCompact ? .glyph : .full }
    }

    private let entry: InspectorViewController.RosterEntry
    private let badge = StatusBadge()

    init(entry: InspectorViewController.RosterEntry) {
        self.entry = entry
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = InspectorGroup.selectedRowCornerRadius
        badge.status = entry.status

        let number = Typography.dataLabel("\(entry.tabNumber)")
        number.setContentHuggingPriority(.required, for: .horizontal)
        let title = NSTextField(labelWithString: entry.title)
        title.font = entry.isActive ? Typography.textEmphasized : Typography.text
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let isNotice = entry.status == .waiting
        let detail = Typography.dataLabel(entry.detail ?? "")
        detail.font = isNotice ? Typography.text : Typography.data
        detail.textColor = isNotice ? .labelColor : .secondaryLabelColor
        detail.lineBreakMode = isNotice ? .byTruncatingTail : .byTruncatingHead
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.toolTip = entry.detail
        detail.isHidden = entry.detail == nil

        let firstLine = NSStackView(views: [number, title])
        firstLine.spacing = Spacing.tight
        let texts = NSStackView(views: [firstLine, detail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = Spacing.hairline
        let row = NSStackView(views: [badge, texts])
        row.alignment = .top
        row.spacing = Spacing.tight
        row.edgeInsets = NSEdgeInsets(top: Spacing.tight, left: 0, bottom: Spacing.tight, right: Spacing.tight)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        // 狀態欄位的符號自帶 4pt 內距，正好是灰底到符號的距離；卡片少給的 4pt（`ContentInset.rows`）
        // 讓符號仍與卡片標題對齊。
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            badge.centerYAnchor.constraint(equalTo: firstLine.centerYAnchor),
        ])
        for view in [badge, number, title, detail] as [NSView] {
            view.setAccessibilityElement(false)
        }
        toolTip = "切換到這個終端機"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RosterRowView 不支援從 Interface Builder 建立")
    }

    override var wantsUpdateLayer: Bool { true }

    /// 外觀改變時 AppKit 會再呼叫一次，灰底跟著換成新外觀的顏色。
    override func updateLayer() {
        layer?.backgroundColor = entry.isActive ? InspectorGroup.selectedRowBackground.cgColor : nil
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func isAccessibilitySelected() -> Bool { entry.isActive }

    override func accessibilityLabel() -> String? {
        ["Tab \(entry.tabNumber)", entry.title, entry.status.spokenName, entry.detail].compactMap { $0 }
            .joined(separator: "，")
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?()
        return true
    }
}
