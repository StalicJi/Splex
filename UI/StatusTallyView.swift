import AppKit

/// Sidebar 第一行的狀態計數，例如「● 2  ◐ 1」：符號與顏色沿用狀態欄位（`StatusBadge`），數字用資料字型。
/// 沒有要顯示的計數時整個隱藏；朗讀由所在的列負責，這裡只有 tooltip。
@MainActor
final class StatusTallyView: NSView {
    private let stack = NSStackView()
    /// 每個狀態的符號與數字，和 `displayedItems` 一一對應。
    private var itemViews: [(glyph: NSImageView, count: NSTextField)] = []

    private(set) var displayedItems: [StatusTally.Item] = []

    /// 名稱至少要留的寬度（名稱本身更短時以名稱為準）。放不下時先收起計數：計數只是補充，
    /// 狀態欄位仍然顯示最優先的狀態；Sidebar 最窄 220pt 時名稱不能被擠到看不見。
    static let minimumNameWidth: CGFloat = 80

    /// 這一行放不下名稱和計數，計數先收起來（`fit(alongside:in:)` 決定）。
    private(set) var isCrowded = false {
        didSet { if isCrowded != oldValue { updateVisibility() } }
    }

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
        defer { updateVisibility() }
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

    /// 所在的列在 `layout()` 呼叫：`name` 和這個計數同在 `line` 裡，判斷名稱還留不留得到 `minimumNameWidth`。
    /// 只用各欄位要的寬度計算（計數一律算進去）、不看目前的 frame，收起計數後重新排版也得到同樣的結果，不會來回切換。
    func fit(alongside name: NSTextField, in line: NSStackView) {
        guard !displayedItems.isEmpty else { return }
        let views = line.arrangedSubviews.filter { $0 === self || !$0.isHidden }
        let spacing = zip(views, views.dropFirst()).reduce(CGFloat(0)) { total, pair in
            let custom = line.customSpacing(after: pair.0)
            return total + (custom == NSStackView.useDefaultSpacing ? line.spacing : custom)
        }
        let others = views.filter { $0 !== name }.reduce(CGFloat(0)) { total, view in
            total + (view === self ? stack.fittingSize.width : view.fittingSize.width)
        }
        let roomForName = line.bounds.width - line.edgeInsets.left - line.edgeInsets.right - spacing - others
        isCrowded = roomForName < min(name.intrinsicContentSize.width, Self.minimumNameWidth)
    }

    private func updateVisibility() {
        isHidden = displayedItems.isEmpty || isCrowded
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

    /// 符號和狀態欄位同色；數字是文字，對比不足時一律調整。
    private func applyColors() {
        for (item, views) in zip(displayedItems, itemViews) {
            let appearance = effectiveAppearance
            views.glyph.contentTintColor = StatusColors.symbolColor(for: item.status, palette: StatusBadge.palette, appearance: appearance)
            views.count.textColor = StatusColors.color(for: item.status, palette: StatusBadge.palette, appearance: appearance)
        }
    }
}
