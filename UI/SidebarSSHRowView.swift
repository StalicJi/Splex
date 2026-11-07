import AppKit

/// Sidebar 上的一個 SSH 項目。
struct SidebarSSHRow: Equatable {
    let workspaceID: WorkspaceID
    let entry: SSHEntry
    /// 連線中窗格合併後的狀態（遠端響鈴時是 WAIT）；未連線時為 nil。
    let status: SessionStatus?
}

/// Sidebar 的 SSH 列，一行：狀態欄、`SSH`、名稱；未保存的項目在滑過或右鍵選單開著時，尾端多一個保存按鈕。
///
///     [◐ ] SSH autoserver
///     [  ] SSH pj2603018-1        ← 灰字＝未連線
///
/// 狀態欄沿用固定 52pt（The Fixed Column Rule），裡面只放符號版的 `StatusBadge` 靠左，和其他列的符號對齊；
/// 未連線時留寬但隱藏，文字轉灰。畫面上不寫「連線中」「未連線」，這些放在 tooltip 與語音。
/// `SSH` 是無框無底色的灰字，WAIT 仍是唯一的有色色塊（One Plate Rule）。
/// `SSH` 和名稱跟群組成員的名稱一樣多內縮 8pt，看得出屬於上面那個 Workspace。
final class SidebarSSHRowView: NSTableCellView {
    /// 按下保存按鈕。
    var onSave: (() -> Void)?
    /// 這一列的右鍵選單開著；開著時保存按鈕也要顯示，看得出選單作用在哪一列。
    var isMenuOpen = false {
        didSet { updateSaveButton() }
    }

    private let badge = StatusBadge(style: .glyph)
    private let tokenLabel = NSTextField(labelWithString: "SSH")
    private let nameLabel = NSTextField(labelWithString: "")
    private let saveButton = NSButton()
    private var isSaved = true
    private var isHovered = false {
        didSet { updateSaveButton() }
    }
    private var hoverArea: NSTrackingArea?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        tokenLabel.font = Typography.token
        tokenLabel.textColor = .secondaryLabelColor
        tokenLabel.setContentHuggingPriority(.required, for: .horizontal)
        tokenLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        tokenLabel.setAccessibilityElement(false)
        nameLabel.font = Typography.text
        // 名稱常是 user@host，頭部截斷才看得到 host。
        nameLabel.lineBreakMode = .byTruncatingHead
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configureSaveButton()

        let statusColumn = makeStatusColumn()
        let line = NSStackView(views: [statusColumn, tokenLabel, nameLabel, NSView(), saveButton])
        line.spacing = Spacing.tight
        line.setCustomSpacing(Spacing.tight + WorkspaceSidebarViewController.memberNameIndent, after: statusColumn)
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        let indent = WorkspaceSidebarViewController.rowContentIndent
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent - Spacing.tight),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -indent),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SidebarSSHRowView 不支援從 Interface Builder 建立")
    }

    /// 固定 52pt 的欄位，符號版的狀態靠左，和完整版狀態欄的符號落在同一個 x。
    private func makeStatusColumn() -> NSView {
        let column = NSView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(badge)
        NSLayoutConstraint.activate([
            column.widthAnchor.constraint(equalToConstant: StatusBadge.fullWidth),
            column.heightAnchor.constraint(equalTo: badge.heightAnchor),
            badge.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            badge.centerYAnchor.constraint(equalTo: column.centerYAnchor),
        ])
        return column
    }

    private func configureSaveButton() {
        saveButton.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular))
        saveButton.bezelStyle = .accessoryBarAction
        saveButton.isBordered = false
        saveButton.contentTintColor = .secondaryLabelColor
        saveButton.toolTip = "保存連線"
        saveButton.target = self
        saveButton.action = #selector(savePressed)
        saveButton.setContentHuggingPriority(.required, for: .horizontal)
        saveButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        saveButton.isHidden = true
    }

    func configure(_ row: SidebarSSHRow) {
        let entry = row.entry
        badge.status = row.status
        // 狀態欄隱藏時不留舊狀態的 tooltip（cell 會重用），滑過去看到的是這一列自己的。
        badge.toolTip = row.status?.spokenName
        nameLabel.stringValue = entry.name
        nameLabel.textColor = entry.isConnected ? .labelColor : .secondaryLabelColor
        isSaved = entry.isSaved
        updateSaveButton()

        let state = if !entry.isSaved { "未保存" } else if entry.isConnected { "連線中" } else { "未連線" }
        toolTip = [entry.command.displayText, "\(entry.sessions.count) 個窗格", state].joined(separator: "\n")
        let hint = entry.isConnected ? "按下切換窗格" : "按下連線"
        setAccessibilityLabel([entry.name, "SSH", state, hint].joined(separator: "，"))
        saveButton.setAccessibilityLabel("保存連線：\(entry.command.destination)")
    }

    private func updateSaveButton() {
        saveButton.isHidden = isSaved || !(isHovered || isMenuOpen)
    }

    @objc private func savePressed() {
        onSave?()
    }

    // MARK: - 滑過

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    /// 重用的 cell 可能換到別列，滑過的狀態不能帶過去。
    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
    }
}
