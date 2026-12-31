import AppKit

/// 右側 Inspector：目前 Workspace 的待處理事項、待確認草稿與 AI 窗格。預設收起（⌃⌘I）。
@MainActor
final class InspectorViewController: NSViewController {
    private let manager: WorkspaceManager
    var onRevealSession: ((SessionID) -> Void)?
    var onRevealChecks: ((TaskID) -> Void)?
    var onRevealDraft: ((IssueCommentTarget) -> Void)?
    var failedCheck: ((WorkspaceID) -> (TaskID, TaskCheckSummary)?)?
    var readyDrafts: ((WorkspaceModel) -> [GitLabItem])?

    private weak var workspaceColumn: NSView?
    private var discussionInspector: BotDiscussionInspector?
    private var botInspector: BotInspectorView?
    private(set) var botWorkPanel: BotWorkPanel?

    private let workbench = AgentWorkbenchView()
    private let attention = InspectorActionListView(title: "待你處理")
    private let drafts = InspectorActionListView(title: "待確認草稿")
    private let actionColumn = NSStackView()
    private lazy var actionScroll = VerticalScrollView(content: actionColumn)
    /// 收起時略過的更新；展開後第一次顯示時把作用中窗格的卡片捲出來。
    private var skippedWhileCollapsed = false
    /// 已排定「展開後補上略過的更新」，同一次展開只排一次。
    private var isCatchUpScheduled = false
    /// 某個終端機目前的 AI CLI 狀態（來自 `AgentMonitor`）；預設都沒有。
    private let agentActivity: (SessionID) -> AgentActivity?
    /// 打開時的寬度，也是可以拖到的最寬。
    static let preferredWidth: CGFloat = 320

    init(manager: WorkspaceManager, agentActivity: @escaping (SessionID) -> AgentActivity? = { _ in nil }) {
        self.manager = manager
        self.agentActivity = agentActivity
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("InspectorViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        workbench.onReveal = { [weak self] in self?.reveal($0) }
        workbench.showsDetails = false
        attention.onSelect = { [weak self] in self?.select($0) }
        drafts.onSelect = { [weak self] in self?.select($0) }
        actionColumn.orientation = .vertical
        actionColumn.alignment = .leading
        actionColumn.spacing = Spacing.section
        for section in [attention, drafts] {
            actionColumn.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: actionColumn.widthAnchor).isActive = true
        }
        actionScroll.isHidden = true
        actionScroll.prefersContentHeight(priority: VerticalScrollView.contentHeightPriority + 1)

        let column = NSStackView(views: [actionScroll, workbench])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = Spacing.section
        column.clipsToBounds = false

        let background = ChromePanelView()
        background.clipsToBounds = true
        workbench.haloBoundary = background
        column.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(column)
        NSLayoutConstraint.activate([
            // 視窗內容延伸到工具列底下，上緣貼齊 safe area 才不會被工具列蓋住。
            column.topAnchor.constraint(equalTo: background.safeAreaLayoutGuide.topAnchor, constant: Spacing.gutter),
            column.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: Spacing.gutter),
            background.trailingAnchor.constraint(equalTo: column.trailingAnchor, constant: Spacing.gutter),
            background.bottomAnchor.constraint(greaterThanOrEqualTo: column.bottomAnchor, constant: Spacing.gutter),
            actionScroll.widthAnchor.constraint(equalTo: column.widthAnchor),
            workbench.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
        workspaceColumn = column
        view = background
        view.setAccessibilityLabel("Inspector")
    }

    func showBot(_ bot: Bot?, projectName: String? = nil, editMemory: @escaping () -> Void) {
        let background = view
        workspaceColumn?.isHidden = bot != nil
        botWorkPanel?.isHidden = true
        discussionInspector?.isHidden = true
        guard let bot else {
            botInspector?.isHidden = true
            reload()
            return
        }
        let panel = botInspector ?? BotInspectorView()
        if botInspector == nil {
            BotUI.embed(panel, in: background, inset: Spacing.gutter, safeTop: true)
            botInspector = panel
        }
        panel.onEditMemory = editMemory
        panel.show(bot, projectName: projectName)
        panel.isHidden = false
    }

    func showBotWork(_ panel: BotWorkPanel) {
        let background = view
        if botWorkPanel == nil {
            BotUI.embed(panel, in: background, inset: Spacing.gutter, safeTop: true)
            botWorkPanel = panel
        }
        workspaceColumn?.isHidden = true
        botInspector?.isHidden = true
        discussionInspector?.isHidden = true
        panel.isHidden = false
    }

    func showDiscussion(_ group: BotDiscussion, members: [BotDiscussionCoordinator.Member]) {
        let panel = discussionInspector ?? BotDiscussionInspector()
        if discussionInspector == nil {
            BotUI.embed(panel, in: view, inset: Spacing.gutter, safeTop: true)
            discussionInspector = panel
        }
        workspaceColumn?.isHidden = true
        botInspector?.isHidden = true
        botWorkPanel?.isHidden = true
        panel.show(group, members: members)
        panel.isHidden = false
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // 收起時寬度是 0，不算變窄。
        guard view.bounds.width > 0 else { return }
        workbench.isCompact = view.bounds.width < InspectorGroup.compactWidth
        scheduleCatchUpIfExpanded()
    }

    /// 切換 Workspace、Tab、窗格或窗格開關，以及 Inspector 展開時呼叫。
    func reload() {
        showWorkspace()
    }

    /// `AgentMonitor` 每讀完一輪時呼叫。
    func refreshAgents() {
        showWorkspace()
    }

    /// 作用中窗格沒變也把它的卡片捲出來（點作用中窗格的「子代理 N」）。
    func revealActivePane() {
        workbench.showsDetails = true
        workbench.revealActiveCard()
    }

    /// 放在主視窗的 split view 裡、而且被收起；單獨使用（測試）時不算收起。
    private var isCollapsed: Bool {
        (parent as? NSSplitViewController)?.splitViewItem(for: self)?.isCollapsed ?? false
    }

    /// 拖分隔線展開不會經過主視窗的 `reload()`，由展開後的第一次排版補上收起時略過的更新。
    /// 排版途中換卡片內容會再觸發排版，所以延到這次排版結束後；選單或快速鍵展開時主視窗已經 `reload()` 過，
    /// 到時 `skippedWhileCollapsed` 已清掉，不會再更新一次。
    /// 不用 KVO 觀察 `isCollapsed`：文件沒保證拖曳改變時會發出通知，展開後的排版則一定會發生。
    private func scheduleCatchUpIfExpanded() {
        guard skippedWhileCollapsed, !isCatchUpScheduled, !isCollapsed else { return }
        isCatchUpScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isCatchUpScheduled = false
            if skippedWhileCollapsed { showWorkspace() }
        }
    }

