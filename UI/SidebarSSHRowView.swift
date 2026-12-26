import AppKit

/// Sidebar 上的一個 SSH 項目。
struct SidebarSSHRow: Equatable {
    let workspaceID: WorkspaceID
    let entry: SSHEntry
    /// 連線中窗格合併後的狀態（遠端響鈴時是 WAIT）；未連線時為 nil。
    let status: SessionStatus?
}

/// Sidebar 的 SSH 列，一行：（空的）狀態欄、連線圖示、`SSH`、名稱；未保存的項目在滑過或右鍵選單開著時，尾端多一個保存按鈕。
///
///     [    ]  <network>       SSH autoserver
///     [    ]  <network.slash> SSH pj2603018-1        ← 灰字＝未連線
///
/// 連線狀態不放在狀態欄（The Fixed Column Rule 的例外），改用貼著 `SSH` 的 12pt 圖示：連線中是 `network`
/// （含未保存的手打 ssh），未連線是 `network.slash` 並轉灰，遠端響鈴時圖示轉成 WAIT 的顏色。
/// 狀態欄照留 52pt 的寬，`SSH` 與名稱的位置不變；圖示不排進同一行，換圖示也不會推動文字。
/// 畫面上不寫「連線中」「未連線」，這些放在 tooltip 與語音。
/// `SSH` 是無框無底色的灰字。
/// `SSH` 和名稱比群組成員的名稱再內縮 12pt（`sshTextIndent`），名稱是等寬小字，看得出是上面那個 Workspace 底下的一層。
final class SidebarSSHRowView: NSTableCellView {
    /// 按下保存按鈕。
    var onSave: (() -> Void)?
    /// VoiceOver 的「按下」（語音念的「按下連線」）；回傳是否有處理。點擊不走這裡，由表格的動作處理。
    var onPress: (() -> Bool)?
    /// 這一列的右鍵選單開著；開著時保存按鈕也要顯示，看得出選單作用在哪一列。
    var isMenuOpen = false {
        didSet { updateSaveButton() }
    }

    private let connectionIcon = NSImageView()
    private let tokenLabel = NSTextField(labelWithString: "SSH")
    private let nameLabel = NSTextField(labelWithString: "")
    private let saveButton = SidebarRowButton()
    private var isSaved = true
    private var connection = Connection.disconnected
    private var isHovered = false {
        didSet { updateSaveButton() }
    }
    private var hoverArea: NSTrackingArea?
    /// 保存按鈕平常是隱藏的，VoiceOver 找不到；未保存的列本身提供同一個動作。
    private lazy var saveAction = NSAccessibilityCustomAction(name: "保存連線") { [weak self] in
        guard let onSave = self?.onSave else { return false }
        onSave()
        return true
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        tokenLabel.font = Typography.token
        tokenLabel.textColor = .secondaryLabelColor
        tokenLabel.setContentHuggingPriority(.required, for: .horizontal)
        tokenLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        tokenLabel.setAccessibilityElement(false)
        nameLabel.font = Typography.data
        // 名稱常是 user@host，頭部截斷才看得到 host。
        nameLabel.lineBreakMode = .byTruncatingHead
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configureSaveButton()
        connectionIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        connectionIcon.setAccessibilityElement(false)
        connectionIcon.translatesAutoresizingMaskIntoConstraints = false
        // 換終端機主題時 WAIT 的黃色跟著換，不用等 Sidebar 重載。
        NotificationCenter.default.addObserver(
            self, selector: #selector(paletteDidChange), name: StatusBadge.paletteDidChange, object: nil)

        // 狀態欄照留固定寬度（不放符號），`SSH` 與名稱才和其他列的欄位對齊、位置不變。
        let statusColumn = NSView()
        statusColumn.widthAnchor.constraint(equalToConstant: StatusBadge.size).isActive = true
        let line = NSStackView(views: [statusColumn, tokenLabel, nameLabel, NSView(), saveButton])
        line.spacing = Spacing.tight
        line.setCustomSpacing(Spacing.tight + WorkspaceSidebarViewController.sshTextIndent, after: statusColumn)
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        addSubview(connectionIcon)
        let indent = WorkspaceSidebarViewController.rowContentIndent
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent - Spacing.tight),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -indent),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            connectionIcon.trailingAnchor.constraint(equalTo: tokenLabel.leadingAnchor, constant: -Spacing.tight),
            connectionIcon.centerYAnchor.constraint(equalTo: tokenLabel.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SidebarSSHRowView 不支援從 Interface Builder 建立")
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
        connection = Connection(row)
        connectionIcon.image = NSImage(systemSymbolName: connection.symbolName, accessibilityDescription: nil)
        applyIconColor()
        nameLabel.stringValue = entry.name
        nameLabel.textColor = entry.isConnected ? .labelColor : .secondaryLabelColor
        isSaved = entry.isSaved
        updateSaveButton()

        let state = if !entry.isSaved { "未保存" } else if entry.isConnected { "連線中" } else { "未連線" }
        toolTip = [entry.command.displayText, "\(entry.sessions.count) 個窗格", state].joined(separator: "\n")
        let hint = entry.isConnected ? "按下切換窗格" : "按下連線"
        setAccessibilityLabel([entry.name, "SSH", state, hint].joined(separator: "，"))
        saveButton.setAccessibilityLabel("保存連線：\(entry.command.destination)")
        setAccessibilityCustomActions(entry.isSaved ? [] : [saveAction])
    }

