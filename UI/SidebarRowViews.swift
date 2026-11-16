import AppKit
import QuartzCore

extension SidebarRowGaps {
    /// 群組前後的留白：群組之間只靠留白分開，不畫線。
    static let height: CGFloat = 10

    /// 這一列上方留白的高度。
    var topHeight: CGFloat { above ? Self.height : 0 }
    /// 這一列下方留白的高度。
    var bottomHeight: CGFloat { below ? Self.height : 0 }
}

/// Sidebar 的列框：群組前後的留白算在列高裡，由列框把 cell 放在留白以外；選取卡片也畫在這裡。
///
/// 卡片是無彩淺灰底、1pt 細框、10pt 圓角，沒有陰影；Sidebar 有鍵盤焦點時細框改用強調色。
/// 卡片是無彩的灰，不是狀態色，不違反 One Plate Rule；文字維持一般顏色，不反白。
/// source list 的選取由系統以 visual effect 畫出，沒辦法改成卡片，所以表格關掉系統選取，改在列框裡放一層 View。
///
/// 選取的 Workspace 有 SSH 列時，卡片由各列的列框各畫一段（`SidebarCardSegment`），接起來是一張卡片：
/// 每一段先裁切成這一列看得到的範圍，卡片本身往相鄰的列多伸出一截，接縫上的橫線與圓角就被裁掉，
/// 圓角只留在整張卡片的上下兩端。卡片不包到留白。
class SidebarTableRowView: NSTableRowView {
    static let cornerRadius: CGFloat = 10
    /// 卡片左右離 Sidebar 邊緣 4pt。
    static let cardSideInset = Spacing.tight

    /// 整張卡片的上下兩端離列（扣掉留白）的距離。SSH 列是 0：卡片的下段貼齊列底，`SSH` 字樣下方才不會擠。
    var cardEndInset: CGFloat = 0 {
        didSet { needsLayout = true }
    }

    var gaps = SidebarRowGaps() {
        didSet { if gaps != oldValue { needsLayout = true } }
    }

    var cardSegment: SidebarCardSegment? {
        didSet {
            guard cardSegment != oldValue else { return }
            updateCard()
            needsLayout = true
        }
    }

    /// Sidebar 有鍵盤焦點：細框改用強調色。由清單統一設定，卡片的每一段才會一致。
    var isCardFocused = false {
        didSet { if isCardFocused != oldValue { updateCard() } }
    }

    var isShowingCard: Bool { cardSegment != nil }
    /// 測試用：卡片在這一列看得到的範圍（列框座標，原點在上）。
    var visibleCardFrame: NSRect? { isShowingCard ? cardClip.frame : nil }
    /// 測試用：卡片哪幾個角是圓角（卡片的座標，y 朝上：MaxY 是上緣）。
    var cardRoundedCorners: CACornerMask { card.layer?.maskedCorners ?? [] }
    /// 測試用：卡片細框的顏色。
    private(set) var cardBorderColor: NSColor = .tertiaryLabelColor

    /// 卡片是淺灰底，選取列的文字不反白。
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    /// 裁切成這一列看得到的卡片範圍。
    private let cardClip = NSView()
    private let card = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cardClip.wantsLayer = true
        cardClip.layer?.masksToBounds = true
        cardClip.isHidden = true
        card.wantsLayer = true
        card.layer?.cornerRadius = Self.cornerRadius
        card.layer?.borderWidth = 1
        cardClip.addSubview(card)
        addSubview(cardClip, positioned: .below, relativeTo: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SidebarTableRowView 不支援從 Interface Builder 建立")
    }

    /// 這個點（列框座標）落在上方或下方的留白裡。留白不屬於任何項目，點在這裡不該觸發這一列的動作。
    func isInGap(_ point: NSPoint) -> Bool {
        bounds.contains(point) && !contentRect.contains(point)
    }

    /// 扣掉上下留白的範圍。列框是 flipped（原點在上），上方留白在 minY 那一側。
    private var contentRect: NSRect {
        NSRect(
            x: bounds.minX, y: bounds.minY + gaps.topHeight, width: bounds.width,
            height: max(0, bounds.height - gaps.topHeight - gaps.bottomHeight))
    }

