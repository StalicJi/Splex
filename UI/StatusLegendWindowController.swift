import AppKit

/// 說明 › 狀態與數字說明…：用真的 `StatusBadge` 畫出狀態字與數字的圖例。
/// 非 modal 的小面板，只有一個，關掉後再開沿用同一個。
@MainActor
final class StatusLegendWindowController: NSWindowController {
    /// 測試用：面板內畫出的所有狀態欄位。
    private(set) var badges: [StatusBadge] = []

    private static let panelWidth: CGFloat = 460

    init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 100),
            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: true)
        panel.title = "狀態與數字說明"
        panel.isReleasedWhenClosed = false
        super.init(window: panel)

        let content = NSStackView(views: [
            section("終端機", terminalRows()),
            section("主對話與子代理（Inspector）", subagentRows()),
            section("數字", numberRows()),
        ])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = Spacing.section
        content.edgeInsets = NSEdgeInsets(
            top: Spacing.section, left: Spacing.section, bottom: Spacing.section, right: Spacing.section)
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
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
            case .waiting: (status, "輪到你：claude 等你授權或回覆、回答完成、響鈴或送出通知")
            case .failed: (status, "啟動失敗或子代理失敗")
            case .running: (status, "程序還在跑（claude 閒置也算，任務會另外寫「claude 閒置」）")
            case .exited: (status, "已結束，可以重新啟動")
            }
        })

    private func subagentRows() -> [NSView] {
        [
            badgeRow(StatusIndicator.idle, "主對話閒置，等你下指令"),
            badgeRow(Subagent.State.completed.indicator, "子代理完成"),
            badgeRow(Subagent.State.stopped.indicator, "子代理被停止"),
        ]
    }

    private func numberRows() -> [NSView] {
        [
            dataRow("1/2", "執行中／全部終端機"),
            dataRow("子代理 2", "窗格標題列：這是第 2 個子代理"),
            dataRow("1 執行中/3", "Inspector：執行中的子代理／全部"),
            dataRow("新的 N、仍在等你 M", "工具列「需要注意」；Dock 只算新的"),
            dataRow("5h 34%", "AI 用量；Claude 需要 statusline 寫出 ~/.claude/splex-usage.json"),
        ]
    }

    private func badgeRow(_ indicator: StatusIndicator, _ meaning: String) -> NSView {
        let badge = StatusBadge()
        badge.indicator = indicator
        badges.append(badge)
        return row(badge, meaning)
    }

    private func dataRow(_ value: String, _ meaning: String) -> NSView {
        let valueLabel = NSTextField(labelWithString: value)
        valueLabel.font = Typography.data
        valueLabel.widthAnchor.constraint(equalToConstant: 120).isActive = true
        return row(valueLabel, meaning)
    }

    private func row(_ leading: NSView, _ meaning: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: meaning)
        label.font = Typography.text
        label.preferredMaxLayoutWidth = Self.panelWidth - 2 * Spacing.section - 120 - Spacing.small
        let stack = NSStackView(views: [leading, label])
        stack.alignment = .firstBaseline
        stack.spacing = Spacing.small
        return stack
    }

    private func section(_ title: String, _ rows: [NSView]) -> NSView {
        let stack = NSStackView(views: [Typography.sectionHeader(title)] + rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.small
        return stack
    }
}
