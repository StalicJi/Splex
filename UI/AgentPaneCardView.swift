import AppKit

/// Inspector「AI 窗格」裡的一張卡片：一個執行 Claude Code 或 Codex 的窗格。
/// 標題列是主對話（AI icon、標題、狀態），第二行是 `Tab N · 說明`，下面是最後一則回答與執行中、失敗的子代理。
///
/// 資料來自 `AgentPaneSummary`；狀態一律用 `StatusBadge`，與 Sidebar 同一套符號與顏色。
/// 作用中的窗格用粗體標題與強調色外框標示。
///
/// 整張卡片是一個按鈕：點擊切換到這個終端機；子代理列仍各自是輔助功能元素。
@MainActor
final class AgentPaneCardView: NSView {
    /// 點擊卡片或輔助功能的「按下」。
    var onActivate: (() -> Void)?

    /// Inspector 很窄時：狀態欄位只有符號、子代理的經過時間移到 tooltip、內距與樹狀縮排變小。
    var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            group.isCompact = isCompact
            subagentTree.isCompact = isCompact
            redraw()
        }
    }

    var showsDetails = true {
        didSet {
            if showsDetails != oldValue { redraw() }
        }
    }

    private(set) var summary: AgentPaneSummary?

    private let header = MainConversationHeaderView()
    private let answerContainer = NSView()
    private let answerLabel = NSTextField(wrappingLabelWithString: "")
    private let noActivityContainer = NSView()
    private let noActivityLabel = NSTextField(labelWithString: "")
    private let subagentTree = SubagentTreeView()
    private let group: InspectorGroupView
    /// 最後一次顯示的時間；外觀或寬度改變時用它與 `summary` 重畫。
    private var lastShownDate = Date()

    init() {
        answerLabel.identifier = NSUserInterfaceItemIdentifier("agentPaneAnswer")
        answerLabel.font = Typography.text
        answerLabel.textColor = .labelColor
        // 不可選取，點到回答區也會由整張卡片處理 mouseDown。
        answerLabel.isSelectable = false
        // 換行排到 3 行，第 3 行尾端截斷；`.byTruncatingTail` 會讓 label 只排一行。
        answerLabel.maximumNumberOfLines = 3
        answerLabel.lineBreakMode = .byWordWrapping
        answerLabel.cell?.truncatesLastVisibleLine = true
        answerLabel.setAccessibilityElement(false)
        noActivityLabel.font = Typography.text
        noActivityLabel.textColor = .secondaryLabelColor
        noActivityLabel.lineBreakMode = .byTruncatingTail

        let body = NSStackView(views: [header, answerContainer, noActivityContainer, subagentTree])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = Spacing.small
        group = InspectorGroupView(content: body)
        super.init(frame: .zero)
        for view in body.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        alignWrappingAnswer()
        alignSecondLine(noActivityLabel, in: noActivityContainer, with: header.titleLabel)

        group.translatesAutoresizingMaskIntoConstraints = false
        addSubview(group)
        NSLayoutConstraint.activate([
            group.topAnchor.constraint(equalTo: topAnchor),
            group.leadingAnchor.constraint(equalTo: leadingAnchor),
            group.trailingAnchor.constraint(equalTo: trailingAnchor),
            group.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        toolTip = "切換到這個終端機"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("AgentPaneCardView 不支援從 Interface Builder 建立")
    }

    /// Inspector 每秒呼叫一次，更新「N 秒前有動作」與子代理的經過時間。
    func show(_ summary: AgentPaneSummary, now: Date) {
        self.summary = summary
        group.isActiveAgent = summary.isActive
        lastShownDate = now
        let currentDetail = summary.detail(now: now)
        let detail = currentDetail ?? (!showsDetails && summary.activity == nil ? .lastAction("讀不到狀態") : nil)
        header.show(summary, detail: detail)

        let answer = showsDetails ? summary.activity?.lastAnswer : nil
        answerLabel.stringValue = answer ?? ""
        answerLabel.toolTip = answer
        answerContainer.isHidden = answer == nil

        noActivityContainer.isHidden = !showsDetails || summary.activity != nil
        noActivityLabel.stringValue = "讀不到 \(summary.codingAgent.displayName) 的狀態。"

        subagentTree.show(showsDetails ? summary.activity?.subagents ?? [] : [], now: now)
        setAccessibilityLabel(
            [summary.codingAgent.displayName, summary.title, "Tab \(summary.tabNumber)",
             summary.status.spokenName, detail?.text, answer]
                .compactMap { $0 }.joined(separator: "，"))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    private func redraw() {
        if let summary { show(summary, now: lastShownDate) }
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func isAccessibilitySelected() -> Bool { summary?.isActive ?? false }

    /// 標題、狀態、第二行、回答與「讀不到狀態」都已經在卡片的語音名稱裡；label 即使設成不是元素，
    /// 它們的 cell 仍會出現在按鈕底下被再念一次。所以只留子代理清單，讓 VoiceOver 逐列念。
    override func accessibilityChildren() -> [Any]? {
        subagentTree.isHidden ? [] : [subagentTree.list]
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?()
        return true
    }

    /// 回答會換行，所以右緣要頂到容器；左緣與標題文字對齊。沒有空白的長字串由 3 行上限與尾端截斷處理。
    private func alignWrappingAnswer() {
        answerLabel.translatesAutoresizingMaskIntoConstraints = false
        answerContainer.addSubview(answerLabel)
        NSLayoutConstraint.activate([
            answerLabel.topAnchor.constraint(equalTo: answerContainer.topAnchor),
            answerLabel.bottomAnchor.constraint(equalTo: answerContainer.bottomAnchor),
            answerLabel.leadingAnchor.constraint(equalTo: header.titleLabel.leadingAnchor),
            answerLabel.trailingAnchor.constraint(equalTo: answerContainer.trailingAnchor),
        ])
    }
}

private extension AgentPaneSummary.Detail {
    var text: String {
        switch self {
        case .notice(let text), .lastAction(let text): text
        }
    }
}

// MARK: - 主對話

/// 卡片的標題列：AI icon、窗格標題、右側狀態欄位；第二行是 `Tab N` 加上說明。
@MainActor
private final class MainConversationHeaderView: NSView {
    private static let iconSize: CGFloat = 12

    let titleLabel = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let badge = StatusBadge()
    private let detailLabel = NSTextField(labelWithString: "")
    private let detailLine = NSView()

    init() {
        super.init(frame: .zero)
        icon.identifier = NSUserInterfaceItemIdentifier("codingAgentIcon")
        icon.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.identifier = NSUserInterfaceItemIdentifier("agentPaneTitle")
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.identifier = NSUserInterfaceItemIdentifier("mainConversationStatus")
        detailLabel.identifier = NSUserInterfaceItemIdentifier("agentPaneDetail")
        detailLabel.font = Typography.text
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let firstLine = NSStackView(views: [icon, titleLabel, NSView(), badge])
        firstLine.spacing = Spacing.tight
        firstLine.alignment = .centerY
        let lines = NSStackView(views: [firstLine, detailLine])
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
            detailLine.widthAnchor.constraint(equalTo: lines.widthAnchor),
        ])
        // 第二行與標題文字對齊，icon 像懸掛標點。
        alignSecondLine(detailLabel, in: detailLine, with: titleLabel)
        // 語音只由整張卡片念一次。
        for view in [icon, titleLabel, detailLabel] as [NSView] {
            view.setAccessibilityElement(false)
        }
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MainConversationHeaderView 不支援從 Interface Builder 建立")
    }

    func show(_ summary: AgentPaneSummary, detail: AgentPaneSummary.Detail?) {
        let agent = summary.codingAgent
        icon.image = agent.icon
        icon.contentTintColor = agent.iconTint
        icon.toolTip = agent.displayName
        titleLabel.font = summary.isActive ? Typography.textEmphasized : Typography.text
        titleLabel.stringValue = summary.title
        titleLabel.toolTip = summary.title
        badge.status = summary.status

        switch detail {
        case .notice(let text):
            detailLabel.stringValue = "Tab \(summary.tabNumber) · \(text)"
            detailLabel.textColor = .labelColor
        case .lastAction(let text):
            detailLabel.stringValue = "Tab \(summary.tabNumber) · \(text)"
            detailLabel.textColor = .secondaryLabelColor
        case nil:
            detailLabel.stringValue = "Tab \(summary.tabNumber)"
            detailLabel.textColor = .secondaryLabelColor
        }
        detailLabel.toolTip = detailLabel.stringValue
    }
}

// MARK: - 子代理

/// 子代理段：分隔線、小標「子代理」與右側「執行中數/總數」，下面是樹狀清單。
///
/// 只列執行中與失敗的（失敗的由新到舊）；已完成、被停止的不列，兩者都沒有時整段隱藏。
/// 計數仍用全部子代理，才看得出這個 session 派過多少。
@MainActor
private final class SubagentTreeView: NSView {
    var isCompact = false

    private let countLabel = Typography.dataLabel()
    private let rows = NSStackView()
    /// 子代理清單（accessibility list），每列各自是一個元素。
    var list: NSView { rows }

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
        // 不在卡片內捲動：子代理再多卡片也跟內容一樣高，捲動交給 Inspector 的「AI 窗格」區段。
        let stack = NSStackView(views: [separator, titleLine, rows])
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

    /// 每次都重建清單：經過時間每次都會變，列數也不多。
    func show(_ subagents: [Subagent], now: Date) {
        let running = subagents.filter { $0.state == .running }
        let failed = subagents.filter { $0.state.isFailure }
            .sorted { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }
        let shown = running + failed
        isHidden = shown.isEmpty
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !shown.isEmpty else { return }

        countLabel.stringValue = "\(running.count) 執行中/\(subagents.count)"
        countLabel.setAccessibilityLabel("\(subagents.count) 個子代理，\(running.count) 個執行中")

        let indent = isCompact ? InspectorGroup.compactTreeIndent : InspectorGroup.treeIndent
        for (index, subagent) in shown.enumerated() {
            rows.addArrangedSubview(SubagentRowView(subagent: subagent, now: now, isCompact: isCompact,
                                                    branch: TreeBranchView(indent: indent, isLast: index == shown.count - 1)))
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
        let badge = StatusBadge()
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
            // stack 的上下內距在交叉軸上不是必要條件；外層捲動區想貼合高度時會把它壓掉，
            // 第一行就和分支橫線（畫在 `rowPadding` 之下）對不齊，所以明確鎖住。
            content.topAnchor.constraint(equalTo: topAnchor, constant: TreeBranchView.rowPadding),
            bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: TreeBranchView.rowPadding),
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
        return subagent.startedAt.map { AgentPaneSummary.elapsed(from: $0, to: end) }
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
