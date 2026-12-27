import AppKit

/// Workspace 內的 Tab 列，像 tmux 的 window list：`1 zsh  2 claude ●  3 build ⊘`。
///
/// - 選取中的 Tab 用 Chrome 選取底色與青色底線，未選取的 Tab 只在滑過時顯示底色。
/// - 狀態只在需要時出現：執行中不標示，需要注意、已結束、啟動失敗才在名稱後面加上狀態符號。
/// - Tab 多到放不下時可以水平捲動，選取中的 Tab 會自動捲到看得見的位置。
/// - VoiceOver 以分頁群組與選項按鈕呈現；關閉按鈕只在選取中或滑鼠移入時出現。
@MainActor
final class TabStripView: NSView {
    struct Item: Equatable {
        let id: TabID
        let title: String
        /// 作用中窗格的狀態；nil 表示沒有終端機。
        let status: SessionStatus?
        var indicator: StatusIndicator? = nil
        var canClose = true
    }

    var onSelect: ((TabID) -> Void)?
    var onClose: ((TabID) -> Void)?
    /// 右鍵選單「重新命名…」或雙擊 Tab。
    var onRename: ((TabID) -> Void)?
    var onNewTab: (() -> Void)?
    var addTitle = "新增 Tab（⌘T）" {
        didSet {
            addButton.toolTip = addTitle
            addButton.setAccessibilityLabel(addTitle)
        }
    }
    var endTitle: String?
    var onOpenAddMenu: ((NSView) -> Void)?

