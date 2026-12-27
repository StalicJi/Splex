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

/// 標題列每家各有一個用量膠囊，列出所有時段，圓環畫套用重設規則後的最高用量。
/// 主視窗開啟期間每 30 秒重新讀取，點擊任一膠囊可立即更新。
@MainActor
final class AgentUsageStatusView: NSStackView {
    fileprivate enum Form: CaseIterable {
        case full, highestUsage, rings

        var minimumTabWidth: CGFloat {
            switch self {
            case .full: 240
            case .highestUsage: 160
            case .rings: 0
            }
        }
    }

    private let usageSource: AgentUsageSource
    private let refreshInterval: TimeInterval
    private let now: () -> Date
    private var timer: Timer?
    private var readTask: Task<Void, Never>?
    private let prompt: (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome
    private(set) var usages: [AgentUsage] = []
    private(set) var claudeState: ClaudeUsageConnection.State?
    fileprivate static let height: CGFloat = 24

    private lazy var capsuleWidth = widthAnchor.constraint(equalToConstant: 0)
    private var form: Form = .full
    private var availableWidth: CGFloat = .infinity

    var hasSegments: Bool { !arrangedSubviews.isEmpty }
    var onSegmentPresenceChange: (() -> Void)?

    var isInFocusMode = false {
        didSet { render() }
    }

    static var capsuleFillColor: NSColor {
        TechAccent.color.resolvedSRGB.withAlphaComponent(0.12)
    }

    init(
        usageSource: AgentUsageSource, refreshInterval: TimeInterval = 30, now: @escaping () -> Date = Date.init,
        prompt: @escaping (ClaudeUsageConnection) -> ClaudeUsageConnectionPrompt.Outcome = { ClaudeUsageConnectionPrompt.run(connection: $0) }
    ) {
        self.usageSource = usageSource
        self.refreshInterval = refreshInterval
        self.now = now
        self.prompt = prompt
        super.init(frame: .zero)
        spacing = Spacing.small
        alignment = .centerY
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([capsuleWidth, heightAnchor.constraint(equalToConstant: Self.height)])
        isHidden = true
    }

    /// 由主視窗控制輪詢，膠囊離開工具列時仍讀取資料，以便有內容時重新顯示。
    func startPolling() {
        guard timer == nil else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged), name: AgentUsagePreferences.didChange, object: nil)
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                if self.readTask == nil { self.refresh() }
            }
        }
        refresh()
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(self, name: AgentUsagePreferences.didChange, object: nil)
        readTask?.cancel()
        readTask = nil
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
            guard !Task.isCancelled else { return }
            // 判斷接上狀態要讀 settings.json，跟讀用量檔一起在背景做。
            let (usages, state) = await Task.detached(priority: .utility) {
                let usages = providers.compactMap(usageSource.reader.read)
                let hasClaudeUsage = usages.contains { $0.provider == .claude }
                return (usages, usageSource.claudeConnection.state(hasUsageData: hasClaudeUsage))
            }.value
            guard let self, !Task.isCancelled else { return }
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
        // AppKit 會把焦點移離停用的控制項，保留有鍵盤焦點的按鈕。
        if sender.window?.firstResponder !== sender {
            sender.isEnabled = false
        }
        refresh()
    }

    var canOfferConnection: Bool {
        AgentUsagePreferences.enabledProviders.contains(.claude)
            && (claudeState == .notConnected || claudeState == .ownStatusLine)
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

    /// 接收 Tab 列與用量膠囊能共用的寬度，回傳目前形式留給 Tab 列的寬度。
    func fit(in width: CGFloat) -> CGFloat {
        if availableWidth != width {
            availableWidth = width
            updateForm(for: arrangedSubviews.compactMap { $0 as? UsageSegmentButton })
        }
        return hasSegments ? form.minimumTabWidth : 0
    }

    private func updateForm(for buttons: [UsageSegmentButton]) {
        let gapWidth = CGFloat(max(0, buttons.count - 1)) * spacing
        for candidate in Form.allCases {
            let width = buttons.reduce(gapWidth) { $0 + $1.width(for: candidate) }
            if candidate == .rings || width + candidate.minimumTabWidth <= availableWidth {
                form = candidate
                for button in buttons { button.form = candidate }
                if capsuleWidth.constant != width { capsuleWidth.constant = width }
                return
            }
        }
    }

    private func render() {
        let hadSegments = hasSegments
        let oldButtons = arrangedSubviews.compactMap { $0 as? UsageSegmentButton }
        let buttonsByProvider = Dictionary(uniqueKeysWithValues: oldButtons.map { ($0.provider, $0) })
        let current = now()
        let providers = isInFocusMode ? [] : AgentUsagePreferences.enabledProviders
        let buttons = providers.compactMap { provider -> UsageSegmentButton? in
            guard let segment = segment(for: provider, now: current) else { return nil }
            let button = buttonsByProvider[provider] ?? UsageSegmentButton(provider: provider)
            button.target = self
            button.action = segment.offersConnection ? #selector(connectPressed) : #selector(refreshPressed(_:))
            button.update(segment)
            return button
        }

        // 供應商顯示順序固定。只移除或插入有變動的區段，讓仍在畫面上的按鈕保留焦點。
        for button in oldButtons where !buttons.contains(button) {
            button.removeFromSuperview()
        }
        for (index, button) in buttons.enumerated() where button.superview == nil {
            insertArrangedSubview(button, at: index)
        }
        updateForm(for: buttons)
        isHidden = buttons.isEmpty
        if hadSegments != hasSegments { onSegmentPresenceChange?() }
    }

    private func segment(for provider: AgentUsageProvider, now: Date) -> UsageSegmentContent? {
        if let usage = usages.first(where: { $0.provider == provider }) {
            let description = Self.description(of: usage, now: now)
            let detail = provider == .claude && claudeState == .overridden
                ? description + "。statusline 已被改掉，到設定頁重新接上" : description
            let windows = usage.windows.map {
                UsageSegmentContent.Window(period: $0.shortTitle, percent: Self.displayedPercent($0.usage, now: now))
            }
            return UsageSegmentContent(windows: windows,
                                       detail: detail, alpha: Self.isStale(usage, now: now) ? Self.staleAlpha : 1)
        }
        guard provider == .claude else { return nil }
        switch claudeState {
        case .notConnected where !AgentUsagePreferences.isClaudePromptDismissed:
            return UsageSegmentContent(placeholder: "啟用用量", detail: "讓 Splex 接上 Claude Code 的 statusline，就能在這裡看到 5 小時與每週用量",
                                       offersConnection: true)
        case .connected(hasData: false):
            return UsageSegmentContent(placeholder: "—", detail: ClaudeUsageConnectionPrompt.connectedWaitingNotice)
        default:
            return nil
        }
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
        let parts = usage.windows.map { timedWindow -> String in
            let title = timedWindow.detailTitle
            let window = timedWindow.usage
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

private extension AgentUsage.Window {
    var shortTitle: String {
        let (number, isDays) = displayDuration
        return isDays ? "\(number)d" : "\(number)h"
    }

    var detailTitle: String {
        let (number, isDays) = displayDuration
        if isDays && number == "7" { return "每週" }
        return isDays ? "\(number) 天" : "\(number) 小時"
    }

    private var displayDuration: (number: String, isDays: Bool) {
        let minutesPerDay: Double = 24 * 60
        let isDays = minutes >= minutesPerDay
        let value = (minutes / (isDays ? minutesPerDay : 60)).rounded()
        let number = value.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0)))
        return (number, isDays)
    }
}

