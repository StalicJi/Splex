import AppKit

/// Inspector 裡的 Agent Supervisor 區塊：作用中窗格那個 Claude Code session 的子代理、任務、阻塞、建議與最近事件。
///
/// 資料來自 Agent Supervisor mod 寫出的快照（`SupervisorSnapshot`）。狀態字跟 Splex 的狀態欄位同一套：
/// 固定寬度的等寬字，RUN／FAIL／IDLE 的顏色取自終端機主題（`StatusColors`）；BLOCK 用橘色文字，
/// 不用黃色塊（One Plate Rule：黃色塊只留給在等使用者的 WAIT）。
///
/// 標頭固定在上方，其餘內容放在捲動區：區塊高度由外部決定，內容超過時在區塊內捲動。
@MainActor
final class SupervisorSectionView: NSView {
    enum Content: Equatable {
        /// 作用中窗格沒有執行 Claude Code。
        case notClaude
        /// 有 Claude Code，但沒有對應的快照（mod 沒裝、或還沒有子代理與任務）。
        case noSnapshot
        case snapshot(SupervisorSnapshot)
    }

    static let maximumEvents = 3
    /// 最後一次顯示的內容；外觀切換時用它重畫，狀態字顏色才會換成新外觀的。
    private var lastShown: (content: Content, now: Date)?
    private static let tokenWidth: CGFloat = 60
    private static let rowIndent: CGFloat = tokenWidth + Spacing.tight
    private let headerSlot = NSStackView()
    private let body = NSStackView()

