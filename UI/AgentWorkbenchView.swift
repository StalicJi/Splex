import AppKit

/// Inspector 的「AI 窗格」區段：卡片外的區段標題與數量，下面每個 Claude Code／Codex 窗格一張 `AgentPaneCardView`。
///
/// 卡片依 `sessionID` 保留：每秒更新、窗格組成不變時只更新每張卡片的內容，不拆掉重建，畫面不閃爍；
/// 組成或順序改變時才重排。卡片多時整個區段在 Inspector 內捲動，不撐高視窗。
/// 作用中窗格改變時把它的卡片捲到可見範圍；沒變時保留使用者自己捲到的位置。
@MainActor
final class AgentWorkbenchView: NSView {
    /// Inspector 很窄時：標題列縮排變小，卡片改用精簡版面。
    var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            applyCompact()
        }
    }

    /// 點卡片（或 VoiceOver 按下）時呼叫，帶那張卡片的終端機。
    var onReveal: ((SessionID) -> Void)?

    var showsDetails = true {
        didSet {
            guard showsDetails != oldValue else { return }
            applyDetails()
        }
    }

    /// 待辦多時，為 AI 窗格清單保留至少一列可捲動的空間。
    var keepsRowsVisible: Bool {
        get { minimumScrollHeight.isActive }
        set { minimumScrollHeight.isActive = newValue }
    }

    /// 顯示順序（Tab 順序，同一 Tab 內照窗格版面順序）。
    private(set) var cards: [AgentPaneCardView] = []

    private let titleLabel = NSTextField(labelWithString: "")
    /// 標題列右側由左到右的「狀態符號＋數量」，整組是一個語音元素。
    private let countGroup = NSStackView()
    private let detailsButton = NSButton(title: "", target: nil, action: nil)
    private var shownStatusCounts: [AgentPaneSummary.StatusCount] = []
    private let header: NSStackView
    private let emptyLabel = NSTextField(wrappingLabelWithString: "沒有 Claude Code 或 Codex 窗格。")
    private let cardStack = NSStackView()
    private let activeCardHalo = AccentHaloView()
    /// Inspector 的實色面板，工作台的捲動區及留白可以顯示完整光暈。
    weak var haloBoundary: NSView?
    private var contrastOverride: Bool?
    var increasesContrast: Bool {
        get { contrastOverride ?? chromeIncreasesContrast }
        set {
            contrastOverride = newValue
            updateActiveCardHalo()
        }
    }
    private let scroll: VerticalScrollView
    private lazy var minimumScrollHeight: NSLayoutConstraint = {
        let constraint = scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        constraint.priority = .defaultHigh
        return constraint
    }()
    /// 標題列與空狀態說明左右各縮排一個卡片內距，與卡片內文字從同一條線開始。
    private var insetWidthConstraints: [NSLayoutConstraint] = []
    private var cardsBySession: [SessionID: AgentPaneCardView] = [:]
    private var activeSessionID: SessionID?
    private var needsScrollToActive = false
    private var isScrollToActiveScheduled = false

    override init(frame frameRect: NSRect) {
        header = NSStackView(views: [titleLabel, NSView(), countGroup, detailsButton])
        scroll = VerticalScrollView(content: cardStack)
        super.init(frame: frameRect)
        clipsToBounds = false

        titleLabel.attributedStringValue = Typography.sectionHeaderText("AI 窗格")
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 區段名稱已經是整個區段的語音名稱，不再單獨念一次。
        titleLabel.setAccessibilityElement(false)
        countGroup.identifier = NSUserInterfaceItemIdentifier("agentPaneCount")
        countGroup.spacing = Spacing.small
        countGroup.alignment = .centerY
        countGroup.setContentHuggingPriority(.required, for: .horizontal)
        countGroup.setContentCompressionResistancePriority(.required, for: .horizontal)
        countGroup.setAccessibilityElement(true)
        countGroup.setAccessibilityRole(.staticText)
        header.spacing = Spacing.tight
        header.alignment = .firstBaseline
        detailsButton.isBordered = false
        detailsButton.target = self
        detailsButton.action = #selector(toggleDetails)
        detailsButton.identifier = NSUserInterfaceItemIdentifier("agentPaneDetailsToggle")
        detailsButton.widthAnchor.constraint(equalToConstant: 18).isActive = true
        detailsButton.heightAnchor.constraint(equalToConstant: 16).isActive = true

        emptyLabel.font = Typography.text
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isSelectable = false

        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = Spacing.gutter
        scroll.prefersContentHeight()

        let column = NSStackView(views: [header, emptyLabel, scroll])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = Spacing.tight
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(activeCardHalo)
        addSubview(column)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateActiveCardHalo),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        observeHaloFrame(of: cardStack)
        if let document = scroll.documentView { observeHaloFrame(of: document) }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        insetWidthConstraints = [header, emptyLabel].map { $0.widthAnchor.constraint(equalTo: column.widthAnchor) }
        NSLayoutConstraint.activate(insetWidthConstraints + [
            column.topAnchor.constraint(equalTo: topAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("AI 窗格")
        applyCompact()
        applyDetails()
        show([], now: Date())
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("AgentWorkbenchView 不支援從 Interface Builder 建立")
    }

    /// `InspectorViewController` 在切換 Workspace／Tab／窗格時，以及 `AgentMonitor` 每讀完一輪時呼叫。
    func show(_ summaries: [AgentPaneSummary], now: Date) {
        let sessionIDs = summaries.map(\.sessionID)
        if sessionIDs != cards.compactMap(\.summary?.sessionID) {
            arrangeCards(for: sessionIDs)
        }
        for (card, summary) in zip(cards, summaries) {
            card.show(summary, now: now)
        }

        showStatusCounts(AgentPaneSummary.statusCounts(of: summaries))
        emptyLabel.isHidden = !summaries.isEmpty
        scroll.isHidden = summaries.isEmpty
        detailsButton.isHidden = summaries.isEmpty

        let active = summaries.first(where: \.isActive)?.sessionID
        if active != activeSessionID {
            activeSessionID = active
            needsScrollToActive = active != nil
            needsLayout = true
        }
        updateActiveCardHalo()
    }

    /// 每秒都會呼叫；數量沒變就不重建。
    private func showStatusCounts(_ counts: [AgentPaneSummary.StatusCount]) {
        countGroup.isHidden = counts.isEmpty
        guard counts != shownStatusCounts else { return }
        shownStatusCounts = counts
        countGroup.setViews(counts.map(makeCountEntry), in: .leading)
        let description = counts.isEmpty ? nil : AgentPaneSummary.statusCountsDescription(counts)
        countGroup.toolTip = description
        countGroup.setAccessibilityLabel(description)
    }

    private func makeCountEntry(_ statusCount: AgentPaneSummary.StatusCount) -> NSStackView {
        let badge = StatusBadge()
        badge.status = statusCount.status
        // 提示與語音由整組統一說明，個別符號不再各念一次。
        badge.toolTip = nil
        let number = Typography.dataLabel("\(statusCount.count)")
        let entry = NSStackView(views: [badge, number])
        entry.spacing = Spacing.hairline
        entry.alignment = .centerY
        return entry
    }

    /// 作用中窗格沒變也捲到它的卡片，例如點作用中窗格的「子代理 N」、Inspector 展開時。
    func revealActiveCard() {
        guard activeSessionID != nil else { return }
        needsScrollToActive = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        updateActiveCardHalo()
        scheduleScrollToActiveCard()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateActiveCardHalo()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateActiveCardHalo()
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        updateActiveCardHalo()
    }

    /// 只替完整可見的卡片畫效果，並把光暈留在捲動區下方，讓它能跨過捲動區邊緣。
    @objc private func updateActiveCardHalo() {
        guard let activeSessionID, let card = cardsBySession[activeSessionID],
              let document = scroll.documentView, !scroll.isHidden else {
            activeCardHalo.isHidden = true
            return
        }
        let visible = scroll.documentVisibleRect
        let rect = card.convert(card.bounds, to: document)
        guard !rect.isEmpty, visible.insetBy(dx: -0.001, dy: -0.001).contains(rect) else {
            activeCardHalo.isHidden = true
            return
        }
        let drawableBounds = haloBoundary.map { convert($0.bounds, from: $0) } ?? bounds
        activeCardHalo.apply(card: card.convert(card.bounds, to: self), cornerRadius: InspectorGroup.cornerRadius,
                             in: drawableBounds, style: .inspector,
                             appearance: effectiveAppearance, increasesContrast: increasesContrast)
    }

    private func observeHaloFrame(of view: NSView) {
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateActiveCardHalo),
                                               name: NSView.frameDidChangeNotification, object: view)
    }

    /// 作用中窗格改變後的排版：排版途中不能再強制排版（巢狀排版曾讓 App 卡住），
    /// 等這次排版結束、卡片都排好位置後再捲；同一輪只排一次。
    private func scheduleScrollToActiveCard() {
        guard needsScrollToActive, !isScrollToActiveScheduled, window != nil else { return }
        isScrollToActiveScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isScrollToActiveScheduled = false
            scrollActiveCardIntoViewIfNeeded()
        }
    }

    /// 不在視窗裡或 Inspector 收起（寬度是 0）時不算捲過，留到展開後的排版再捲。
    private func scrollActiveCardIntoViewIfNeeded() {
        guard needsScrollToActive, window != nil, let activeSessionID, let card = cardsBySession[activeSessionID] else { return }
        scroll.layoutSubtreeIfNeeded()
        guard scroll.contentView.bounds.width > 0, scroll.contentView.bounds.height > 0 else { return }
        needsScrollToActive = false
        card.scrollToVisible(card.bounds)
    }

    /// 依新的順序重排；沿用既有的卡片，新的窗格才建立，消失的窗格移除卡片。
    private func arrangeCards(for sessionIDs: [SessionID]) {
        let remaining = Set(sessionIDs)
        for (sessionID, card) in cardsBySession where !remaining.contains(sessionID) {
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: card)
            card.removeFromSuperview()
            cardsBySession[sessionID] = nil
        }
        cards = sessionIDs.map { cardsBySession[$0] ?? makeCard(for: $0) }
        cardStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for card in cards {
            cardStack.addArrangedSubview(card)
            // 垂直 NSStackView 不保證子 View 撐滿寬度，明確指定。
            card.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
        }
    }

    private func makeCard(for sessionID: SessionID) -> AgentPaneCardView {
        let card = AgentPaneCardView()
        observeHaloFrame(of: card)
        card.isCompact = isCompact
        card.showsDetails = showsDetails
        card.onActivate = { [weak self] in self?.onReveal?(sessionID) }
        cardsBySession[sessionID] = card
        return card
    }

    private func applyCompact() {
        let padding = isCompact ? InspectorGroup.compactPadding : InspectorGroup.padding
        insetWidthConstraints.forEach { $0.constant = -padding * 2 }
        cards.forEach { $0.isCompact = isCompact }
    }

    @objc private func toggleDetails() { showsDetails.toggle() }

    private func applyDetails() {
        let label = showsDetails ? "收起窗格詳細資料" : "展開窗格詳細資料"
        let name = showsDetails ? "chevron.up" : "chevron.down"
        detailsButton.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        detailsButton.contentTintColor = .secondaryLabelColor
        detailsButton.toolTip = label
        detailsButton.setAccessibilityLabel(label)
        cardStack.spacing = showsDetails ? Spacing.gutter : Spacing.tight
        cards.forEach { $0.showsDetails = showsDetails }
    }
}