private struct UsageSegmentContent {
    struct Window {
        let period: String
        let percent: Int
    }

    var placeholder: String?
    var windows: [Window] = []
    var highestPercent: Int? { windows.map(\.percent).max() }
    let detail: String
    var alpha: CGFloat = 1
    var offersConnection = false
}

@MainActor
private final class UsageSegmentButton: NSButton {
    let provider: AgentUsageProvider
    private let label = NSTextField(labelWithAttributedString: NSAttributedString())
    private let ring: AgentUsageRingView
    private let content: NSStackView
    private lazy var trailingConstraint = content.trailingAnchor.constraint(equalTo: trailingAnchor)
    private var segment: UsageSegmentContent?
    var form: AgentUsageStatusView.Form = .full {
        didSet {
            if form != oldValue { updateLabel() }
        }
    }
    private static let ringInset = (AgentUsageStatusView.height - AgentUsageRingView.diameter) / 2
    private static let textInset: CGFloat = 6

    init(provider: AgentUsageProvider) {
        self.provider = provider
        ring = AgentUsageRingView(agent: provider == .claude ? .claude : .codex)
        content = NSStackView(views: [ring, label])
        super.init(frame: .zero)
        label.setAccessibilityElement(false)
        self.title = ""
        isBordered = false
        content.spacing = Spacing.tight
        content.alignment = .centerY
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.ringInset),
            trailingConstraint,
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("UsageSegmentButton 不支援從 Interface Builder 建立")
    }

    func update(_ segment: UsageSegmentContent) {
        self.segment = segment
        updateLabel()
        ring.percent = segment.highestPercent
        toolTip = segment.detail
        if segment.offersConnection, let placeholder = segment.placeholder {
            setAccessibilityLabel("\(provider.title) \(placeholder)")
        } else {
            setAccessibilityLabel(segment.detail)
        }
        alphaValue = segment.alpha
        isEnabled = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLabel()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let accent = TechAccent.color.resolvedSRGB
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        AgentUsageStatusView.capsuleFillColor.setFill()
        outline.fill()
        accent.withAlphaComponent(0.30).setStroke()
        outline.lineWidth = 1
        outline.stroke()
        super.draw(dirtyRect)
    }

    private func title(for form: AgentUsageStatusView.Form) -> NSAttributedString? {
        guard let segment, form != .rings else { return nil }
        // AppKit 離屏繪製工具列時會把帶動態色的文字繪成同一灰階。先依所在外觀解析並保留透明度。
        let title = NSMutableAttributedString(string: "")
        let font = Typography.data
        effectiveAppearance.performAsCurrentDrawingAppearance {
            func attributes(for color: NSColor) -> [NSAttributedString.Key: Any] {
                [.font: font, .foregroundColor: color.usingColorSpace(.sRGB) ?? color]
            }
            let primary = attributes(for: .labelColor)
            if let placeholder = segment.placeholder {
                title.append(NSAttributedString(string: placeholder, attributes: primary))
            } else if form == .highestUsage, let percent = segment.highestPercent {
                title.append(NSAttributedString(string: "\(percent)%", attributes: primary))
            } else {
                let secondary = attributes(for: .secondaryLabelColor)
                for (index, window) in segment.windows.enumerated() {
                    let gap = index == 0 ? "" : "  "
                    title.append(NSAttributedString(string: "\(gap)\(window.period) ", attributes: secondary))
                    title.append(NSAttributedString(string: "\(window.percent)%", attributes: primary))
                }
            }
        }
        return title
    }

    private func updateLabel() {
        let title = title(for: form)
        label.isHidden = title == nil
        if let title { label.attributedStringValue = title }
        trailingConstraint.constant = -(title == nil ? Self.ringInset : Self.textInset)
        invalidateIntrinsicContentSize()
    }

    func width(for form: AgentUsageStatusView.Form) -> CGFloat {
        guard let title = title(for: form) else { return AgentUsageStatusView.height }
        return Self.ringInset + AgentUsageRingView.diameter + content.spacing + ceil(title.size().width) + Self.textInset
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width(for: form), height: AgentUsageStatusView.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // 文字與圓環的整塊區域都由按鈕接收點擊。
        super.hitTest(point).map { _ in self }
    }
}

