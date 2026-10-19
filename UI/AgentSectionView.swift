import AppKit

/// Inspector 的「作用中窗格 · Tab N」卡片：標題列是作用中窗格的主對話（AI icon、標題、狀態），
/// 下面是它派出的子代理，用樹狀線表示從屬。
///
/// 資料來自 Claude Code 自己寫的檔案（`AgentActivity`），不需要 mod。狀態一律用 `StatusBadge`，
/// 與 Sidebar 同一套符號、狀態字與顏色；在等你是唯一的色塊（One Plate Rule）。
///
/// 卡片跟內容一樣高；子代理多到放不下時，只有子代理清單在卡片內捲動，標題列固定在上方。
@MainActor
final class AgentSectionView: NSView {
    enum Content: Equatable {
        /// 作用中窗格沒有執行有狀態可讀的 AI CLI（Claude Code、Codex）。
        case notAgent
        /// 有 AI CLI，但讀不到它的狀態（Claude Code 的登記檔還沒寫出、Codex 同目錄有好幾段對話分不出來等）。
        case noActivity
        case activity(AgentActivity)
    }

    /// 作用中窗格的資訊：卡片標題的 Tab 編號、清理過的窗格標題與正在執行的 AI CLI。
    struct PaneContext: Equatable {
        let tabNumber: Int
        /// 已經拿掉 AI CLI 加在前面的狀態符號（`CodingAgent.headerTitle(from:)`）。
        let title: String
        let codingAgent: CodingAgent?
    }

    static let maximumFinishedSubagents = 5

