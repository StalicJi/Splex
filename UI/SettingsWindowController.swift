import AppKit

/// App 層級的設定視窗（Splex › 設定…，⌘,）：外觀（跟隨系統／淺色／深色）與狀態列要顯示哪幾家 AI CLI 的用量。
///
/// 只有一個視窗，關掉後再開沿用同一個；每次顯示都重新讀取目前的外觀，選單改過外觀時也會同步。
@MainActor
final class SettingsWindowController: NSWindowController {
    private let appearanceControl = NSSegmentedControl(
        labels: AppearanceMode.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private lazy var usageCheckboxes: [(AgentUsageProvider, NSButton)] = [
        (.claude, NSButton(checkboxWithTitle: "Claude Code", target: self, action: #selector(usageChanged(_:)))),
        (.codex, NSButton(checkboxWithTitle: "Codex", target: self, action: #selector(usageChanged(_:)))),
    ]

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "設定"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        appearanceControl.target = self
        appearanceControl.action = #selector(appearanceChanged)
        appearanceControl.setAccessibilityLabel("外觀")
        let label = NSTextField(labelWithString: "外觀：")
        label.font = Typography.text
        let note = NSTextField(wrappingLabelWithString: "外框與終端機一起切換；Ghostty 設定檔有淺色／深色主題時會換成對應的主題。")
        note.font = Typography.text
        note.textColor = .secondaryLabelColor

        let usageLabel = NSTextField(labelWithString: "狀態列用量：")
        usageLabel.font = Typography.text
        let usageBoxes = NSStackView(views: usageCheckboxes.map(\.1))
        usageBoxes.orientation = .vertical
        usageBoxes.alignment = .leading
        usageBoxes.spacing = Spacing.tight
        let usageNote = NSTextField(wrappingLabelWithString:
            "顯示 5 小時與每週用量。Claude Code 需要 statusline 腳本寫出 ~/.claude/splex-usage.json；Codex 讀 ~/.codex/sessions 的紀錄。")
        usageNote.font = Typography.text
        usageNote.textColor = .secondaryLabelColor
        usageNote.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        let grid = NSGridView(views: [
            [label, appearanceControl], [NSGridCell.emptyContentView, note],
            [usageLabel, usageBoxes], [NSGridCell.emptyContentView, usageNote],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = Spacing.small
        // 外觀與用量兩組之間多留一點距離。
        grid.row(at: 2).topPadding = Spacing.gutter
        grid.columnSpacing = Spacing.small
        note.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true

        let content = NSView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: Spacing.section + Spacing.small),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -(Spacing.section + Spacing.small)),
            grid.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: Spacing.section),
        ])
        window.contentView = content
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SettingsWindowController 不支援從 Interface Builder 建立")
    }

    override func showWindow(_ sender: Any?) {
        reloadAppearance()
        let enabled = AgentUsagePreferences.enabledProviders
        for (provider, checkbox) in usageCheckboxes { checkbox.state = enabled.contains(provider) ? .on : .off }
        super.showWindow(sender)
    }

    private func reloadAppearance() {
        appearanceControl.selectedSegment = AppearanceMode.allCases.firstIndex(of: AppearanceMode.current) ?? 0
    }

    @objc private func usageChanged(_ sender: NSButton) {
        guard let provider = usageCheckboxes.first(where: { $0.1 === sender })?.0 else { return }
        AgentUsagePreferences.setEnabled(sender.state == .on, for: provider)
    }

    @objc private func appearanceChanged() {
        guard AppearanceMode.allCases.indices.contains(appearanceControl.selectedSegment) else { return }
        AppearanceMode.select(AppearanceMode.allCases[appearanceControl.selectedSegment])
    }
}