    private func updateSaveButton() {
        saveButton.isHidden = isSaved || !(isHovered || isMenuOpen)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyIconColor()
    }

    @objc private func paletteDidChange() {
        applyIconColor()
    }

    /// WAIT 的顏色要在這個 View 的外觀下取，和 `StatusBadge` 同一個來源（終端機主題的黃色，對比不足時調整）。
    private func applyIconColor() {
        connectionIcon.contentTintColor = switch connection {
        case .connected: .labelColor
        case .disconnected: .secondaryLabelColor
        case .ringing:
            StatusColors.symbolColor(for: .waiting, palette: StatusBadge.palette, appearance: effectiveAppearance)
        }
    }

    /// `SSH` 前的連線圖示要表達的狀態。
    private enum Connection {
        /// 有窗格連著（含未保存的手打 ssh）。
        case connected
        case disconnected
        /// 連線中且遠端響鈴（狀態是 WAIT）。
        case ringing

        init(_ row: SidebarSSHRow) {
            self = if !row.entry.isConnected { .disconnected } else if row.status == .waiting { .ringing } else { .connected }
        }

        var symbolName: String { self == .disconnected ? "network.slash" : "network" }
    }

    @objc private func savePressed() {
        onSave?()
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?() ?? false
    }

    // MARK: - 滑過

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 重載後的新 cell 已接上視窗時，就同步保存按鈕，避免等到下一次排版。
        syncHoverWithMouse()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
        syncHoverWithMouse()
    }

    /// 位置到排版時才確定（重用的 cell 換到別列也會重新排版），這時再對一次游標。
    override func layout() {
        super.layout()
        syncHoverWithMouse()
    }

    /// 新裝的 tracking area 在游標已經在裡面時不會補送 mouseEntered。表格重載換 cell 時就是這樣，
    /// 不補的話保存按鈕會在游標底下消失，照原位置點下去打到的是列本身（開啟項目），所以裝好後直接看游標位置。
    /// 和 `.activeInKeyWindow` 一致：視窗不是 key（App 不在前景時一定不是）就當成沒有滑過。
    private func syncHoverWithMouse() {
        guard let window, window.isKeyWindow else {
            isHovered = false
            return
        }
        isHovered = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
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

/// Sidebar 表格裡的按鈕，要自己處理點擊。
///
/// `SidebarTableView` 覆寫了 mouseDown（記下按下的列），AppKit 因此停用表格的手勢辨識，滑鼠事件改走 responder chain。
/// 沒有覆寫 mouseDown 的 NSButton 這時會把這一下往上交給表格，變成點那一列（實測：按保存變成開啟項目）。
/// 按鈕也覆寫 mouseDown 就會改走同一套舊行為，自己追蹤點擊；看起來沒做事，但不能刪（`testClickingSaveButtonOnlySaves` 守著）。
private final class SidebarRowButton: NSButton {
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
    }
}
