import AppKit

/// 窗格標題列要顯示的內容。
struct PaneHeader: Equatable {
    let title: String
    let status: SessionStatus?
    /// 前景正在執行的 AI CLI；nil 時不顯示 icon。
    let codingAgent: CodingAgent?
    /// Claude Code 執行中的子代理數（來自 `AgentMonitor`）；nil 時不顯示。
    var agentBadge: AgentBadge? = nil
    /// 前景是互動式 ssh 時的連線目標；非 nil 時目錄欄改顯示它，並在名稱前加 SSH 標記。
    var sshDestination: String? = nil
    /// 已縮寫成 `~` 開頭的目前目錄。
    let directory: String
    let isZoomed: Bool
    /// Tab 只有一個窗格時沒有可放大的對象。
    let canZoom: Bool
}

/// 標題列上的操作，都作用在標題列所屬的窗格。
enum PaneHeaderAction {
    case activate
    case splitRight
    case splitDown
    case toggleZoom
    case close
    /// 點子代理計數：把這個窗格設為作用中並打開 Inspector。
    case showSubagents
}

extension CodingAgent {
    /// 官方標誌（來源見 THIRD_PARTY_NOTICES.md），template 圖，顏色由 `iconTint` 決定。
    var icon: NSImage? {
        switch self {
        case .claude: NSImage(named: "AgentClaude")
        case .codex: NSImage(named: "AgentCodex")
        case .copilot: NSImage(named: "AgentCopilot")
        }
    }

    /// Claude 的標誌是品牌橘色；OpenAI 與 GitHub Copilot 的官方標誌是單色，跟著文字顏色在深淺色模式間切換。
    var iconTint: NSColor {
        switch self {
        case .claude: NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)
        case .codex, .copilot: .labelColor
        }
    }
}

/// 終端機窗格頂端的一列：狀態符號、AI icon、子代理計數、名稱與目錄，右側是更多動作、放大、分割、關閉。
///
/// 按鈕直接作用在這個窗格，不必先點選它；點標題列的空白處則是切換到這個窗格。
@MainActor
final class PaneHeaderView: NSView {
    /// 比照 BridgeMind 的比例（使用者 2026-11-22 決定從 24 加高）。
    static let height: CGFloat = 32
    private static let agentIconSize: CGFloat = 14
    /// 右側按鈕的點擊範圍，正方形。
    static let iconButtonSize: CGFloat = 24
    /// 分割專用圖示；`plus` 已用在新增 Workspace 與 Tab，`rectangle.split.2x1` 是 diff 並排。
    static let splitSymbolName = "rectangle.righthalf.inset.filled"

