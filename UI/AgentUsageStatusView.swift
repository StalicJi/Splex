import AppKit

extension AgentUsageProvider {
    /// 對應的 AI CLI，用來取官方標誌（與 pane header 共用）。
    var codingAgent: CodingAgent {
        switch self {
        case .claude: .claude
        case .codex: .codex
        }
    }
}

/// 狀態列要顯示哪幾家的用量；在設定視窗勾選，記在 UserDefaults。預設全部顯示。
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

    static func setEnabled(_ enabled: Bool, for provider: AgentUsageProvider) {
        var providers = enabledProviders.filter { $0 != provider }
        if enabled { providers.append(provider) }
        enabledProviders = AgentUsageProvider.allCases.filter(providers.contains)
    }
}

/// 狀態列最右邊的 AI CLI 用量：每家一段「（官方標誌）5h 34%  7d 12%」，段落之間用細分隔線隔開。
/// 某個區間沒有資料時顯示「—」佔位，兩家格式一致、寬度不跳動；超過 `staleInterval` 沒更新的那家整段變淡。
///
/// 每 `refreshInterval` 秒在背景讀一次本機檔案（見 `AgentUsageReader`）。百分比 50% 以下用一般文字色，
/// 50%～79% 橘色、80% 以上紅色；過了重設時間但還沒有新數字時顯示 0%。滑鼠移上去看重設時間與最後更新時間。
/// 沒有資料或沒有勾選任何一家時整段隱藏。最右邊的 ↻ 按鈕立刻重讀，不必等下一次定時讀取。
@MainActor
final class AgentUsageStatusView: NSStackView {
    private let reader: AgentUsageReader
    private let refreshInterval: TimeInterval
    private let now: () -> Date
    private var timer: Timer?
    private var readTask: Task<Void, Never>?
    private(set) var usages: [AgentUsage] = []
    private lazy var refreshButton: NSButton = {
        let image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "重新整理用量")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular))
        let button = NSButton(image: image ?? NSImage(), target: self, action: #selector(refreshPressed))
        // NSButton(image:) 的預設標題是「按鈕」，只顯示圖示時要清掉。
        button.title = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        // 比數字淡，不跟用量搶注意力。
        button.contentTintColor = .tertiaryLabelColor
        button.toolTip = "重新整理用量"
        button.setAccessibilityLabel("重新整理用量")
        return button
    }()
    /// 顯示或隱藏改變時通知，讓狀態列一起隱藏前面的分隔線。
    var onVisibilityChange: (() -> Void)?

    init(reader: AgentUsageReader = .standard, refreshInterval: TimeInterval = 30, now: @escaping () -> Date = Date.init) {
        self.reader = reader
        self.refreshInterval = refreshInterval
        self.now = now
        super.init(frame: .zero)
        spacing = Spacing.small
        setHuggingPriority(.required, for: .horizontal)
        isHidden = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged), name: AgentUsagePreferences.didChange, object: nil)
        refresh()
    }

    /// 放進視窗時開始定時讀取，離開視窗就停止，不在畫面上時不讀檔。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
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
        let reader = reader
        readTask?.cancel()
        readTask = Task { [weak self] in
            let usages = await Task.detached(priority: .utility) { providers.compactMap(reader.read) }.value
            guard let self, !Task.isCancelled else { return }
            let displayed = Dictionary(self.usages.map { ($0.provider, $0) }, uniquingKeysWith: { first, _ in first })
            self.usages = usages.map { $0.keepingFresher(than: displayed[$0.provider]) }
            self.render()
            completion?()
        }
    }

    @objc private func preferencesChanged() {
        refresh()
    }

    /// 讀取中先停用，避免連按；讀完 `render()` 會重新啟用。
    @objc private func refreshPressed() {
        refreshButton.isEnabled = false
        refresh()
    }

    // MARK: - 畫面

    private func render() {
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        let current = now()
        for (index, usage) in usages.enumerated() {
            if index > 0 { addArrangedSubview(GitInlineSeparator()) }
            addArrangedSubview(segment(for: usage, now: current))
        }
        refreshButton.isEnabled = true
        if let lastSegment = arrangedSubviews.last {
            setCustomSpacing(Spacing.gutter, after: lastSegment)
            addArrangedSubview(refreshButton)
        }
        isHidden = usages.isEmpty
        onVisibilityChange?()
    }

    /// 標誌與 pane header 共用同一份官方圖（`CodingAgent.icon`），名稱放在 tooltip 與 VoiceOver。
    private func segment(for usage: AgentUsage, now: Date) -> NSView {
        let agent = usage.provider.codingAgent
        let icon = NSImageView(image: agent.icon ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = agent.iconTint
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: Self.iconSize).isActive = true
        icon.heightAnchor.constraint(equalToConstant: Self.iconSize).isActive = true
        icon.setAccessibilityElement(false)

        let text = NSMutableAttributedString()
        for (index, (label, window)) in [("5h", usage.fiveHour), ("7d", usage.weekly)].enumerated() {
            if index > 0 {
                text.append(NSAttributedString(string: "  ", attributes: [.font: Typography.data]))
            }
            text.append(NSAttributedString(string: "\(label) ", attributes: [
                .font: Typography.data, .foregroundColor: NSColor.secondaryLabelColor,
            ]))
            guard let window else {
                text.append(NSAttributedString(string: "—", attributes: [
                    .font: Typography.data, .foregroundColor: NSColor.tertiaryLabelColor,
                ]))
                continue
            }
            let percent = Self.displayedPercent(window, now: now)
            text.append(NSAttributedString(string: "\(percent)%", attributes: [
                .font: Typography.token, .foregroundColor: Self.color(forPercent: percent),
            ]))
        }
        let label = NSTextField(labelWithAttributedString: text)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setAccessibilityElement(false)
        let segment = NSStackView(views: [icon, label])
        segment.spacing = Spacing.tight + 1
        let description = Self.description(of: usage, now: now)
        segment.alphaValue = Self.isStale(usage, now: now) ? Self.staleAlpha : 1
        segment.toolTip = description
        segment.setAccessibilityElement(true)
        segment.setAccessibilityRole(.staticText)
        segment.setAccessibilityLabel(description)
        return segment
    }

    private static let iconSize: CGFloat = 12
    /// 超過這段時間沒更新就變淡：statusline 每 10 秒寫一次，只有沒有 claude 在跑時才會這麼久沒更新。
    static let staleInterval: TimeInterval = 10 * 60
    private static let staleAlpha: CGFloat = 0.45

    static func isStale(_ usage: AgentUsage, now: Date) -> Bool {
        now.timeIntervalSince(usage.updatedAt) > staleInterval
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
