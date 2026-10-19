import AppKit

/// 右側 Inspector：目前 Workspace 的摘要與終端機名冊。預設收起，需要時再展開（⌃⌘I）。
///
/// 上半部是 Workspace 的位置資訊（名稱、目錄、branch、Project）；下半部是名冊：
/// 每個窗格一列，與 Sidebar 用同一個狀態欄位，需要注意的窗格第二行是通知內容。點一列就切換到那個窗格。
/// 最下面是作用中窗格的 Agent Supervisor（子代理、任務、阻塞與建議），Inspector 顯示時每 2 秒讀一次快照。
///
/// 名冊與 Supervisor 各自捲動：名冊最多占 Inspector 高度的 `rosterMaximumShare`，Supervisor 用掉其餘高度。
/// 內容多寡不影響視窗高度，視窗不會被撐到超出螢幕。
@MainActor
final class InspectorViewController: NSViewController {
    private let manager: WorkspaceManager
    private let branches = GitBranchCache()

    private let workspaceName = NSTextField(labelWithString: "—")
    private let workspaceDirectory = Typography.dataLabel()
    private let branchValue = Typography.dataLabel()
    private let projectValue = NSTextField(labelWithString: "—")
    private lazy var branchRow = keyValueRow("Branch", branchValue)
    private let terminalCount = Typography.dataLabel()
    private let roster = NSStackView()
    private let supervisorSection = SupervisorSectionView()
    private let supervisorStore: SupervisorSnapshotStore
    private var supervisorTimer: Timer?
    private var supervisorRead: Task<Void, Never>?
    static let supervisorRefreshInterval: TimeInterval = 2
    static let rosterMaximumShare: CGFloat = 1.0 / 3

