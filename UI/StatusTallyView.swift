import AppKit

/// Sidebar 第一行的狀態計數，例如「● 2  ◐ 1」：符號與顏色沿用狀態欄位（`StatusBadge`），數字用資料字型。
/// 沒有要顯示的計數時整個隱藏；朗讀由所在的列負責，這裡只有 tooltip。
@MainActor
final class StatusTallyView: NSView {
    private let stack = NSStackView()
    /// 每個狀態的符號與數字，和 `displayedItems` 一一對應。
    private var itemViews: [(glyph: NSImageView, count: NSTextField)] = []

    private(set) var displayedItems: [StatusTally.Item] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.spacing = Spacing.small
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(false)
        isHidden = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(paletteDidChange), name: StatusBadge.paletteDidChange, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("StatusTallyView 不支援從 Interface Builder 建立")
    }

    func show(_ tally: StatusTally) {
        toolTip = tally.spokenText
        isHidden = tally.displayedItems.isEmpty
        guard tally.displayedItems != displayedItems else { return }
        displayedItems = tally.displayedItems
        itemViews = displayedItems.map(Self.makeItemViews)
        stack.setViews(itemViews.map { item in
            let pair = NSStackView(views: [item.glyph, item.count])
            pair.spacing = Spacing.hairline
            return pair
        }, in: .leading)
        applyColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    @objc private func paletteDidChange() {
        applyColors()
    }

    private static func makeItemViews(for item: StatusTally.Item) -> (glyph: NSImageView, count: NSTextField) {
        let glyph = NSImageView()
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        glyph.image = NSImage(systemSymbolName: item.status.symbolName, accessibilityDescription: nil)
        let count = Typography.dataLabel(String(item.count))
        for view in [glyph, count] as [NSView] {
            view.setAccessibilityElement(false)
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        return (glyph, count)
    }

    /// 和狀態欄位的彩色文字同一套顏色（對比不足時自動調整），但不畫 WAIT 色塊：色塊只留給狀態欄位。
    private func applyColors() {
        for (item, views) in zip(displayedItems, itemViews) {
            let color = StatusColors.resolve(
                item.status, palette: StatusBadge.palette, appearance: effectiveAppearance, isPlate: false).foreground
            views.glyph.contentTintColor = color
            views.count.textColor = color
        }
    }
}
