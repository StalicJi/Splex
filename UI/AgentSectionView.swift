import AppKit

/// Inspector 裡的 Claude Code 區塊：標頭是作用中窗格那個 Claude Code 的主對話狀態，下面是它派出的子代理與最近事件。
///
/// 資料來自 Claude Code 自己寫的檔案（`AgentActivity`），不需要 mod。狀態字跟 Splex 的狀態欄位同一套：
/// 固定寬度的等寬字，RUN／WAIT／FAIL／IDLE 的顏色取自終端機主題（`StatusColors`）。
///
/// 標頭固定在上方，其餘內容放在捲動區：區塊高度由外部決定，內容超過時在區塊內捲動。
@MainActor
final class AgentSectionView: NSView {
    enum Content: Equatable {
        /// 作用中窗格沒有執行 Claude Code。
        case notClaude
        /// 有 Claude Code，但讀不到它的狀態（登記檔還沒寫出、或格式不認得）。
        case noActivity
        case activity(AgentActivity)
    }

    static let maximumEvents = 3
    static let maximumFinishedSubagents = 5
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
        setAccessibilityLabel("Agents")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("AgentSectionView 不支援從 Interface Builder 建立")
    }

    /// 每次都重建：Inspector 每 2 秒更新一次標頭時間與經過時間；子代理最多列出執行中的加上 `maximumFinishedSubagents` 筆。
    func show(_ newContent: Content, now: Date) {
        lastShown = (newContent, now)
        switch newContent {
        case .notClaude:
            set(headerSlot, rows: [header(token: nil, trailing: nil)])
            set(body, rows: [note("這個窗格沒有執行 Claude Code。")])
        case .noActivity:
            set(headerSlot, rows: [header(token: nil, trailing: nil)])
            set(body, rows: [note("讀不到 Claude Code 的狀態。")])
        case .activity(let activity):
            let trailing = Self.lastActionDate(of: activity).map {
                Self.lastActionText(since: $0, now: now, isIdle: Self.isIdle(activity))
            }
            set(headerSlot, rows: [header(token: mainToken(activity), trailing: trailing)])
            set(body, rows: rows(for: activity, now: now))
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let lastShown { show(lastShown.content, now: lastShown.now) }
    }

    // MARK: - 內容

    private func rows(for activity: AgentActivity, now: Date) -> [NSView] {
        var rows: [NSView] = []
        if activity.subagents.isEmpty {
            rows.append(note("沒有子代理。"))
        } else {
            rows.append(sectionTitle("SUBAGENTS", count: activity.subagents.count))
            // 長時間的 session 會累積幾十個子代理：執行中的排最前面，已結束的由新到舊只列幾筆。
            let running = activity.subagents.filter { $0.state == .running }
            let finished = activity.subagents.filter { $0.state != .running }
                .sorted { ($0.lastActivityAt ?? .distantPast) > ($1.lastActivityAt ?? .distantPast) }
            rows += (running + finished.prefix(Self.maximumFinishedSubagents)).map { subagentRow($0, now: now) }
            let hidden = finished.count - Self.maximumFinishedSubagents
            if hidden > 0 { rows.append(note("另有 \(hidden) 個已結束")) }
        }
        let events = activity.events.suffix(Self.maximumEvents)
        if !events.isEmpty {
            rows.append(separator())
            rows.append(sectionTitle("EVENTS"))
            rows += events.map { event in
                let time = DateFormatter.localizedString(from: event.at, dateStyle: .none, timeStyle: .medium)
                return line([Typography.dataLabel(time), label(event.text, color: .secondaryLabelColor)])
            }
        }
        return rows
    }

    /// 在等你是 WAIT；主對話在忙或有子代理在跑是 RUN；其餘是 IDLE。讀不到狀態、也沒有子代理在跑時不顯示。
    private func mainToken(_ activity: AgentActivity) -> (String, NSColor)? {
        let hasRunningSubagent = activity.subagents.contains { $0.state == .running }
        switch activity.status {
        case .waiting: return ("WAIT", color(for: .waiting))
        case .busy: return ("RUN", color(for: .running))
        case _ where hasRunningSubagent: return ("RUN", color(for: .running))
        case .idle: return ("IDLE", color(for: .exited))
        case nil: return nil
        }
    }

    private func subagentRow(_ subagent: Subagent, now: Date) -> NSView {
        let (token, color) = subagentToken(subagent.state)
        let end = subagent.state == .running ? now : (subagent.lastActivityAt ?? now)
        let duration = subagent.startedAt.map { Self.elapsed(from: $0, to: end) }
        var isFailed = false
        if case .failed = subagent.state { isFailed = true }
        return tokenRow(token, color: color, title: subagent.name, detail: Self.detail(of: subagent),
                        trailing: duration, isEmphasized: isFailed)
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

    private func subagentToken(_ state: Subagent.State) -> (String, NSColor) {
        switch state {
        case .running: ("RUN", color(for: .running))
        case .completed: ("DONE", color(for: .exited))
        case .failed: ("FAIL", color(for: .failed))
        case .stopped: ("STOP", color(for: .exited))
        }
    }

    /// 跟標頭狀態字的 IDLE 同一個條件：主對話閒置，也沒有子代理在跑。
    private static func isIdle(_ activity: AgentActivity) -> Bool {
        activity.status == .idle && !activity.subagents.contains { $0.state == .running }
    }

    /// 最後一次有動作的時間：主對話狀態改變與子代理的活動中最新的。
    private static func lastActionDate(of activity: AgentActivity) -> Date? {
        ([activity.statusChangedAt] + activity.subagents.map(\.lastActivityAt)).compactMap { $0 }.max()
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
        var views: [NSView] = [Typography.sectionHeader("CLAUDE CODE")]
        if let token { views.append(tokenLabel(token.0, color: token.1, width: nil)) }
        views.append(NSView())
        if let trailing { views.append(Typography.dataLabel(trailing)) }
        return line(views)
    }

    private func sectionTitle(_ title: String, count: Int? = nil) -> NSView {
        var views: [NSView] = [Typography.sectionHeader(title)]
        if let count { views.append(Typography.dataLabel("\(count)")) }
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

    private func tokenLabel(_ text: String, color: NSColor, width: CGFloat? = AgentSectionView.tokenWidth) -> NSTextField {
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