    private lazy var addButton = NSButton(
        image: NSImage(systemSymbolName: "plus", accessibilityDescription: "新增 Tab") ?? NSImage(),
        target: self, action: #selector(newTab))

    /// 把窗格或 Tab 拖到 Tab 列上時，交給它變成新 Tab（或重新排序）。
    weak var dropHandler: TerminalDropHandling?

    /// 拖著終端機停在某個 Tab 上這麼久，就切到那個 Tab，接著可以放進它的窗格旁。
    static let springLoadDelay: TimeInterval = 0.5

    private let stack = NSStackView()
    /// 拖曳中標出新 Tab 會插在哪兩個 Tab 之間。
    private let insertionIndicator = TabInsertionIndicatorView()
    private var springLoad: (tabID: TabID, timer: Timer)?
    private let scrollView = NSScrollView()
    private static let addButtonWidth: CGFloat = 24
    static let minimumWidthForSelectedTab = TabItemView.minimumWidthWithStatus + addButtonWidth + Spacing.small
    // 工具列以約 50 的優先度量最小寬度，Tab 的原寬只在實際排版時使用。
    private lazy var preferredViewportWidth = scrollView.widthAnchor.constraint(equalToConstant: 0).withPriority(.init(47))
    private var needsToRevealSelection = false
    /// 測試用：目前顯示的 Tab 與各自的旗標（執行中不畫符號，只看 View 分不出來）。
    private(set) var items: [Item] = []
    private var selectedID: TabID?
    /// 依序對應 `items` 的 Tab View。切換 Workspace 時重用這些 View 只換內容，不重新建立。
    private var tabViews: [TabItemView] = []
    /// Tab 變少時拿下來的 View，Tab 變多時優先取用。
    private var spareTabViews: [TabItemView] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tab")

        stack.orientation = .horizontal
        stack.spacing = Spacing.hairline
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.small, bottom: 0, right: Spacing.small)
        let documentView = FlippedView()
        documentView.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        addButton.isBordered = false
        addButton.contentTintColor = .secondaryLabelColor
        addButton.toolTip = "新增 Tab（⌘T）"
        addButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scrollView)
        addSubview(addButton)
        registerForDraggedTypes([TerminalTransfer.pasteboardType])
        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            addButton.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            addButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.small),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: Self.addButtonWidth),
            preferredViewportWidth,
            documentView.topAnchor.constraint(equalTo: clip.topAnchor),
            documentView.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            documentView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            stack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: documentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
        ])
    }

    static let height: CGFloat = 28

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TabStripView 不支援從 Interface Builder 建立")
    }

    func update(items: [Item], selectedID: TabID?) {
        guard items != self.items || selectedID != self.selectedID else { return }
        self.items = items
        self.selectedID = selectedID
        while tabViews.count > items.count {
            let tab = tabViews.removeLast()
            stack.removeArrangedSubview(tab)
            tab.removeFromSuperview()
            spareTabViews.append(tab)
        }
        while tabViews.count < items.count {
            let tab = spareTabViews.popLast() ?? makeTabView()
            stack.addArrangedSubview(tab)
            tabViews.append(tab)
        }
        for (index, (tab, item)) in zip(tabViews, items).enumerated() {
            tab.configure(item: item, number: index + 1, isSelected: item.id == selectedID, endTitle: endTitle)
            // 掛在整個 Tab 上，右鍵點到文字以外的內距也有選單。
            tab.menu = contextMenu(for: item.id)
            tab.selectButton.menu = tab.menu
        }
        updateTabWidths()
        needsToRevealSelection = true
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged {
            updateTabWidths()
            needsToRevealSelection = true
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        guard needsToRevealSelection else { return }
        needsToRevealSelection = false
        scrollView.layoutSubtreeIfNeeded()
        if let selected = tabViews.first(where: \.isSelected) {
            selected.scrollToVisible(selected.bounds)
        }
    }

    private func updateTabWidths() {
        let available = bounds.width - Self.addButtonWidth - Spacing.small
        let stackInsets = stack.edgeInsets.left + stack.edgeInsets.right
        let gaps = CGFloat(max(0, tabViews.count - 1)) * stack.spacing
        let accessories = tabViews.reduce(0) { $0 + $1.accessoryWidth }
        let widths = tabViews.map(\.naturalTitleWidth)
        let fixedWidth = stackInsets + gaps + accessories
        let naturalWidth = widths.reduce(fixedWidth, +)
        if preferredViewportWidth.constant != naturalWidth { preferredViewportWidth.constant = naturalWidth }
        var remainingWidth = available - fixedWidth
        var remainingCount = widths.count
        var cap = TabItemView.maximumTitleWidth
        // 先扣掉短名稱的原寬，剩下的長名稱平分可用空間。
        for width in widths.sorted() {
            let share = remainingWidth / CGFloat(remainingCount)
            if width > share {
                cap = max(TabItemView.minimumTitleWidth, share)
                break
            }
            remainingWidth -= width
            remainingCount -= 1
        }
        for (tab, width) in zip(tabViews, widths) {
            tab.setTitleWidth(min(width, cap))
        }
    }

    private func makeTabView() -> TabItemView {
        let tab = TabItemView()
        tab.selectButton.target = self
        tab.selectButton.action = #selector(selectTab(_:))
        tab.closeButton.target = self
        tab.closeButton.action = #selector(closeTab(_:))
        tab.selectButton.onDoubleClick = { [weak self] id in self?.onRename?(id) }
        return tab
    }

    private func contextMenu(for id: TabID) -> NSMenu {
        let menu = NSMenu()
        if endTitle == nil {
            menu.addItem(menuItem("重新命名…", #selector(renameTabFromMenu(_:)), for: id))
            menu.addItem(.separator())
        }
        if items.first(where: { $0.id == id })?.canClose == true {
            menu.addItem(menuItem(endTitle ?? "關閉 Tab", #selector(closeTabFromMenu(_:)), for: id))
        }
        return menu
    }

    private func menuItem(_ title: String, _ action: Selector, for id: TabID) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = id
        return item
    }

    @objc private func renameTabFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? TabID else { return }
        onRename?(id)
    }

    @objc private func closeTabFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? TabID else { return }
        onClose?(id)
    }

    private func tabID(of sender: Any?) -> TabID? {
        guard let identifier = (sender as? NSView)?.identifier?.rawValue else { return nil }
        return items.first { $0.id.description == identifier }?.id
    }

    @objc private func selectTab(_ sender: Any?) {
        guard let id = tabID(of: sender) else { return }
        onSelect?(id)
    }

    @objc private func closeTab(_ sender: Any?) {
        guard let id = tabID(of: sender) else { return }
        onClose?(id)
    }

    @objc private func newTab() {
        if let onOpenAddMenu { onOpenAddMenu(addButton) } else { onNewTab?() }
    }

    // MARK: - 拖曳終端機放成新 Tab

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateDrop(for: sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateDrop(for: sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        endDrop()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        endDrop()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { endDrop() }
        guard let transfer = TerminalTransfer(pasteboard: sender.draggingPasteboard) else { return false }
        let destination = TerminalDropDestination.newTab(at: insertionIndex(at: location(of: sender)))
        guard dropHandler?.canDrop(transfer, at: destination) == true else { return false }
        return dropHandler?.drop(transfer, at: destination) ?? false
    }

    private func updateDrop(for info: any NSDraggingInfo) -> NSDragOperation {
        let point = location(of: info)
        let index = insertionIndex(at: point)
        guard let transfer = TerminalTransfer(pasteboard: info.draggingPasteboard),
              dropHandler?.canDrop(transfer, at: .newTab(at: index)) == true else {
            endDrop()
            return []
        }
        showInsertionIndicator(at: index)
        springLoad(tabAt: point, dragging: transfer)
        return .move
    }

    private func endDrop() {
        insertionIndicator.removeFromSuperview()
        springLoad?.timer.invalidate()
        springLoad = nil
    }

    private func location(of info: any NSDraggingInfo) -> NSPoint {
        convert(info.draggingLocation, from: nil)
    }

    /// 游標在哪兩個 Tab 之間：中線在游標左邊的 Tab 數。
    private func insertionIndex(at point: NSPoint) -> Int {
        tabViews.filter { convert($0.bounds, from: $0).midX < point.x }.count
    }

    /// 插入線畫在兩個 Tab 的間隙中間；插在最後時畫在最後一個 Tab 右邊。
    private func showInsertionIndicator(at index: Int) {
        let frames = tabViews.map { convert($0.bounds, from: $0) }
        let x: CGFloat
        if frames.indices.contains(index) {
            x = frames[index].minX - stack.spacing / 2
        } else if let last = frames.last {
            x = last.maxX + stack.spacing / 2
        } else {
            x = Spacing.small
        }
        let height = frames.first?.height ?? bounds.height
        insertionIndicator.frame = CGRect(
            x: x - TabInsertionIndicatorView.width / 2, y: (bounds.height - height) / 2,
            width: TabInsertionIndicatorView.width, height: height)
        if insertionIndicator.superview == nil {
            addSubview(insertionIndicator)
        }
    }

    /// 拖著終端機停在別的 Tab 上一段時間就切過去；移到別處就重新計時。被拖的 Tab 本身不切換。
    private func springLoad(tabAt point: NSPoint, dragging transfer: TerminalTransfer) {
        let hovered = zip(tabViews, items)
            .first { tab, _ in convert(tab.bounds, from: tab).contains(point) }?.1.id
        guard hovered != springLoad?.tabID else { return }
        springLoad?.timer.invalidate()
        springLoad = nil
        guard let hovered, hovered != selectedID, transfer != .tab(hovered) else { return }
        let timer = Timer(timeInterval: Self.springLoadDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.springLoad?.tabID == hovered else { return }
                self.springLoad = nil
                self.onSelect?(hovered)
            }
        }
        // 拖曳中 Run Loop 在 event tracking 模式，要加到 common 模式計時器才會觸發。
        RunLoop.main.add(timer, forMode: .common)
        springLoad = (hovered, timer)
    }
}

/// Tab 列上的插入線；不攔截滑鼠事件。
private final class TabInsertionIndicatorView: NSView {
    static let width: CGFloat = 2

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TabInsertionIndicatorView 不支援從 Interface Builder 建立")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = TechAccent.color.cgColor
        layer?.cornerRadius = Self.width / 2
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 一個 Tab：編號＋名稱（可點選）、狀態符號、關閉按鈕。選取中時與 Sidebar 的選取列同一種淺灰圓角底。
///
/// 建立成本不低（按鈕要計算尺寸），所以由 `TabStripView` 重複使用，內容以 `configure` 更新。
@MainActor
private final class TabItemView: NSStackView {
    static let minimumTitleWidth: CGFloat = 48
    static let maximumTitleWidth: CGFloat = 200
    private static let closeButtonWidth: CGFloat = 16
    private static let contentInsets = NSEdgeInsets(top: 0, left: Spacing.small, bottom: 0, right: Spacing.tight)
    private static let accessoryWidthWithoutStatus = contentInsets.left + contentInsets.right + closeButtonWidth + Spacing.hairline
    private static let statusAccessoryWidth = StatusBadge.size + Spacing.hairline
    static let minimumWidthWithStatus = minimumTitleWidth + accessoryWidthWithoutStatus + statusAccessoryWidth
    private lazy var titleWidth = selectButton.widthAnchor.constraint(equalToConstant: 0)
    let selectButton = TabSelectButton(title: "", target: nil, action: nil)
    let closeButton = NSButton(
        image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "關閉 Tab") ?? NSImage(),
        target: nil, action: nil)
    private(set) var isSelected = false
    private var item: Item?
    private var number = 0
    private var isHovering = false
    private let badge = StatusBadge(preservesTintInToolbar: true)
    private let background = NSView()
    private let selectionLine = NSView()

    typealias Item = TabStripView.Item

    init() {
        super.init(frame: .zero)
        selectButton.isBordered = false
        selectButton.setButtonType(.pushOnPushOff)
        selectButton.lineBreakMode = .byTruncatingMiddle
        selectButton.setAccessibilityRole(.radioButton)
        titleWidth.isActive = true
        selectButton.dragImageView = self

        closeButton.isBordered = false
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        closeButton.toolTip = "關閉 Tab（⌥⌘W）"
        closeButton.widthAnchor.constraint(equalToConstant: Self.closeButtonWidth).isActive = true

        setViews([selectButton, badge, closeButton], in: .leading)
        spacing = Spacing.hairline
        edgeInsets = Self.contentInsets
        heightAnchor.constraint(equalToConstant: 22).isActive = true
        background.wantsLayer = true
        background.layer?.cornerRadius = 6
        background.layer?.masksToBounds = true
        selectionLine.wantsLayer = true
        selectionLine.isHidden = true
        background.addSubview(selectionLine)
        addSubview(background, positioned: .below, relativeTo: nil)
    }

    var naturalTitleWidth: CGFloat {
        min(Self.maximumTitleWidth, selectButton.intrinsicContentSize.width)
    }

    var accessoryWidth: CGFloat {
        let statusWidth = badge.isHidden ? 0 : Self.statusAccessoryWidth
        return Self.accessoryWidthWithoutStatus + statusWidth
    }

    func setTitleWidth(_ width: CGFloat) {
        if titleWidth.constant != width { titleWidth.constant = width }
    }

    func configure(item: Item, number: Int, isSelected: Bool, endTitle: String?) {
        guard item != self.item || number != self.number || isSelected != self.isSelected else { return }
        self.item = item
        self.number = number
        self.isSelected = isSelected

        let identifier = NSUserInterfaceItemIdentifier(item.id.description)
        selectButton.identifier = identifier
        selectButton.tabID = item.id
        selectButton.state = isSelected ? .on : .off
        selectButton.toolTip = item.title
        selectButton.setAccessibilityLabel(Self.spokenLabel(for: item))
        closeButton.identifier = identifier
        closeButton.setAccessibilityLabel("\(endTitle ?? "關閉 Tab")：\(item.title)")
        closeButton.isHidden = !item.canClose
        closeButton.isEnabled = item.canClose
        closeButton.toolTip = endTitle ?? "關閉 Tab（⌥⌘W）"

        // 開著（執行中或閒置）是常態，不標示；其他狀態才在名稱後面加符號。
        badge.indicator = item.indicator ?? (item.status?.isAlive == true ? nil : item.status?.indicator)
        badge.isHidden = badge.indicator == nil

        selectionLine.isHidden = !isSelected
        applyColors()
        updateCloseVisibility()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TabItemView 不支援從 Interface Builder 建立")
    }

    static func spokenLabel(for item: Item) -> String {
        if let indicator = item.indicator { return "\(item.title)，\(indicator.spokenName)" }
        guard let status = item.status, !status.isAlive else { return item.title }
        return "\(item.title)，\(status.spokenName)"
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        selectionLine.frame = NSRect(x: 0, y: 0, width: background.bounds.width, height: 2)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    /// 選取中的 Tab 與 Sidebar 卡片共用 Chrome 選取底色，名稱加粗。
    private func applyColors() {
        guard let item else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let backgroundColor: NSColor? = isSelected
                ? Chrome.selected
                : (isHovering ? Chrome.hover : nil)
            background.layer?.backgroundColor = backgroundColor?.cgColor
            selectionLine.layer?.backgroundColor = TechAccent.color.cgColor
            let title = NSMutableAttributedString(
                string: "\(number) ",
                attributes: [.font: Typography.data, .foregroundColor: NSColor.secondaryLabelColor])
            title.append(NSAttributedString(string: item.title, attributes: [
                .font: isSelected ? Typography.textEmphasized : Typography.text,
                .foregroundColor: NSColor.labelColor,
            ]))
            selectButton.attributedTitle = title
            closeButton.contentTintColor = .secondaryLabelColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        applyColors()
        updateCloseVisibility()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        applyColors()
        updateCloseVisibility()
    }

    /// 以透明度切換，不影響排版，也仍可用鍵盤與 VoiceOver 操作。
    private func updateCloseVisibility() {
        closeButton.alphaValue = isSelected || isHovering ? 1 : 0
    }
}

/// Tab 的選取按鈕：點一下選取；按住拖曳時開始拖曳整個 Tab（拖到 Sidebar 的 Workspace 上就搬過去）。
///
/// NSButton 按下後會自己追蹤滑鼠直到放開，拖曳事件傳不到外層，所以在這裡自己追蹤。
@MainActor
private final class TabSelectButton: NSButton, NSDraggingSource {
    var tabID: TabID?
    /// 拖曳圖使用的 View：整個 Tab（含底色），而不只是文字。
    weak var dragImageView: NSView?
    var onDoubleClick: ((TabID) -> Void)?

    override func mouseDown(with event: NSEvent) {
        // 第一下已經選取了這個 Tab，第二下改成重新命名。
        if event.clickCount == 2, let tabID {
            onDoubleClick?(tabID)
            return
        }
        guard let window, let tabID else {
            super.mouseDown(with: event)
            return
        }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                // 沒有拖曳，跟一般點按一樣送出選取。
                sendAction(action, to: target)
                return
            }
            if TerminalTransfer.isDrag(from: start, to: next.locationInWindow) {
                TerminalTransfer.tab(tabID).beginDragging(from: dragImageView ?? self, event: next, source: self)
                return
            }
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        TerminalTransfer.sourceOperationMask(for: context)
    }
}

/// 捲動區的內容由左上角開始排列。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