    /// cell 從上方留白下面開始，高度扣掉上下留白。
    /// 框在這裡直接算、不加 constraint；cell 裡的內容和沒有留白的列完全相同。
    override func layout() {
        super.layout()
        let content = contentRect
        if let cell = view(atColumn: 0) as? NSView {
            cell.frame = NSRect(x: cell.frame.minX, y: content.minY, width: cell.frame.width, height: content.height)
        }
        layoutCard(in: content)
    }

    private func layoutCard(in content: NSRect) {
        guard let segment = cardSegment else { return }
        var visible = content.insetBy(dx: Self.cardSideInset, dy: 0)
        if segment.isTopEnd {
            visible.origin.y += cardEndInset
            visible.size.height -= cardEndInset
        }
        if segment.isBottomEnd { visible.size.height -= cardEndInset }
        cardClip.frame = visible

        // cardClip 不是 flipped（y 朝上）：上方接縫在 maxY、下方接縫在 minY。
        // 伸出圓角半徑加外框寬度：`maskedCorners` 已經拿掉接縫上的圓角，但離屏繪製（`cacheDisplay`）不支援它，
        // 伸出這麼多，接縫上的圓角和橫線在任何繪製方式下都會被裁掉。
        let overhang = Self.cornerRadius + (card.layer?.borderWidth ?? 1)
        var frame = cardClip.bounds
        if !segment.isTopEnd { frame.size.height += overhang }
        if !segment.isBottomEnd {
            frame.origin.y -= overhang
            frame.size.height += overhang
        }
        card.frame = frame
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCard()
    }

    /// layer 的 CGColor 不會跟著外觀與強調色更新，卡片或外觀改變時重新套用。
    /// 底色與 Inspector 分組卡片同一類（無彩、半透明），在淺色與深色材質上都看得出來。
    private func updateCard() {
        cardClip.isHidden = cardSegment == nil
        guard let segment = cardSegment else { return }
        var corners: CACornerMask = []
        if segment.isTopEnd { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        if segment.isBottomEnd { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        card.layer?.maskedCorners = corners
        cardBorderColor = isCardFocused ? .controlAccentColor : .tertiaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            card.layer?.borderColor = cardBorderColor.cgColor
        }
    }
}

private extension SidebarCardSegment {
    /// 整張卡片的上端在這一列。
    var isTopEnd: Bool { self == .whole || self == .top }
    /// 整張卡片的下端在這一列。
    var isBottomEnd: Bool { self == .whole || self == .bottom }
}

/// Workspace 列的列框：卡片上下各內縮 4pt（卡片高 52pt，相鄰兩列之間留 8pt）。
final class WorkspaceTableRowView: SidebarTableRowView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cardEndInset = Spacing.tight
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WorkspaceTableRowView 不支援從 Interface Builder 建立")
    }
}

/// Sidebar 的群組列，像 Orca 的專案列：資料夾圖示、粗體的 Project 名稱，右側是收合時的整組狀態、成員數、列尾 chevron。
///
///     <folder.fill> l1-ems               [WAIT] 5 個 ›
///
/// 父層在左、子層在右：資料夾圖示從狀態欄左緣開始（和 Workspace 列狀態符號的左緣、WORKSPACES 標題同一條線），
/// 名稱緊接在後面，所以群組名稱在成員名稱的左邊。群組列是標題，不佔狀態欄（The Fixed Column Rule 的例外）。
/// 收合時成員全部收起，誰在等你要看這裡的整組狀態：WAIT、FAIL 用完整樣式（WAIT 是色塊），其他狀態只有符號；
/// 展開時成員各自有狀態，這裡不顯示也不留寬。
/// 右側只寫成員數、不寫成員的 ⌘ 編號範圍：「5 個 · ⌘2–6」的 6 會被看成數量，範圍也會把 220pt 下限的名稱擠掉。
final class SidebarGroupRowView: NSTableCellView {
    /// 群組列只有 32pt，選取卡片（選取的成員被收起來時）上下只內縮 2pt。
    static let cardEndInset = Spacing.hairline