    /// Inspector 很窄時：狀態欄位只有符號、子代理的經過時間移到 tooltip、內距與樹狀縮排變小。
    var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            group.isCompact = isCompact
            header.isCompact = isCompact
            subagentTree.isCompact = isCompact
            redraw()
        }
    }

    private let header = MainConversationHeaderView()
    private let note = NSTextField(wrappingLabelWithString: "")
    private let subagentTree = SubagentTreeView()
    private let group: InspectorGroupView
    /// 最後一次顯示的內容；外觀或寬度改變時用它重畫。
    private var lastShown: (content: Content, pane: PaneContext, now: Date)?

    init() {
        note.font = Typography.text
        note.textColor = .secondaryLabelColor
        let body = NSStackView(views: [header, note, subagentTree])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = Spacing.small
        group = InspectorGroupView(title: "作用中窗格", content: body)
        super.init(frame: .zero)
        for view in body.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        group.translatesAutoresizingMaskIntoConstraints = false
        addSubview(group)
        NSLayoutConstraint.activate([
            group.topAnchor.constraint(equalTo: topAnchor),
            group.leadingAnchor.constraint(equalTo: leadingAnchor),
            group.trailingAnchor.constraint(equalTo: trailingAnchor),
            group.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("AgentSectionView 不支援從 Interface Builder 建立")
    }

    /// Inspector 每 2 秒呼叫一次，更新「N 秒前有動作」與子代理的經過時間。
    func show(_ content: Content, pane: PaneContext, now: Date) {
        lastShown = (content, pane, now)
        group.title = "作用中窗格 · Tab \(pane.tabNumber)"
        switch content {
        case .notAgent, .noActivity:
            note.stringValue = Self.message(for: content, agent: pane.codingAgent) ?? ""
            note.isHidden = false
            header.isHidden = true
            subagentTree.show([], now: now)
        case .activity(let activity):
            note.isHidden = true
            header.isHidden = false
            header.show(pane: pane, activity: activity, now: now)
            subagentTree.show(activity.subagents, now: now)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    private func redraw() {
        if let lastShown { show(lastShown.content, pane: lastShown.pane, now: lastShown.now) }
    }

    /// 卡片裡只有一行說明的情況；讀不到時寫出是哪個 CLI。
    private static func message(for content: Content, agent: CodingAgent?) -> String? {
        switch content {
        case .notAgent: "這個窗格沒有執行 Claude Code 或 Codex。"
        case .noActivity: "讀不到 \(agent?.displayName ?? "AI CLI") 的狀態。"
        case .activity: nil
        }
    }

    // MARK: - 時間文字

    /// 第二行：多久沒有動作（主對話與子代理都算）。幾秒內才動過就寫「剛剛有動作」，不顯示跳動的 0～2 秒。
    static let recentActionInterval: TimeInterval = 3

    /// 閒置時寫「閒置 N」；在忙或在等你時不算閒置，寫「N 前有動作」。
    static func lastActionText(since lastAction: Date, now: Date, isIdle: Bool) -> String {
        guard now.timeIntervalSince(lastAction) >= recentActionInterval else { return "剛剛有動作" }
        let elapsed = elapsed(from: lastAction, to: now)
        return isIdle ? "閒置 \(elapsed)" : "\(elapsed)前有動作"
    }

    static func elapsed(from start: Date, to end: Date) -> String {
        let seconds = max(Int(end.timeIntervalSince(start)), 0)
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3_600 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds / 3_600) 小時 \(seconds % 3_600 / 60) 分"
    }
}

// MARK: - 主對話

extension AgentActivity {
    /// 在等你是 WAIT；主對話在忙或有子代理在跑是 RUN；其餘是 IDLE。讀不到狀態、也沒有子代理在跑時為 nil。
    var conversationIndicator: StatusIndicator? {
        switch status {
        case .waiting: SessionStatus.waiting.indicator
        case .busy: SessionStatus.running.indicator
        case _ where hasRunningSubagent: SessionStatus.running.indicator
        case .idle: .idle
        case nil: nil
        }
    }

    /// 跟狀態欄位的 IDLE 同一個條件：主對話閒置，也沒有子代理在跑。
    var isIdle: Bool { status == .idle && !hasRunningSubagent }

    /// 最後一次有動作的時間：主對話狀態改變與子代理的活動中最新的。
    var lastActionDate: Date? {
        ([statusChangedAt] + subagents.map(\.lastActivityAt)).compactMap { $0 }.max()
    }

    private var hasRunningSubagent: Bool { subagents.contains { $0.state == .running } }
}

/// 卡片的標題列：AI icon、窗格標題、右側狀態欄位；第二行是多久前有動作。
@MainActor
private final class MainConversationHeaderView: NSView {
    private static let iconSize: CGFloat = 12

    var isCompact = false {
        didSet { badge.style = isCompact ? .glyph : .full }
    }

    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badge = StatusBadge()
    private let lastActionLabel = NSTextField(labelWithString: "")
    private let lastActionLine = NSView()

    init() {
        super.init(frame: .zero)
        icon.identifier = NSUserInterfaceItemIdentifier("codingAgentIcon")
        icon.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = Typography.textEmphasized
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.identifier = NSUserInterfaceItemIdentifier("mainConversationStatus")
        lastActionLabel.font = Typography.text
        lastActionLabel.textColor = .secondaryLabelColor
        lastActionLabel.lineBreakMode = .byTruncatingTail
        lastActionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let firstLine = NSStackView(views: [icon, titleLabel, NSView(), badge])
        firstLine.spacing = Spacing.tight
        firstLine.alignment = .centerY
        let lines = NSStackView(views: [firstLine, lastActionLine])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = Spacing.hairline
        lines.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lines)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: Self.iconSize),
            icon.heightAnchor.constraint(equalToConstant: Self.iconSize),
            lines.topAnchor.constraint(equalTo: topAnchor),
            lines.leadingAnchor.constraint(equalTo: leadingAnchor),
            lines.trailingAnchor.constraint(equalTo: trailingAnchor),
            lines.bottomAnchor.constraint(equalTo: bottomAnchor),
            firstLine.widthAnchor.constraint(equalTo: lines.widthAnchor),
            lastActionLine.widthAnchor.constraint(equalTo: lines.widthAnchor),
        ])
        // 第二行與標題文字對齊，icon 像懸掛標點。
        alignSecondLine(lastActionLabel, in: lastActionLine, with: titleLabel)
        for view in [icon, titleLabel, lastActionLabel] as [NSView] {
            view.setAccessibilityElement(false)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MainConversationHeaderView 不支援從 Interface Builder 建立")
    }

    func show(pane: AgentSectionView.PaneContext, activity: AgentActivity, now: Date) {
        icon.image = pane.codingAgent?.icon
        icon.contentTintColor = pane.codingAgent?.iconTint
        icon.toolTip = pane.codingAgent?.displayName
        icon.isHidden = pane.codingAgent == nil
        titleLabel.stringValue = pane.title
        titleLabel.toolTip = pane.title
        badge.indicator = activity.conversationIndicator
        let lastAction = activity.lastActionDate.map {
            AgentSectionView.lastActionText(since: $0, now: now, isIdle: activity.isIdle)
        }
        lastActionLabel.stringValue = lastAction ?? ""
        lastActionLine.isHidden = lastAction == nil
        setAccessibilityLabel(
            [pane.codingAgent?.displayName, pane.title, badge.indicator?.spokenName, lastAction]
                .compactMap { $0 }.joined(separator: "，"))
    }
}

// MARK: - 子代理

/// 子代理段：分隔線、小標「子代理」與右側「執行中數/總數」，下面是樹狀清單。沒有子代理時整段隱藏。
///
/// 長時間的 session 會累積幾十個子代理：執行中的排最前面，已結束的由新到舊只列
/// `AgentSectionView.maximumFinishedSubagents` 筆，最後一列寫「另有 N 個已結束」。
@MainActor
private final class SubagentTreeView: NSView {
    var isCompact = false