    init(manager: WorkspaceManager, supervisorStore: SupervisorSnapshotStore = .standard) {
        self.manager = manager
        self.supervisorStore = supervisorStore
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

        // Workspace 名稱本身就是標題，上方不另加區段名稱。
        let workspaceSection = NSStackView(views: [
            workspaceName, workspaceDirectory, branchRow, keyValueRow("Project", projectValue),
        ])
        workspaceSection.orientation = .vertical
        workspaceSection.alignment = .leading
        workspaceSection.spacing = Spacing.hairline
        workspaceSection.setCustomSpacing(Spacing.small, after: workspaceDirectory)

        let rosterHeader = NSStackView(views: [Typography.sectionHeader("TERMINALS"), NSView(), terminalCount])
        roster.orientation = .vertical
        roster.alignment = .width
        roster.spacing = Spacing.hairline
        roster.setAccessibilityElement(true)
        roster.setAccessibilityRole(.list)
        roster.setAccessibilityLabel("終端機")

        let rosterScroll = VerticalScrollView(content: roster)
        rosterScroll.prefersContentHeight()
        // 高度剩下的部分都給 Supervisor，它的內容超過時在區塊內捲動。
        supervisorSection.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        supervisorSection.setContentCompressionResistancePriority(.defaultLow - 1, for: .vertical)

        let separator = NSBox()
        separator.boxType = .separator
        let supervisorSeparator = NSBox()
        supervisorSeparator.boxType = .separator
        let stack = NSStackView(views: [workspaceSection, separator, rosterHeader, rosterScroll, supervisorSeparator, supervisorSection])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.distribution = .fill
        stack.spacing = Spacing.gutter
        stack.setCustomSpacing(Spacing.small, after: rosterHeader)
        stack.edgeInsets = NSEdgeInsets(
            top: Spacing.gutter, left: Spacing.gutter, bottom: Spacing.gutter, right: Spacing.gutter)
        // 垂直 NSStackView 的 .width 只讓子 View 彼此等寬，不保證撐滿；明確指定每一段的寬度。
        for section in stack.arrangedSubviews {
            section.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -Spacing.gutter * 2).isActive = true
        }
        for row in workspaceSection.arrangedSubviews {
            row.widthAnchor.constraint(lessThanOrEqualTo: workspaceSection.widthAnchor).isActive = true
        }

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
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            rosterScroll.heightAnchor.constraint(
                lessThanOrEqualTo: background.heightAnchor, multiplier: Self.rosterMaximumShare),
        ])
        view = background
        view.setAccessibilityLabel("Inspector")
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
        let running = entries.filter { $0.status == .running || $0.status == .waiting }.count
        terminalCount.stringValue = running == entries.count ? "\(entries.count)" : "\(running)/\(entries.count)"
        terminalCount.setAccessibilityLabel("\(entries.count) 個終端機，\(running) 個執行中")
        setRoster(entries)
        refreshSupervisor()
    }

    // MARK: - Supervisor

    override func viewDidAppear() {
        super.viewDidAppear()
        supervisorTimer?.invalidate()
        supervisorTimer = Timer.scheduledTimer(withTimeInterval: Self.supervisorRefreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSupervisor() }
        }
        refreshSupervisor()
    }

    /// Inspector 收起時停止讀取。
    override func viewDidDisappear() {
        super.viewDidDisappear()
        supervisorTimer?.invalidate()
        supervisorTimer = nil
    }

    /// 作用中窗格跑的是 Claude Code 時，用它的前景 pid（對不上時用目錄）找快照；讀檔在背景執行。
    func refreshSupervisor(completion: (() -> Void)? = nil) {
        guard isViewLoaded else { return }
        guard let workspace = manager.selectedWorkspace, let pane = workspace.selectedTab?.activePaneID,
              let sessionID = workspace.selectedTab?.paneSessions[pane],
              let session = manager.liveSession(sessionID), session.codingAgent == .claude
        else {
            supervisorRead?.cancel()
            supervisorSection.show(.notClaude, now: Date())
            completion?()
            return
        }
        let pid = session.foregroundProcessID
        let directory = session.workingDirectory ?? workspace.sessions[sessionID]?.lastWorkingDirectory
        let store = supervisorStore
        supervisorRead?.cancel()
        supervisorRead = Task { [weak self] in
            let snapshots = await Task.detached(priority: .utility) { store.snapshots() }.value
            guard let self, !Task.isCancelled else { return }
            let now = Date()
            let match = SupervisorSnapshotStore.match(snapshots, pid: pid, directory: directory, now: now)
            self.supervisorSection.show(match.map { .snapshot($0) } ?? .noSnapshot, now: now)
            completion?()
        }
    }

    // MARK: - 名冊

    fileprivate struct RosterEntry: Equatable {
        let pane: PaneID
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
                    pane: pane, tabNumber: index + 1,
                    title: live?.title ?? metadata?.lastTitle ?? "終端機",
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
            row.onActivate = { [weak self] in self?.activate(entry.pane) }
            roster.addArrangedSubview(row)
        }
    }

    private func activate(_ pane: PaneID) {
        guard let workspaceID = manager.selectedWorkspace?.id else { return }
        manager.setActivePane(pane, in: workspaceID)
    }

    // MARK: - 版面輔助

    /// 值只顯示一行，過長時截斷；完整內容放在 tooltip。
    private func set(_ label: NSTextField, _ value: String) {
        label.stringValue = value
        label.toolTip = value.isEmpty ? nil : value
    }

    /// 「名稱　值」一行；名稱固定寬度，值從同一條線開始。
    private func keyValueRow(_ key: String, _ value: NSTextField) -> NSStackView {
        let keyLabel = NSTextField(labelWithString: key)
        keyLabel.font = Typography.text
        keyLabel.textColor = .secondaryLabelColor
        keyLabel.widthAnchor.constraint(equalToConstant: 52).isActive = true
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
@MainActor
private final class RosterRowView: NSView {
    var onActivate: (() -> Void)?

    private let entry: InspectorViewController.RosterEntry

    init(entry: InspectorViewController.RosterEntry) {
        self.entry = entry
        super.init(frame: .zero)
        let badge = StatusBadge()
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
        row.edgeInsets = NSEdgeInsets(top: Spacing.tight, left: 0, bottom: Spacing.tight, right: 0)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        // 狀態欄位的符號有 4pt 內距，往左移同樣距離，讓符號對齊區段標題。
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -Spacing.tight),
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

    override func mouseDown(with event: NSEvent) {
        onActivate?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        ["Tab \(entry.tabNumber)", entry.title, entry.status.spokenName, entry.detail].compactMap { $0 }
            .joined(separator: "，")
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?()
        return true
    }
}