    /// VoiceOver 的「按下」；回傳是否有處理。點擊不走這裡，由表格的動作處理。
    var onPress: (() -> Bool)?
    /// 選取的 Workspace 收在這個收合的群組裡（卡片畫在這一列）。表格這時沒有選取列，語音要說出來。
    var containsSelectedWorkspace = false {
        didSet { if containsSelectedWorkspace != oldValue { updateAccessibilityLabel() } }
    }

    private let folderIcon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let badge = StatusBadge()
    /// 收合時全部成員的終端機計數，規則和 Workspace 列相同（`StatusTally`）。
    private let tallyView = StatusTallyView()
    private let countLabel = Typography.dataLabel()
    private let chevron = NSImageView()
    private var group: SidebarGroup?
    private var tally = StatusTally([])
    private weak var line: NSStackView?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        folderIcon.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)
        folderIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        folderIcon.contentTintColor = .secondaryLabelColor
        nameLabel.font = Typography.textEmphasized
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        chevron.contentTintColor = .secondaryLabelColor
        // 名稱太長時截斷的是名稱，圖示、狀態（StatusBadge 自己就不壓縮）、成員數與 chevron 維持完整。
        for view in [folderIcon, countLabel, chevron] as [NSView] {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            view.setAccessibilityElement(false)
        }

        let line = NSStackView(views: [folderIcon, nameLabel, NSView(), badge, tallyView, countLabel, chevron])
        line.spacing = Spacing.tight
        line.setCustomSpacing(Spacing.small, after: nameLabel)
        // 計數和成員數都是數字，多留一點距離，免得「● 2  ◐ 3  2 個」看成一串。
        line.setCustomSpacing(Spacing.small, after: tallyView)
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        self.line = line
        // Workspace 列的狀態欄往左外推 4pt，裡面的符號再內縮 4pt，符號就落在 `rowContentIndent`；圖示直接從這裡開始。
        let indent = WorkspaceSidebarViewController.rowContentIndent
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -indent),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SidebarGroupRowView 不支援從 Interface Builder 建立")
    }

    override func layout() {
        super.layout()
        if let line { tallyView.fit(alongside: nameLabel, in: line) }
    }

    /// previousStatus：這個群組上一輪的狀態（由清單提供，重載會換成新的 cell，不能看 cell 自己顯示過什麼）。
    func configure(_ group: SidebarGroup, tally: StatusTally, previousStatus: SessionStatus?) {
        self.group = group
        self.tally = tally
        tallyView.show(tally)
        let status = group.collapsedStatus
        // WAIT、FAIL 需要使用者處理，用完整樣式（WAIT 是色塊、FAIL 寫出狀態字）；其他狀態只放符號，名稱才有空間。
        // 先設樣式：閃爍只在完整樣式下播放。
        badge.style = status == .waiting || status == .failed ? .full : .glyph
        badge.setStatus(status, previous: previousStatus)
        // StatusBadge 設定狀態時會取消隱藏，所以在 setStatus 之後才隱藏；隱藏的欄位由 NSStackView 收掉，不留寬。
        badge.isHidden = status == nil
        // cell 會重用，不留舊狀態的 tooltip，滑過去看到的是群組列自己的。
        badge.toolTip = status?.spokenName
        nameLabel.stringValue = group.name
        countLabel.stringValue = "\(group.memberCount) 個"
        chevron.image = NSImage(
            systemSymbolName: group.isCollapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        toolTip = "\(group.name)\n\(group.memberCount) 個 Workspace"
        updateAccessibilityLabel()
    }

    private func updateAccessibilityLabel() {
        guard let group else { return }
        let waiting = group.waitingCount > 0 ? "\(group.waitingCount) 個在等你" : nil
        // 「在等你」數的是 Workspace，計數數的是終端機，加上「終端機」才分得出來。
        let terminals = tally.spokenText.map { "終端機 \($0)" }
        let selection = containsSelectedWorkspace ? "含目前的 Workspace" : nil
        let spoken = [
            group.name, "群組", "\(group.memberCount) 個 Workspace", waiting, terminals, selection,
            group.isCollapsed ? "已收合" : "已展開",
        ].compactMap { $0 }
        setAccessibilityLabel(spoken.joined(separator: "，"))
    }

    override func accessibilityPerformPress() -> Bool {
        onPress?() ?? false
    }
}