    /// 收起時看不到，略過更新，卡片不必每秒重畫；展開時主視窗會呼叫 `reload()`，拖分隔線展開時見 `scheduleCatchUpIfExpanded()`。
    private func showWorkspace() {
        guard isViewLoaded, botInspector?.isHidden != false, botWorkPanel?.isHidden != false, discussionInspector?.isHidden != false else { return }
        guard !isCollapsed else {
            skippedWhileCollapsed = true
            return
        }
        guard let workspace = manager.selectedWorkspace else {
            actionScroll.isHidden = true
            workbench.isHidden = true
            return
        }
        attention.show(attentionRows(in: workspace))
        drafts.show((readyDrafts?(workspace) ?? []).map { item in
            InspectorActionRow(action: .draft(IssueCommentTarget(item: item)), title: item.title,
                               detail: "\(item.source.displayName) · \(item.ref)", symbol: "text.bubble", tone: nil)
        })
        actionScroll.isHidden = attention.isHidden && drafts.isHidden
        let summaries = manager.agentPaneSummaries(in: workspace.id, activity: agentActivity)
        workbench.keepsRowsVisible = !actionScroll.isHidden && !summaries.isEmpty
        workbench.isHidden = false
        workbench.show(summaries, now: Date())
        if skippedWhileCollapsed {
            skippedWhileCollapsed = false
            workbench.revealActiveCard()
        }
    }

    private func attentionRows(in workspace: WorkspaceModel) -> [InspectorActionRow] {
        let notices = manager.attentionNotices.filter { $0.workspaceID == workspace.id && $0.reason.status == .failed }
        let failed = Dictionary(uniqueKeysWithValues: notices.map { ($0.sessionID, $0.reason.summary) })
        var rows = workspace.tabs.flatMap { tab in
            tab.layout.paneIDs.compactMap { pane -> InspectorActionRow? in
                guard let id = tab.paneSessions[pane] else { return nil }
                let title = manager.title(ofSession: id)
                if let waiting = manager.agentWaiting(for: id) {
                    return InspectorActionRow(action: .terminal(id), title: title, detail: waiting.text,
                                              symbol: "clock", tone: .waiting)
                }
                if let detail = failed[id] {
                    return InspectorActionRow(action: .terminal(id), title: title, detail: detail,
                                              symbol: "exclamationmark.circle", tone: .failed)
                }
                return nil
            }
        }
        if let (id, check) = failedCheck?(workspace.id) {
            rows.append(InspectorActionRow(action: .taskChecks(id), title: check.text, detail: "查看任務檢查",
                                           symbol: check.symbolName, tone: .failed))
        }
        return rows
    }

    private func select(_ action: InspectorAction) {
        switch action {
        case .terminal(let id): reveal(id)
        case .taskChecks(let id): onRevealChecks?(id)
        case .draft(let target): onRevealDraft?(target)
        }
    }

    /// 有接主視窗的 `reveal` 時交給它（離開審閱、交出焦點）；沒接時只切換到那個窗格。
    private func reveal(_ sessionID: SessionID) {
        if let onRevealSession {
            onRevealSession(sessionID)
        } else {
            manager.revealSession(sessionID)
        }
    }
}