    var onAction: ((PaneHeaderAction) -> Void)?
    /// 彈出「…」選單（選單、滑鼠按下的事件、按鈕）；測試換成記錄用，不真的開選單。
    /// 滑鼠點擊時用那次的事件走系統內容選單（跟右鍵同一條路，出現在游標處）；
    /// 鍵盤或 VoiceOver 觸發時沒有事件，貼在按鈕正下方。
    var presentMoreMenu: (NSMenu, NSEvent?, NSView) -> Void = { menu, event, view in
        if let event {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.maxY + Spacing.hairline), in: view)
        }
    }

    private let badge = StatusBadge()
    private let agentIcon = NSImageView()
    private let sshLabel = NSTextField(labelWithString: "SSH")
    private let subagentCount = SubagentCountView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let directoryLabel = Typography.dataLabel()
    private let moreButton = PaneHeaderView.iconButton("ellipsis")
    private let zoomButton = PaneHeaderView.iconButton("arrow.up.left.and.arrow.down.right")
    private let splitButton = PaneHeaderView.iconButton(PaneHeaderView.splitSymbolName)
    private let closeButton = PaneHeaderView.iconButton("xmark")
    private let moreMenu = NSMenu()
    private let zoomMenuItem = NSMenuItem(title: "放大窗格", action: nil, keyEquivalent: "")
    private let bottomRule = NSBox()
    private var header: PaneHeader?
    /// 目前顯示的窗格；標題列會被重複用在不同窗格上（見 `assign(to:)`）。
    private var pane: PaneID
    /// 按下滑鼠的位置；移動超過門檻就開始拖曳（拖到 Sidebar 的 Workspace 上把終端機搬過去）。
    private var mouseDownLocation: NSPoint?

    /// 標題列背景，與終端機主題的背景色相同；nil 表示沿用系統顏色。
    var paneBackground: NSColor? {
        didSet { applyBackground() }
    }

    override var isFlipped: Bool { true }

    init(pane: PaneID) {
        self.pane = pane
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(pane.description)
        // 標題列是卡片的上半部，負責上方兩個圓角；下方接終端機，維持直角。
        roundCorners(top: true, bottom: false)
        applyBackground()

        // 名稱比照 BridgeMind 用灰色等寬字（使用者 2026-11-22 決定）；作用中窗格的名稱加粗（`update` 設定）。
        titleLabel.font = Typography.data
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        directoryLabel.lineBreakMode = .byTruncatingHead
        // 窗格變窄時先讓出目錄，再讓出名稱。
        directoryLabel.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)

        agentIcon.identifier = NSUserInterfaceItemIdentifier("codingAgentIcon")
        agentIcon.imageScaling = .scaleProportionallyUpOrDown
        agentIcon.isHidden = true
        agentIcon.setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            agentIcon.widthAnchor.constraint(equalToConstant: Self.agentIconSize),
            agentIcon.heightAnchor.constraint(equalToConstant: Self.agentIconSize),
        ])

        // agentIcon 固定 14×14 放不下文字，所以 SSH 標記是獨立的標籤。
        sshLabel.identifier = NSUserInterfaceItemIdentifier("sshToken")
        sshLabel.font = Typography.token
        sshLabel.textColor = .secondaryLabelColor
        sshLabel.isHidden = true
        sshLabel.setAccessibilityElement(false)
        sshLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        directoryLabel.identifier = NSUserInterfaceItemIdentifier("paneDirectory")

        configureButtons()
        configureMoreMenu()

        let texts = NSStackView(views: [badge, agentIcon, sshLabel, subagentCount, titleLabel, directoryLabel])
        texts.spacing = Spacing.tight
        let buttons = NSStackView(views: [moreButton, zoomButton, splitButton, closeButton])
        buttons.spacing = Spacing.tight
        buttons.setHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [texts, NSView(), buttons])
        row.spacing = Spacing.small
        row.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.gutter, bottom: 0, right: Spacing.small)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        bottomRule.boxType = .separator
        bottomRule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bottomRule)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomRule.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomRule.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomRule.heightAnchor.constraint(equalToConstant: 1),
        ])

        subagentCount.onClick = { [weak self] in self?.onAction?(.showSubagents) }
        badge.setAccessibilityElement(false)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PaneHeaderView 不支援從 Interface Builder 建立")
    }

    /// 改給另一個窗格使用。內容會在下一次 `update` 時整個重新套用。
    func assign(to pane: PaneID) {
        self.pane = pane
        identifier = NSUserInterfaceItemIdentifier(pane.description)
        header = nil
    }

    /// 檔案窗格分走部分寬度時，窄終端機仍可用更多動作選單操作。
    func setCompactActions(_ compact: Bool) {
        zoomButton.isHidden = compact
        splitButton.isHidden = compact
        closeButton.isHidden = compact
    }

    func update(_ newHeader: PaneHeader, isActive: Bool) {
        titleLabel.font = isActive ? Typography.dataEmphasized : Typography.data
        guard newHeader != header else { return }
        header = newHeader

        badge.status = newHeader.status
        agentIcon.image = newHeader.codingAgent?.icon
        agentIcon.contentTintColor = newHeader.codingAgent?.iconTint
        agentIcon.toolTip = newHeader.codingAgent?.displayName
        agentIcon.setAccessibilityLabel(newHeader.codingAgent?.displayName)
        agentIcon.isHidden = newHeader.codingAgent == nil
        subagentCount.badge = newHeader.agentBadge
        titleLabel.stringValue = newHeader.title
        titleLabel.toolTip = newHeader.title
        let shownDirectory = newHeader.sshDestination ?? newHeader.directory
        sshLabel.isHidden = newHeader.sshDestination == nil
        directoryLabel.stringValue = shownDirectory
        directoryLabel.toolTip = shownDirectory
        setAccessibilityLabel(
            [newHeader.codingAgent?.displayName, subagentCount.spokenText, newHeader.title,
             newHeader.status?.spokenName, newHeader.sshDestination.map { "SSH，\($0)" } ?? newHeader.directory]
                .compactMap { $0 }.joined(separator: "，"))

        let zoomTitle = newHeader.isZoomed ? "還原窗格" : "放大窗格"
        zoomButton.image = NSImage(
            systemSymbolName: newHeader.isZoomed
                ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            accessibilityDescription: zoomTitle)
        zoomButton.toolTip = "\(zoomTitle)（⇧⌘↩）"
        zoomButton.setAccessibilityLabel(zoomTitle)
        zoomButton.isEnabled = newHeader.canZoom
        zoomMenuItem.title = zoomTitle
        zoomMenuItem.isEnabled = newHeader.canZoom
        closeButton.setAccessibilityLabel("關閉窗格：\(newHeader.title)")
    }

    // MARK: - 互動

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = event.locationInWindow
        onAction?(.activate)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation, TerminalTransfer.isDrag(from: start, to: event.locationInWindow) else {
            return
        }
        mouseDownLocation = nil
        TerminalTransfer.pane(pane).beginDragging(from: self, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        switch sender {
        case moreButton:
            // 點在按鈕裡面的滑鼠點擊在 mouseDown 就彈出了（見 `configureMoreMenu`）。會走到這裡的是鍵盤、VoiceOver，
            // 以及點在外框邊緣外一點、系統仍算按到按鈕的點擊（不經 mouseDown）；後者照樣用滑鼠事件走內容選單。
            // 等 action 處理完才彈出，不在 action 當下開選單。
            let event = Self.contextMenuEvent(for: NSApp.currentEvent)
            RunLoop.afterCurrentEvent { [weak self, weak sender] in
                guard let self, let sender, sender.window != nil else { return }
                presentMoreMenu(moreMenu, event, sender)
            }
        case zoomButton:
            onAction?(.toggleZoom)
        case splitButton:
            onAction?(.splitRight)
        default:
            onAction?(.close)
        }
    }

    /// action 當下的事件若是滑鼠點擊，做出同位置、同視窗的左鍵 mouseDown 給內容選單用；鍵盤或沒有事件時為 nil。
    static func contextMenuEvent(for event: NSEvent?) -> NSEvent? {
        guard let event, [.leftMouseDown, .leftMouseUp].contains(event.type) else { return nil }
        return NSEvent.mouseEvent(
            with: .leftMouseDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            eventNumber: event.eventNumber, clickCount: 1, pressure: 1)
    }

    @objc private func menuItemChosen(_ sender: NSMenuItem) {
        guard let action = Self.menuActions[sender.tag] else { return }
        onAction?(action)
    }

    // MARK: - 私有輔助

    /// 選單項目的 tag 對應的動作。
    private static let menuActions: [Int: PaneHeaderAction] = [
        0: .splitRight, 1: .splitDown, 2: .toggleZoom, 3: .close,
    ]

    private func configureButtons() {
        let buttons: [(NSButton, String)] = [
            (moreButton, "更多窗格動作"),
            (zoomButton, "放大窗格"),
            (splitButton, "向右分割"),
            (closeButton, "關閉窗格"),
        ]
        for (button, label) in buttons {
            button.target = self
            button.action = #selector(buttonPressed(_:))
            button.toolTip = label
            button.setAccessibilityLabel(label)
        }
        splitButton.toolTip = "向右分割（⌘D）"
        splitButton.image?.accessibilityDescription = "向右分割"
        closeButton.toolTip = "關閉窗格（⌘W）"
    }

    private func configureMoreMenu() {
        moreMenu.autoenablesItems = false
        let items = [
            NSMenuItem(title: "向右分割", action: nil, keyEquivalent: ""),
            NSMenuItem(title: "向下分割", action: nil, keyEquivalent: ""),
            zoomMenuItem,
            NSMenuItem(title: "關閉窗格", action: nil, keyEquivalent: ""),
        ]
        for (tag, item) in items.enumerated() {
            item.tag = tag
            item.target = self
            item.action = #selector(menuItemChosen(_:))
            if tag == 3 { moreMenu.addItem(.separator()) }
            moreMenu.addItem(item)
        }
        moreButton.menu = moreMenu
        // 左鍵也在 mouseDown 用那次事件彈出系統內容選單（跟右鍵同一條路）。經按鈕 action 彈出時，
        // 外接 1x 螢幕上選單一開就被關掉（2026-11-22 實機：右鍵正常、左鍵不行，內建螢幕兩者都正常）。
        (moreButton as? PixelAlignedIconButton)?.onMouseDown = { [weak self] event in
            guard let self else { return }
            presentMoreMenu(moreMenu, event, moreButton)
        }
    }

    private func applyBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (paneBackground ?? MainWindowSurface.windowPanel).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
    }

    static func iconButton(_ symbol: String, fixedSize: Bool = true) -> NSButton {
        let button = PixelAlignedIconButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(),
            target: nil, action: nil)
        button.isBordered = false
        // 符號照設定的字級與原本的長寬比畫在中央；按鈕高度若跟著各符號的內建尺寸走，
        // 縮放後四顆按鈕的大小與比例會不一致（放大箭頭被壓進 12pt 高的框）。
        button.imageScaling = .scaleNone
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        button.contentTintColor = .secondaryLabelColor
        if fixedSize {
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: iconButtonSize),
                button.heightAnchor.constraint(equalToConstant: iconButtonSize),
            ])
        }
        return button
    }
}

extension PaneHeaderView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        TerminalTransfer.sourceOperationMask(for: context)
    }
}