@MainActor
final class AgentUsageRingView: NSView {
    static let diameter: CGFloat = 18
    private static let logoSize: CGFloat = 10
    private static let lineWidth: CGFloat = 2
    var percent: Int? {
        didSet {
            if oldValue != percent { needsDisplay = true }
        }
    }

    init(agent: CodingAgent) {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        let logo = AgentUsageLogoView(agent: agent)
        logo.translatesAutoresizingMaskIntoConstraints = false
        addSubview(logo)
        NSLayoutConstraint.activate([
            logo.centerXAnchor.constraint(equalTo: centerXAnchor),
            logo.centerYAnchor.constraint(equalTo: centerYAnchor),
            logo.widthAnchor.constraint(equalToConstant: Self.logoSize),
            logo.heightAnchor.constraint(equalToConstant: Self.logoSize),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("AgentUsageRingView 不支援從 Interface Builder 建立")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.diameter, height: Self.diameter)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func strokeColor() -> NSColor {
        switch percent ?? 0 {
        case 80...: .systemRed
        case 50...: .systemOrange
        default: TechAccent.color
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset = Self.lineWidth / 2
        let track = NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset))
        TechAccent.color.resolvedSRGB.withAlphaComponent(0.30).setStroke()
        track.lineWidth = Self.lineWidth
        track.stroke()

        guard let percent, percent > 0 else { return }
        strokeColor().setStroke()
        if percent >= 100 {
            track.stroke()
            return
        }
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: bounds.midX, y: bounds.midY), radius: Self.diameter / 2 - inset,
                      startAngle: 90, endAngle: 90 - 360 * CGFloat(percent) / 100, clockwise: true)
        arc.lineWidth = Self.lineWidth
        arc.lineCapStyle = .round
        arc.stroke()
    }
}

@MainActor
final class AgentUsageLogoView: NSView {
    private let agent: CodingAgent
    let image: NSImage?

    init(agent: CodingAgent) {
        self.agent = agent
        image = agent.icon
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("AgentUsageLogoView 不支援從 Interface Builder 建立")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tint = agent.iconTint
            let color = tint.usingColorSpace(.sRGB) ?? tint
            // 在目前的顯示倍率繪製向量圖，再用其透明度遮罩填色，避免工具列替 template 圖套用灰階。
            context.beginTransparencyLayer(in: bounds, auxiliaryInfo: nil)
            image.draw(in: bounds)
            context.setBlendMode(.sourceIn)
            context.setFillColor(color.cgColor)
            context.fill(bounds)
            context.endTransparencyLayer()
        }
    }
}