    init() {
        super.init(frame: .zero)
        for stack in [headerSlot, body] {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = Spacing.small
        }
        let scroll = VerticalScrollView(content: body)
        headerSlot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerSlot)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            headerSlot.topAnchor.constraint(equalTo: topAnchor),
            headerSlot.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerSlot.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: headerSlot.bottomAnchor, constant: Spacing.small),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Supervisor")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SupervisorSectionView 不支援從 Interface Builder 建立")
    }

    /// 每次都重建：Inspector 每 2 秒更新一次「幾秒前更新」與經過時間，元件只有十幾個。
    func show(_ newContent: Content, now: Date) {
        lastShown = (newContent, now)
        switch newContent {
        case .notClaude:
            set(headerSlot, rows: [header(token: nil, trailing: nil)])
            set(body, rows: [note("這個窗格沒有執行 Claude Code。")])
        case .noSnapshot:
            set(headerSlot, rows: [header(token: nil, trailing: nil)])
            set(body, rows: [
                note("還沒有子代理或任務。"),
                dataNote("需要 agent-supervisor mod：claude plugin install agent-supervisor@my-mods"),
            ])
        case .snapshot(let snapshot):
            set(headerSlot, rows: [header(for: snapshot, now: now)])
            set(body, rows: rows(for: snapshot, now: now))
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let lastShown { show(lastShown.content, now: lastShown.now) }
    }

    // MARK: - 快照內容

    private func header(for snapshot: SupervisorSnapshot, now: Date) -> NSView {
        let trailing = snapshot.ended
            ? "最後更新 \(DateFormatter.localizedString(from: snapshot.updatedDate, dateStyle: .none, timeStyle: .short))"
            : Self.idleText(since: snapshot.lastActionDate, now: now)
        return header(token: sessionToken(snapshot), trailing: trailing)
    }

    /// 標頭以外的內容；session 已結束時只留標頭。
    private func rows(for snapshot: SupervisorSnapshot, now: Date) -> [NSView] {
        if snapshot.ended { return [] }
        var rows: [NSView] = []

        if !snapshot.agents.isEmpty {
            rows.append(sectionTitle("AGENTS"))
            rows += snapshot.agents.map { agentRow($0, now: now) }
        }
        if !snapshot.tasks.isEmpty {
            rows.append(separator())
            let progress = snapshot.progress.map { "\($0.completed) / \($0.total) · \($0.percent)%" }
            rows.append(sectionTitle("TASKS", trailing: progress))
            if let progress = snapshot.progress { rows.append(ProgressBarView(fraction: Double(progress.percent) / 100)) }
            rows += snapshot.tasks.map(taskRow)
        }
        if !snapshot.attention.isEmpty || !snapshot.waiting.isEmpty {
            rows.append(separator())
            rows.append(sectionTitle("ATTENTION"))
            rows += snapshot.attention.map { item in
                let title = item.dependsOn.map { "\(item.subject) 被 \($0) 擋住" } ?? item.subject
                return tokenRow(item.certainty == "confirmed" ? "BLOCK" : "MAYBE", color: .systemOrange,
                                title: title, detail: item.reason)
            }
            rows += snapshot.waiting.map { tokenRow("WAIT", color: .systemOrange, title: $0.reporter, detail: $0.text) }
        }
        if !snapshot.suggestions.isEmpty {
            rows.append(sectionTitle("SUGGESTED ACTION"))
            rows += snapshot.suggestions.map(note(_:))
        }
        let events = snapshot.events.suffix(Self.maximumEvents)
        if !events.isEmpty {
            rows.append(separator())
            rows.append(sectionTitle("EVENTS"))
            rows += events.map { event in
                let time = DateFormatter.localizedString(
                    from: Date(timeIntervalSince1970: event.at / 1000), dateStyle: .none, timeStyle: .medium)
                return line([Typography.dataLabel(time), label(event.text, color: .secondaryLabelColor)])
            }
        }
        if snapshot.agents.isEmpty && snapshot.tasks.isEmpty { rows.append(note("還沒有子代理或任務。")) }
        return rows
    }

    /// 主對話或有子代理在跑是 RUN，否則 IDLE；session 結束是 EXIT。
    private func sessionToken(_ snapshot: SupervisorSnapshot) -> (String, NSColor) {
        if snapshot.ended { return ("EXIT", color(for: .exited)) }
        let isRunning = snapshot.main.isRunning || snapshot.agents.contains { $0.status == "RUNNING" }
        return isRunning ? ("RUN", color(for: .running)) : ("IDLE", color(for: .exited))
    }

    private func agentRow(_ agent: SupervisorSnapshot.Agent, now: Date) -> NSView {
        let (token, color) = agentToken(agent.status)
        let duration = agent.startedAt.map { start in
            let end = agent.endedAt.map { Date(timeIntervalSince1970: $0 / 1000) } ?? now
            return Self.elapsed(from: Date(timeIntervalSince1970: start / 1000), to: end)
        }
        let detail = agent.failureReason ?? agent.activity
        return tokenRow(agent.isInferred ? "\(token)?" : token, color: color, title: agent.name,
                        detail: detail.isEmpty ? nil : detail, trailing: duration,
                        isEmphasized: agent.status == "BLOCKED" || agent.status == "FAILED")
    }

    private func agentToken(_ status: String) -> (String, NSColor) {
        switch status {
        case "RUNNING": ("RUN", color(for: .running))
        case "BLOCKED": ("BLOCK", .systemOrange)
        case "FAILED": ("FAIL", color(for: .failed))
        case "COMPLETED": ("DONE", color(for: .exited))
        case "IDLE": ("IDLE", color(for: .exited))
        default: ("?", color(for: .exited))
        }
    }

    private func taskRow(_ task: SupervisorSnapshot.Task) -> NSView {
        let (token, color): (String, NSColor) = switch task.status {
        case "completed": ("DONE", color(for: .exited))
        case "in_progress": ("RUN", color(for: .running))
        default: task.blockedBy.isEmpty ? ("TODO", .secondaryLabelColor) : ("BLOCK", .systemOrange)
        }
        let waitingFor = task.status != "completed" && !task.blockedBy.isEmpty
            ? "等 \(task.blockedBy.joined(separator: "、"))" : nil
        let tokenLabel = self.tokenLabel(token, color: color)
        let id = Typography.dataLabel(task.id)
        id.setContentHuggingPriority(.required, for: .horizontal)
        let title = label(task.title)
        title.toolTip = "負責：\(task.owner)"
        var views: [NSView] = [tokenLabel, id, title]
        if let waitingFor { views += [NSView(), Typography.dataLabel(waitingFor)] }
        return line(views)
    }

    // MARK: - 元件

    private func set(_ stack: NSStackView, rows: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func header(token: (String, NSColor)?, trailing: String?) -> NSView {
        var views: [NSView] = [Typography.sectionHeader("SUPERVISOR")]
        if let token { views.append(tokenLabel(token.0, color: token.1, width: nil)) }
        views.append(NSView())
        if let trailing { views.append(Typography.dataLabel(trailing)) }
        return line(views)
    }

    private func sectionTitle(_ title: String, trailing: String? = nil) -> NSView {
        var views: [NSView] = [Typography.sectionHeader(title)]
        if let trailing { views.append(Typography.dataLabel(trailing)) }
        return line(views)
    }

    /// 狀態字＋標題（＋右側時間），第二行是說明；第二行與標題對齊。
    private func tokenRow(_ token: String, color: NSColor, title: String, detail: String?,
                          trailing: String? = nil, isEmphasized: Bool = false) -> NSView {
        let titleLabel = label(title)
        titleLabel.font = isEmphasized ? Typography.textEmphasized : Typography.text
        var first: [NSView] = [tokenLabel(token, color: color), titleLabel, NSView()]
        if let trailing { first.append(Typography.dataLabel(trailing)) }
        let firstLine = line(first)
        guard let detail else { return firstLine }
        let detailLabel = Typography.dataLabel(detail)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.toolTip = detail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let detailLine = NSStackView(views: [detailLabel])
        detailLine.edgeInsets = NSEdgeInsets(top: 0, left: Self.rowIndent, bottom: 0, right: 0)
        let row = NSStackView(views: [firstLine, detailLine])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = Spacing.hairline
        firstLine.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        detailLine.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor).isActive = true
        return row
    }

    private func tokenLabel(_ text: String, color: NSColor, width: CGFloat? = SupervisorSectionView.tokenWidth) -> NSTextField {
        let token = NSTextField(labelWithString: text)
        token.font = Typography.token
        token.textColor = color
        if let width { token.widthAnchor.constraint(equalToConstant: width).isActive = true }
        token.setContentHuggingPriority(.required, for: .horizontal)
        return token
    }

    private func label(_ text: String, color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.text
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func note(_ text: String) -> NSView {
        let note = NSTextField(wrappingLabelWithString: text)
        note.font = Typography.text
        note.textColor = .secondaryLabelColor
        return note
    }

    private func dataNote(_ text: String) -> NSView {
        let note = NSTextField(wrappingLabelWithString: text)
        note.font = Typography.data
        note.textColor = .tertiaryLabelColor
        return note
    }

    private func line(_ views: [NSView]) -> NSStackView {
        let line = NSStackView(views: views)
        line.spacing = Spacing.tight
        line.alignment = .firstBaseline
        line.setHuggingPriority(.defaultLow, for: .horizontal)
        return line
    }

    private func separator() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    /// 依這個 View 所在的外觀解析：StatusColors 會把終端機主題色調到對背景有足夠對比，淺色與深色結果不同。
    private func color(for status: SessionStatus) -> NSColor {
        StatusColors.resolve(status, palette: StatusBadge.palette, appearance: effectiveAppearance, isPlate: false).foreground
    }

    /// 標頭右側：多久沒有動作（主對話與子代理都算）。幾秒內才動過就寫「剛剛有動作」，不顯示跳動的 0～2 秒。
    static let recentActionInterval: TimeInterval = 3

    static func idleText(since lastAction: Date, now: Date) -> String {
        now.timeIntervalSince(lastAction) < recentActionInterval ? "剛剛有動作" : "閒置 \(elapsed(from: lastAction, to: now))"
    }

    static func elapsed(from start: Date, to end: Date) -> String {
        let seconds = max(Int(end.timeIntervalSince(start)), 0)
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3_600 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds / 3_600) 小時 \(seconds % 3_600 / 60) 分"
    }
}

/// 任務進度的細條：3pt 高，完成的部分用 RUN 的綠色。
@MainActor
private final class ProgressBarView: NSView {
    private let fraction: Double

    init(fraction: Double) {
        self.fraction = min(max(fraction, 0), 1)
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 3).isActive = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ProgressBarView 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
        StatusColors.resolve(.running, palette: StatusBadge.palette, appearance: effectiveAppearance, isPlate: false).foreground.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height),
                     xRadius: 1.5, yRadius: 1.5).fill()
    }
}
