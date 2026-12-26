import AppKit

/// 說明 › 狀態與數字說明…：用真的 `StatusBadge` 畫出狀態符號與數字的圖例。
/// 非 modal 的小面板，只有一個，關掉後再開沿用同一個。
@MainActor
final class StatusLegendWindowController: NSWindowController {
    /// 測試用：面板內畫出的所有狀態欄位。
    private(set) var badges: [StatusBadge] = []

    /// 測試用：「檢查」一段畫出的符號名稱。
    private(set) var checkSymbolNames: [String] = []
    /// 測試用：「檢查」一段的符號 view。
    private(set) var checkSymbolViews: [CheckSymbolView] = []
    /// 測試用：「群組與 SSH」一段畫出的 SSH 連線圖示名稱。
    private(set) var sshSymbolNames: [String] = []
    /// 測試用：面板內各段的標題。
    private(set) var sectionTitles: [String] = []

    private static let panelWidth: CGFloat = 460
    private static let originalDataSampleWidth: CGFloat = 120
    private static let dataSampleWidth: CGFloat = 160
    /// 狀態與檢查符號那一欄的寬度，放得下「（過期）」。
    static let sampleWidth: CGFloat = 52

    private struct DataRow {
        let view: NSStackView
        let sampleWidth: NSLayoutConstraint
        let meaning: NSTextField
    }