    private let countLabel = Typography.dataLabel()
    private let rows = NSStackView()

    init() {
        super.init(frame: .zero)
        let separator = NSBox()
        separator.boxType = .separator
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        let titleLine = NSStackView(views: [Typography.subsectionTitle("子代理"), NSView(), countLabel])
        titleLine.alignment = .firstBaseline
        rows.orientation = .vertical
        rows.alignment = .width
        // 列與列之間不留空，樹狀線才會連成一條；間距由每列自己的上下內距提供。
        rows.spacing = 0
        rows.setAccessibilityElement(true)
        rows.setAccessibilityRole(.list)
        rows.setAccessibilityLabel("子代理")
        let scroll = VerticalScrollView(content: rows)
        // 空間不夠時比名冊先讓出高度，在卡片內捲動。
        scroll.prefersContentHeight(priority: VerticalScrollView.contentHeightPriority - 10)

        let stack = NSStackView(views: [separator, titleLine, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.small
        stack.setCustomSpacing(Spacing.tight, after: titleLine)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SubagentTreeView 不支援從 Interface Builder 建立")
    }

    /// 每次都重建清單：經過時間每次都會變，列數也不多（最多執行中的加上 5 筆）。
    func show(_ subagents: [Subagent], now: Date) {
        isHidden = subagents.isEmpty
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !subagents.isEmpty else { return }

        let running = subagents.filter { $0.state == .running }
        let finished = subagents.filter { $0.state != .running }
            .sorted { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }
        let shownFinished = finished.prefix(AgentSectionView.maximumFinishedSubagents)
        let hiddenCount = finished.count - shownFinished.count
        countLabel.stringValue = "\(running.count) 執行中/\(subagents.count)"
        countLabel.setAccessibilityLabel("\(subagents.count) 個子代理，\(running.count) 個執行中")

        let indent = isCompact ? InspectorGroup.compactTreeIndent : InspectorGroup.treeIndent
        let shown = running + shownFinished
        for (index, subagent) in shown.enumerated() {
            let isLast = index == shown.count - 1 && hiddenCount == 0
            rows.addArrangedSubview(SubagentRowView(subagent: subagent, now: now, isCompact: isCompact,
                                                    branch: TreeBranchView(indent: indent, isLast: isLast)))
        }
        if hiddenCount > 0 {
            rows.addArrangedSubview(TreeNoteRowView(text: "另有 \(hiddenCount) 個已結束",
                                                    branch: TreeBranchView(indent: indent, isLast: true)))
        }
    }
}

/// 樹狀清單每列左側的分支線：1pt 分隔線色，最後一列是 └ 形，其他是 ├ 形。
@MainActor
final class TreeBranchView: NSView {
    /// 每列第一行（狀態欄位那一行）的高度與上下內距；分支的橫線畫在第一行中間。
    static let rowPadding: CGFloat = Spacing.hairline
    static let firstLineHeight: CGFloat = 16

    let isLast: Bool
    private let indent: CGFloat

    init(indent: CGFloat, isLast: Bool) {
        self.indent = indent
        self.isLast = isLast
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: indent).isActive = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TreeBranchView 不支援從 Interface Builder 建立")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // 豎線放在縮排的前三分之一，橫線接到狀態欄位前；一次描出整條路徑，交會處不會疊色變深。
        let lineX = (indent / 3).rounded(.down) + 0.5
        let branchY = Self.rowPadding + Self.firstLineHeight / 2 + 0.5
        let path = NSBezierPath()
        path.move(to: NSPoint(x: lineX, y: 0))
        path.line(to: NSPoint(x: lineX, y: isLast ? branchY : bounds.height))
        path.move(to: NSPoint(x: lineX, y: branchY))
        path.line(to: NSPoint(x: bounds.width, y: branchY))
        path.lineWidth = 1
        NSColor.separatorColor.setStroke()
        path.stroke()
    }
}

/// 一個子代理：分支線、狀態欄位、名稱與經過時間；第二行執行中是目前動作、失敗是原因，其他不顯示。
@MainActor
private final class SubagentRowView: NSView {
    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    init(subagent: Subagent, now: Date, isCompact: Bool, branch: TreeBranchView) {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("subagentRow")
        let badge = StatusBadge(style: isCompact ? .glyph : .full)
        badge.indicator = subagent.state.indicator

        let name = NSTextField(labelWithString: subagent.name)
        name.font = subagent.state.isFailure ? Typography.textEmphasized : Typography.text
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let elapsed = Self.elapsed(of: subagent, now: now)
        let elapsedLabel = Typography.dataLabel(elapsed ?? "")
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        // 窄的時候經過時間只放在 tooltip。
        elapsedLabel.isHidden = elapsed == nil || isCompact

        let firstLine = NSStackView(views: [badge, name, NSView(), elapsedLabel])
        firstLine.spacing = Spacing.tight
        firstLine.alignment = .centerY
        firstLine.heightAnchor.constraint(equalToConstant: TreeBranchView.firstLineHeight).isActive = true
        let detail = Self.detail(of: subagent)
        let detailLabel = Typography.dataLabel(detail ?? "")
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let detailLine = NSView()
        detailLine.isHidden = detail == nil
        let content = NSStackView(views: [firstLine, detailLine])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        let row = NSStackView(views: [branch, content])
        row.alignment = .top
        row.spacing = 0
        row.edgeInsets = NSEdgeInsets(top: TreeBranchView.rowPadding, left: 0, bottom: TreeBranchView.rowPadding, right: 0)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            // 分支線從列的最上緣畫到最下緣，與上下列連成一條。
            branch.topAnchor.constraint(equalTo: topAnchor),
            branch.bottomAnchor.constraint(equalTo: bottomAnchor),
            firstLine.widthAnchor.constraint(equalTo: content.widthAnchor),
            detailLine.widthAnchor.constraint(equalTo: content.widthAnchor),
        ])
        // 第二行與名稱對齊。
        alignSecondLine(detailLabel, in: detailLine, with: name)

