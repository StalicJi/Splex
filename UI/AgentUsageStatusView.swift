import AppKit

/// 標題列要顯示哪幾家的用量；在設定視窗勾選，記在 UserDefaults。預設全部顯示。
@MainActor
enum AgentUsagePreferences {
    static let didChange = Notification.Name("SplexAgentUsagePreferencesDidChange")
    private static let defaultsKey = "SplexUsageProviders"

    static var enabledProviders: [AgentUsageProvider] {
        get {
            guard let raw = UserDefaults.standard.stringArray(forKey: defaultsKey) else { return AgentUsageProvider.allCases }
            return AgentUsageProvider.allCases.filter { raw.contains($0.rawValue) }
        }
        set {
            UserDefaults.standard.set(newValue.map(\.rawValue), forKey: defaultsKey)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    private static let promptDismissedKey = "SplexClaudeUsagePromptDismissed"

    /// 使用者在標題列按過「不要」後隱藏膠囊的啟用提示，選單仍可啟用。
    static var isClaudePromptDismissed: Bool {
        get { UserDefaults.standard.bool(forKey: promptDismissedKey) }
        set { UserDefaults.standard.set(newValue, forKey: promptDismissedKey) }
    }

    static func setEnabled(_ enabled: Bool, for provider: AgentUsageProvider) {
        var providers = enabledProviders.filter { $0 != provider }
        if enabled { providers.append(provider) }
        enabledProviders = AgentUsageProvider.allCases.filter(providers.contains)
    }
}

/// 標題列的用量膠囊。每家畫一個圓環，取重設後顯示百分比較高的時段。
/// 每 30 秒重新讀取，點擊圓環所在的段落可立即更新。空膠囊寬度為 0，仍可定時讀取。
@MainActor
final class AgentUsageStatusView: NSStackView {
    private let usageSource: AgentUsageSource
    private let refreshInterval: TimeInterval
    private let now: () -> Date
    private var timer: Timer?
    private var readTask: Task<Void, Never>?
    private let prompt: (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome
    private var enabledProviders: [AgentUsageProvider] = []
    private(set) var usages: [AgentUsage] = []
    private(set) var claudeState: ClaudeUsageConnection.State?
    fileprivate static let height: CGFloat = 24

    private lazy var capsuleWidth = widthAnchor.constraint(equalToConstant: 0)

    init(
        usageSource: AgentUsageSource, refreshInterval: TimeInterval = 30, now: @escaping () -> Date = Date.init,
        prompt: @escaping (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome = { ClaudeUsageConnectionPrompt.run(connection: $0) }
    ) {
        self.usageSource = usageSource
        self.refreshInterval = refreshInterval
        self.now = now
        self.prompt = prompt
        super.init(frame: .zero)
        spacing = 0
        alignment = .centerY
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([capsuleWidth, heightAnchor.constraint(equalToConstant: Self.height)])
        isHidden = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged), name: AgentUsagePreferences.didChange, object: nil)
        refresh()
    }

    /// 放進視窗時開始定時讀取，離開視窗就停止。暫無內容時，膠囊仍會在下一次讀取後更新。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        if readTask == nil { refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.readTask == nil { self.refresh() }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("AgentUsageStatusView 不支援從 Interface Builder 建立")
    }

    /// 重新讀取勾選的各家用量；讀檔在背景執行，完成後回到主執行緒更新畫面。
    /// 讀到比畫面上還舊的數字時保留畫面上的（見 `AgentUsage.keepingFresher(than:)`）。
    func refresh(completion: (() -> Void)? = nil) {
        let providers = AgentUsagePreferences.enabledProviders
        let usageSource = usageSource
        readTask?.cancel()
        readTask = Task { [weak self] in
            // 判斷接上狀態要讀 settings.json，跟讀用量檔一起在背景做。
            let (usages, state) = await Task.detached(priority: .utility) {
                let usages = providers.compactMap(usageSource.reader.read)
                let hasClaudeUsage = usages.contains { $0.provider == .claude }
                return (usages, usageSource.claudeConnection.state(hasUsageData: hasClaudeUsage))
            }.value
            guard let self, !Task.isCancelled else { return }
            self.enabledProviders = providers
            self.claudeState = state
            let displayed = Dictionary(self.usages.map { ($0.provider, $0) }, uniquingKeysWith: { first, _ in first })
            self.usages = usages.map { $0.keepingFresher(than: displayed[$0.provider]) }
            self.render()
            self.readTask = nil
            completion?()
        }
    }

    @objc private func preferencesChanged() {
        refresh()
    }

    @objc private func refreshPressed(_ sender: NSButton) {
        sender.isEnabled = false
        refresh()
    }

    var canOfferConnection: Bool {
        claudeState == .notConnected || claudeState == .ownStatusLine
    }

    /// 膠囊與「顯示方式」選單共用確認流程。按「不要」只收起膠囊的啟用提示。
    @objc func connectPressed() {
        guard canOfferConnection else { return }
        if prompt(usageSource.claudeConnection) == .declined {
            AgentUsagePreferences.isClaudePromptDismissed = true
        }
        refresh()
    }

    // MARK: - 畫面

    private func render() {
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        let current = now()
        let segments = enabledProviders.compactMap { segment(for: $0, now: current) }
        segments.forEach(addArrangedSubview)
        capsuleWidth.constant = segments.reduce(0) { $0 + $1.intrinsicContentSize.width }
        isHidden = segments.isEmpty
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard bounds.width > 0 else { return }
        let accent = TechAccent.color.resolvedSRGB
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        accent.withAlphaComponent(0.12).setFill()
        outline.fill()
        accent.withAlphaComponent(0.30).setStroke()
        outline.lineWidth = 1
        outline.stroke()
    }

    private func segment(for provider: AgentUsageProvider, now: Date) -> NSView? {
        if let usage = usages.first(where: { $0.provider == provider }) {
            let description = Self.description(of: usage, now: now)
            let detail = provider == .claude && claudeState == .overridden
                ? description + "。statusline 已被改掉，到設定頁重新接上" : description
            let display = Self.displayedWindow(of: usage, now: now)
            let text = "\(usage.provider.title) \(display.percent)%"
            let segment = makeSegment(text, period: display.period, percent: display.percent, detail: detail)
            segment.alphaValue = Self.isStale(usage, now: now) ? Self.staleAlpha : 1
            return segment
        }
        guard provider == .claude else { return nil }
        switch claudeState {
        case .notConnected where !AgentUsagePreferences.isClaudePromptDismissed:
            let button = makeSegment("啟用用量", detail: "讓 Splex 接上 Claude Code 的 statusline，就能在這裡看到 5 小時與每週用量")
            button.action = #selector(connectPressed)
            button.setAccessibilityLabel("啟用用量")
            return button
        case .connected(hasData: false):
            return makeSegment("Claude —", detail: ClaudeUsageConnectionPrompt.connectedWaitingNotice)
        default:
            return nil
        }
    }

    private func makeSegment(_ text: String, period: String? = nil, percent: Int? = nil, detail: String) -> NSButton {
        let title = NSMutableAttributedString(string: text, attributes: [
            .font: Typography.data, .foregroundColor: NSColor.labelColor,
        ])
        if let period {
            title.append(NSAttributedString(string: " " + period, attributes: [
                .font: Typography.data, .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        let button = UsageSegmentButton(title: title, ring: AgentUsageRingView(percent: percent))
        button.target = self
        button.action = #selector(refreshPressed(_:))
        button.toolTip = detail
        button.setAccessibilityLabel(detail)
        return button
    }

    /// 已重設的時段以 0% 比較。同為 0% 時也要保留實際有資料的時段。
    private static func displayedWindow(of usage: AgentUsage, now: Date) -> (period: String, percent: Int) {
        let fiveHour = usage.fiveHour.map { displayedPercent($0, now: now) }
        let weekly = usage.weekly.map { displayedPercent($0, now: now) }
        if let fiveHour, fiveHour >= (weekly ?? 0) { return ("5h", fiveHour) }
        // 用量讀取器只會回傳至少有一個時段的快照。
        return ("7d", weekly ?? 0)
    }

    /// 超過這段時間沒更新就變淡。
    static let staleInterval = AgentUsage.staleInterval
    private static let staleAlpha: CGFloat = 0.45

    static func isStale(_ usage: AgentUsage, now: Date) -> Bool {
        usage.isStale(at: now)
    }

    static func displayedPercent(_ window: AgentUsageWindow, now: Date) -> Int {
        window.isReset(at: now) ? 0 : Int(window.usedPercent.rounded())
    }

    /// 50% 以下不特別上色；中段用橘色而不是黃色：黃色文字在淺色外觀對比不足，黃色也保留給 WAIT。
    static func color(forPercent percent: Int) -> NSColor {
        switch percent {
        case 80...: .systemRed
        case 50...: .systemOrange
        default: .labelColor
        }
    }

    /// tooltip 與 VoiceOver：「Claude：5 小時 34%，2 小時 10 分後重設；每週 12%，3 天 4 小時後重設。更新於 17:40」。
    static func description(of usage: AgentUsage, now: Date) -> String {
        let parts = [("5 小時", usage.fiveHour), ("每週", usage.weekly)].map { title, window -> String in
            guard let window else { return "\(title)沒有資料" }
            if window.isReset(at: now) { return "\(title) 已重設" }
            let percent = "\(title) \(Int(window.usedPercent.rounded()))%"
            guard let resetsAt = window.resetsAt else { return percent }
            return "\(percent)，\(remaining(from: now, to: resetsAt))後重設"
        }
        let updated = DateFormatter.localizedString(from: usage.updatedAt, dateStyle: .short, timeStyle: .short)
        let staleNote = isStale(usage, now: now) ? "（超過 10 分鐘沒有更新）" : ""
        return "\(usage.provider.title)：\(parts.joined(separator: "；"))。更新於 \(updated)\(staleNote)"
    }

    private static func remaining(from now: Date, to date: Date) -> String {
        let seconds = max(Int(date.timeIntervalSince(now)), 0)
        let days = seconds / 86_400, hours = seconds % 86_400 / 3_600, minutes = seconds % 3_600 / 60
        if days > 0 { return "\(days) 天 \(hours) 小時" }
        if hours > 0 { return "\(hours) 小時 \(minutes) 分" }
        return "\(minutes) 分"
    }
}

@MainActor
private final class UsageSegmentButton: NSButton {
    private let content: NSStackView
    private static let horizontalPadding: CGFloat = 6

    init(title: NSAttributedString, ring: AgentUsageRingView) {
        let label = NSTextField(labelWithAttributedString: title)
        label.setAccessibilityElement(false)
        content = NSStackView(views: [ring, label])
        super.init(frame: .zero)
        self.title = ""
        isBordered = false
        content.spacing = Spacing.tight
        content.alignment = .centerY
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalPadding),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalPadding),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("UsageSegmentButton 不支援從 Interface Builder 建立")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(content.fittingSize.width) + 2 * Self.horizontalPadding, height: AgentUsageStatusView.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // 文字與圓環的整塊區域都由按鈕接收點擊。
        super.hitTest(point).map { _ in self }
    }
}

@MainActor
final class AgentUsageRingView: NSView {
    private static let diameter: CGFloat = 16
    let percent: Int?

    init(percent: Int?) {
        self.percent = percent
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("AgentUsageRingView 不支援從 Interface Builder 建立")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.diameter, height: Self.diameter)
    }

    func strokeColor() -> NSColor {
        switch percent ?? 0 {
        case 80...: .systemRed
        case 50...: .systemOrange
        default: TechAccent.color
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        TechAccent.color.resolvedSRGB.withAlphaComponent(0.30).setStroke()
        track.lineWidth = 2
        track.stroke()

        guard let percent, percent > 0 else { return }
        strokeColor().setStroke()
        if percent >= 100 {
            track.stroke()
            return
        }
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: bounds.midX, y: bounds.midY), radius: Self.diameter / 2 - 1,
                      startAngle: 90, endAngle: 90 - 360 * CGFloat(percent) / 100, clockwise: true)
        arc.lineWidth = 2
        arc.lineCapStyle = .round
        arc.stroke()
    }
}
