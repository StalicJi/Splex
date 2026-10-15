import AppKit

/// Workspace 內的 Tab 列，一律顯示（Focus Mode 下只有一個 Tab 時由上層隱藏）。
///
/// 需要注意的 Tab 前面有橘色圓點；關閉按鈕只在選取中或滑鼠移到 Tab 上時出現，Tab 多時畫面才不會太雜。
@MainActor
final class TabStripView: NSView {
    struct Item: Equatable {
        let id: TabID
        let title: String
        let needsAttention: Bool
    }

    var onSelect: ((TabID) -> Void)?
    var onClose: ((TabID) -> Void)?
    var onNewTab: (() -> Void)?

    private let stack = NSStackView()
    private var items: [Item] = []
    private var selectedID: TabID?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.orientation = .horizontal
        stack.spacing = Spacing.tight
        // accessoryBarAction 按鈕自帶約 2pt 內距，左右 10 讓文字落在與其他欄位相同的 12pt 起點。
        stack.edgeInsets = NSEdgeInsets(
            top: Spacing.tight, left: Spacing.gutter - Spacing.hairline,
            bottom: Spacing.tight, right: Spacing.gutter - Spacing.hairline)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TabStripView 不支援從 Interface Builder 建立")
    }

    func update(items: [Item], selectedID: TabID?) {
        guard items != self.items || selectedID != self.selectedID else { return }
        self.items = items
        self.selectedID = selectedID
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            stack.addArrangedSubview(makeTabButton(for: item, isSelected: item.id == selectedID))
        }
        let addButton = NSButton(
            image: NSImage(systemSymbolName: "plus", accessibilityDescription: "新增 Tab") ?? NSImage(),
            target: self, action: #selector(newTab))
        addButton.bezelStyle = .accessoryBarAction
        addButton.contentTintColor = .secondaryLabelColor
        addButton.toolTip = "新增 Tab（⌘T）"
        stack.addArrangedSubview(addButton)
    }

    private func makeTabButton(for item: Item, isSelected: Bool) -> NSView {
        let selectButton = NSButton(title: item.title, target: self, action: #selector(selectTab(_:)))
        selectButton.bezelStyle = .accessoryBarAction
        if item.needsAttention {
            selectButton.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 6, weight: .regular)
                        .applying(NSImage.SymbolConfiguration(paletteColors: [.systemOrange])))
            selectButton.imagePosition = .imageLeading
        }
        selectButton.setAccessibilityLabel(item.needsAttention ? "\(item.title)，需要注意" : item.title)
        selectButton.setButtonType(.pushOnPushOff)
        selectButton.state = isSelected ? .on : .off
        selectButton.lineBreakMode = .byTruncatingMiddle
        selectButton.toolTip = item.title
        selectButton.identifier = NSUserInterfaceItemIdentifier(item.id.description)
        selectButton.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true

        let closeButton = NSButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "關閉 Tab") ?? NSImage(),
            target: self, action: #selector(closeTab(_:)))
        closeButton.bezelStyle = .accessoryBarAction
        closeButton.isBordered = false
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = "關閉 Tab（⌥⌘W）"
        closeButton.setAccessibilityLabel("關閉 Tab：\(item.title)")
        closeButton.identifier = selectButton.identifier

        let container = HoverRevealStackView(views: [selectButton, closeButton])
        container.spacing = 0
        container.revealedView = closeButton
        container.isAlwaysRevealed = isSelected
        return container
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

/// 滑鼠移入時顯示指定的子 View（以透明度切換，不影響排版，也仍可用鍵盤與 VoiceOver 操作）。
private final class HoverRevealStackView: NSStackView {
    weak var revealedView: NSView? {
        didSet { updateReveal(isHovering: false) }
    }

    var isAlwaysRevealed = false {
        didSet { updateReveal(isHovering: false) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        updateReveal(isHovering: true)
    }

    override func mouseExited(with event: NSEvent) {
        updateReveal(isHovering: false)
    }

    private func updateReveal(isHovering: Bool) {
        revealedView?.alphaValue = isAlwaysRevealed || isHovering ? 1 : 0
    }
}