        let summary = Self.summary(of: subagent, elapsed: elapsed)
        toolTip = summary
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        // 語音名稱多念第二行，因為列裡的文字不會個別被讀到。
        setAccessibilityLabel([summary, detail].compactMap { $0 }.joined(separator: "，"))
        for view in [badge, name, elapsedLabel, detailLabel] as [NSView] {
            view.setAccessibilityElement(false)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SubagentRowView 不支援從 Interface Builder 建立")
    }

    /// 「名稱，狀態，經過時間」，已結束的再加「HH:mm 結束」。
    private static func summary(of subagent: Subagent, elapsed: String?) -> String {
        var parts = [subagent.name, subagent.state.indicator.spokenName]
        if let elapsed { parts.append(elapsed) }
        if subagent.state != .running, let end = subagent.lastActivityAt {
            parts.append("\(clockFormatter.string(from: end)) 結束")
        }
        return parts.joined(separator: "，")
    }

    /// 執行中算到現在；已結束的算到最後一筆紀錄。
    private static func elapsed(of subagent: Subagent, now: Date) -> String? {
        let end = subagent.state == .running ? now : (subagent.lastActivityAt ?? now)
        return subagent.startedAt.map { AgentSectionView.elapsed(from: $0, to: end) }
    }

    /// 第二行：執行中是目前動作，失敗是原因。已結束的不顯示最後一個工具：多半是 SubagentHandback 這種
    /// Claude Code 內部工具，對使用者沒有意義。
    private static func detail(of subagent: Subagent) -> String? {
        switch subagent.state {
        case .running: subagent.activity
        case .failed(let reason): reason
        case .completed, .stopped: nil
        }
    }
}

/// 樹狀清單最後的說明列（「另有 N 個已結束」）：只有分支線與一行灰字，與狀態欄位那一行對齊。
@MainActor
private final class TreeNoteRowView: NSView {
    init(text: String, branch: TreeBranchView) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: text)
        label.font = Typography.text
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(branch)
        addSubview(label)
        NSLayoutConstraint.activate([
            branch.topAnchor.constraint(equalTo: topAnchor),
            branch.leadingAnchor.constraint(equalTo: leadingAnchor),
            branch.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: TreeBranchView.firstLineHeight + TreeBranchView.rowPadding * 2),
            label.leadingAnchor.constraint(equalTo: branch.trailingAnchor, constant: Spacing.tight),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            label.centerYAnchor.constraint(
                equalTo: topAnchor, constant: TreeBranchView.rowPadding + TreeBranchView.firstLineHeight / 2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TreeNoteRowView 不支援從 Interface Builder 建立")
    }
}

/// 把第二行文字放進撐滿整行的容器，左緣對齊第一行的某段文字（例如名稱），右緣不超出容器。
///
/// 直接放進垂直 NSStackView 的話，stack 的左對齊會與「對齊名稱」互相衝突，所以多包一層。
/// 呼叫時兩者必須已經在同一個 View 階層裡。
@MainActor
private func alignSecondLine(_ label: NSTextField, in container: NSView, with firstLineText: NSView) {
    label.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(label)
    NSLayoutConstraint.activate([
        label.topAnchor.constraint(equalTo: container.topAnchor),
        label.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        label.leadingAnchor.constraint(equalTo: firstLineText.leadingAnchor),
        label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
    ])
}

private extension Subagent.State {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}