    init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 100),
            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: true)
        panel.title = "狀態與數字說明"
        panel.isReleasedWhenClosed = false
        super.init(window: panel)

        let groupRows = groupAndSSHRows()
        let counts = numberRows()
        let content = NSStackView(views: [
            section("終端機", terminalRows()),
            section("檢查", checkRows()),
            section("群組與 SSH", groupRows.map(\.view)),
            section("數字", counts.map(\.view)),
        ])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Spacing.section
        content.edgeInsets = NSEdgeInsets(
            top: Spacing.section, left: Spacing.section, bottom: Spacing.section, right: Spacing.section)
        panel.contentView = content
        // 原本的面板寬度由文字排版決定；加寬範例時，用原寬重新計算說明的換行。
        let width = content.fittingSize.width
        for row in groupRows + counts {
            row.sampleWidth.constant = Self.dataSampleWidth
            row.meaning.preferredMaxLayoutWidth = width - 2 * Spacing.section - Self.dataSampleWidth - Spacing.small
        }
        panel.setContentSize(NSSize(width: width, height: content.fittingSize.height))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("StatusLegendWindowController 不支援從 Interface Builder 建立")
    }

    private func terminalRows() -> [NSView] {
        SessionStatus.allCases.map { status in
            badgeRow(status.indicator, Self.terminalMeaning[status] ?? status.spokenName)
        }
    }

    /// 用 `switch` 不用字典，新增 `SessionStatus` 時編譯器會提醒補說明。
    private static let terminalMeaning: [SessionStatus: String] = Dictionary(
        uniqueKeysWithValues: SessionStatus.allCases.map { status in
            switch status {
            case .waiting: (status, "claude 等你授權或回覆、回答完成、長指令結束、響鈴或送出通知")
            case .failed: (status, "啟動失敗、子代理失敗或長指令失敗")
            case .running: (status, "前景有指令在跑，或 claude 在忙")
            case .idle: (status, "開著但沒在做事：Shell 停在提示字元，或 claude 閒置")
            case .exited: (status, "可以重新啟動")
            }
        })

    private func checkRows() -> [NSView] {
        let categoryRows = TaskCheckSummary.Category.allCases.map { category in
            checkSymbolNames.append(category.symbolName)
            let symbol = CheckSymbolView(category: category)
            checkSymbolViews.append(symbol)
            symbol.widthAnchor.constraint(equalToConstant: Self.sampleWidth).isActive = true
            return row(symbol, Self.checkMeaning(category))
        }
        // 過期是通過與失敗的修飾、不是第五類，所以獨立一行，不掛在任何一類底下。
        let staleLabel = NSTextField(labelWithString: "（過期）")
        staleLabel.font = Typography.text
        staleLabel.widthAnchor.constraint(equalToConstant: Self.sampleWidth).isActive = true
        return categoryRows + [row(staleLabel, "通過或失敗之後內容又變了，符號改灰")]
    }

    /// 用 `switch` 不用字典，新增類別時編譯器會提醒補說明。
    private static func checkMeaning(_ category: TaskCheckSummary.Category) -> String {
        switch category {
        case .running: "任務的檢查排隊或正在執行"
        case .passed: "檢查全部通過"
        case .failed: "有檢查失敗、逾時或無法開始"
        case .incomplete: "檢查被停止或 App 結束時中斷"
        }
    }

    private func groupAndSSHRows() -> [DataRow] {
        [
            dataRow(
                "5 個",
                "群組列：同一個 Project 的 Workspace 收在一起，右側是成員數；點一下展開或收合。"
                    + "收合時整組收起，成員數前面是整組的狀態，有人在等你就是黃色實心圓"),
            sshRow(
                symbol: "network", color: .labelColor,
                "Workspace 底下的 SSH 連線，連線中；點一下跳到該窗格，遠端響鈴時圖示轉成 WAIT 的顏色"),
            sshRow(symbol: "network.slash", color: .secondaryLabelColor, "未連線（灰字）；點一下連線"),
        ]
    }

    /// 和 Sidebar 的 SSH 列一樣：12pt 的連線圖示，後面 4pt 接 Token 字型的 `SSH`。
    private func sshRow(symbol: String, color: NSColor, _ meaning: String) -> DataRow {
        sshSymbolNames.append(symbol)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        icon.contentTintColor = color
        let token = NSTextField(labelWithString: "SSH")
        token.font = Typography.token
        token.textColor = .secondaryLabelColor
        let sample = NSStackView(views: [icon, token])
        sample.spacing = Spacing.tight
        return dataRow(sample, meaning)
    }

    private func numberRows() -> [DataRow] {
        [
            dataRow("1/2", "還開著／全部終端機"),
            dataRow("子代理 2", "窗格標題列：這是第 2 個子代理"),
            dataRow("1 執行中/3", "Inspector：執行中的子代理／全部"),
            dataRow("新的 N、仍在等你 M", "工具列「需要注意」；Dock 只算新的"),
            dataRow("Claude 34% 5h · 12% 7d", "AI 用量；Claude 要先在標題列或設定裡接上 Claude Code"),
        ]
    }

    /// 狀態欄位只有符號，說明前面寫出狀態名稱（例如「輪到你：…」）。
    private func badgeRow(_ indicator: StatusIndicator, _ meaning: String) -> NSView {
        let badge = StatusBadge()
        badge.indicator = indicator
        badges.append(badge)
        let column = NSView()
        column.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(badge)
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            column.widthAnchor.constraint(equalToConstant: Self.sampleWidth),
            column.heightAnchor.constraint(equalTo: badge.heightAnchor),
            badge.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            badge.centerYAnchor.constraint(equalTo: column.centerYAnchor),
        ])
        return row(column, "\(indicator.spokenName)：\(meaning)")
    }

    private func dataRow(_ value: String, _ meaning: String) -> DataRow {
        let valueLabel = NSTextField(labelWithString: value)
        valueLabel.font = Typography.data
        return dataRow(valueLabel, meaning)
    }

    private func dataRow(_ sample: NSView, _ meaning: String) -> DataRow {
        let width = sample.widthAnchor.constraint(equalToConstant: Self.originalDataSampleWidth)
        width.isActive = true
        let label = meaningLabel(meaning)
        return DataRow(view: row(sample, label), sampleWidth: width, meaning: label)
    }

    private func row(_ leading: NSView, _ meaning: String) -> NSView {
        row(leading, meaningLabel(meaning))
    }

    private func meaningLabel(_ meaning: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: meaning)
        label.font = Typography.text
        label.preferredMaxLayoutWidth = Self.panelWidth - 2 * Spacing.section - Self.originalDataSampleWidth - Spacing.small
        return label
    }

    private func row(_ leading: NSView, _ label: NSTextField) -> NSStackView {
        let stack = NSStackView(views: [leading, label])
        stack.alignment = .firstBaseline
        stack.spacing = Spacing.small
        return stack
    }

    private func section(_ title: String, _ rows: [NSView]) -> NSView {
        sectionTitles.append(title)
        let stack = NSStackView(views: [Typography.sectionHeader(title)] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.small
        return stack
    }
}

/// 說明面板的檢查符號；面板重複使用，外觀（淺色／深色）改變時要重新取色。
@MainActor
final class CheckSymbolView: NSImageView {
    private let category: TaskCheckSummary.Category

    init(category: TaskCheckSummary.Category) {
        self.category = category
        super.init(frame: .zero)
        image = TaskCheckSummary.symbolImage(for: category)
        applyTint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CheckSymbolView 不支援從 Interface Builder 建立")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTint()
    }

    private func applyTint() {
        contentTintColor = TaskCheckSummary.color(for: category, isStale: false, in: effectiveAppearance)
    }
}
