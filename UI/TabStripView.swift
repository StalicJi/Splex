import AppKit

/// Workspace 內的 Tab 列，像 tmux 的 window list：`1 zsh  2 claude ●  3 build ⊘`。
///
/// - 選取中的 Tab 反白（前景色底、背景色字），其他 Tab 只有文字，層次靠反白而不是邊框。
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
    }

    var onSelect: ((TabID) -> Void)?
    var onClose: ((TabID) -> Void)?
    var onNewTab: (() -> Void)?

    private let stack = NSStackView()
    private let scrollView = NSScrollView()
    private var items: [Item] = []
    private var selectedID: TabID?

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

        let addButton = NSButton(
            image: NSImage(systemSymbolName: "plus", accessibilityDescription: "新增 Tab") ?? NSImage(),
            target: self, action: #selector(newTab))
        addButton.isBordered = false
        addButton.contentTintColor = .secondaryLabelColor
        addButton.toolTip = "新增 Tab（⌘T）"
        addButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scrollView)
        addSubview(addButton)
        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            addButton.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            addButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Spacing.small),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 24),
            // Tab 少時「＋」緊跟在最後一個 Tab 後面；Tab 多時捲動區最多撐到「＋」之前。
            scrollView.widthAnchor.constraint(equalTo: documentView.widthAnchor).withPriority(.defaultHigh),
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
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, item) in items.enumerated() {
            let tab = TabItemView(item: item, number: index + 1, isSelected: item.id == selectedID)
            tab.selectButton.target = self
            tab.selectButton.action = #selector(selectTab(_:))
            tab.closeButton.target = self
            tab.closeButton.action = #selector(closeTab(_:))
            stack.addArrangedSubview(tab)
        }
        layoutSubtreeIfNeeded()
        if let selected = stack.arrangedSubviews.first(where: { ($0 as? TabItemView)?.isSelected == true }) {
            selected.scrollToVisible(selected.bounds)
        }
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
        onNewTab?()
    }
}

/// 一個 Tab：編號＋名稱（可點選）、狀態符號、關閉按鈕。選取中時整塊反白。
@MainActor
private final class TabItemView: NSStackView {
    let selectButton: NSButton
    let closeButton: NSButton
    let isSelected: Bool
    private let item: Item
    private let number: Int
    private let badge = StatusBadge(style: .glyph)

    typealias Item = TabStripView.Item

    init(item: Item, number: Int, isSelected: Bool) {
        self.item = item
        self.number = number
        self.isSelected = isSelected
        selectButton = NSButton(title: item.title, target: nil, action: nil)
        closeButton = NSButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "關閉 Tab") ?? NSImage(),
            target: nil, action: nil)
        super.init(frame: .zero)

        let identifier = NSUserInterfaceItemIdentifier(item.id.description)
        selectButton.identifier = identifier
        selectButton.isBordered = false
        selectButton.setButtonType(.pushOnPushOff)
        selectButton.state = isSelected ? .on : .off
        selectButton.lineBreakMode = .byTruncatingMiddle
        selectButton.toolTip = item.title
        selectButton.setAccessibilityRole(.radioButton)
        selectButton.setAccessibilityLabel(Self.spokenLabel(for: item))
        selectButton.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true

        closeButton.identifier = identifier
        closeButton.isBordered = false
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        closeButton.toolTip = "關閉 Tab（⌥⌘W）"
        closeButton.setAccessibilityLabel("關閉 Tab：\(item.title)")
        closeButton.widthAnchor.constraint(equalToConstant: 16).isActive = true

        // 執行中是常態，不標示；其他狀態才在名稱後面加符號。
        badge.status = item.status == .running ? nil : item.status
        badge.isHidden = badge.status == nil

        setViews([selectButton, badge, closeButton], in: .leading)
        spacing = Spacing.hairline
        edgeInsets = NSEdgeInsets(top: 0, left: Spacing.small, bottom: 0, right: Spacing.tight)
        heightAnchor.constraint(equalToConstant: 22).isActive = true
        wantsLayer = true
        layer?.cornerRadius = 4
        applyColors()
        updateCloseVisibility(isHovering: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TabItemView 不支援從 Interface Builder 建立")
    }

    static func spokenLabel(for item: Item) -> String {
        guard let status = item.status, status != .running else { return item.title }
        return "\(item.title)，\(status.spokenName)"
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    /// 反白：選取中的 Tab 用前景色當底、背景色當字，跟 tmux 的目前視窗一樣。
    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let foreground: NSColor = isSelected ? .windowBackgroundColor : .labelColor
            let numberColor: NSColor = isSelected ? .windowBackgroundColor : .secondaryLabelColor
            layer?.backgroundColor = isSelected ? NSColor.labelColor.withAlphaComponent(0.88).cgColor : nil
            let title = NSMutableAttributedString(
                string: "\(number) ", attributes: [.font: Typography.data, .foregroundColor: numberColor])
            title.append(NSAttributedString(string: item.title, attributes: [
                .font: isSelected ? Typography.textEmphasized : Typography.text,
                .foregroundColor: foreground,
            ]))
            selectButton.attributedTitle = title
            closeButton.contentTintColor = isSelected ? .windowBackgroundColor : .secondaryLabelColor
            badge.foregroundOverride = isSelected ? .windowBackgroundColor : nil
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
        updateCloseVisibility(isHovering: true)
        if !isSelected {
            layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        updateCloseVisibility(isHovering: false)
        applyColors()
    }

    /// 以透明度切換，不影響排版，也仍可用鍵盤與 VoiceOver 操作。
    private func updateCloseVisibility(isHovering: Bool) {
        closeButton.alphaValue = isSelected || isHovering ? 1 : 0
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
