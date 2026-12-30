import AppKit

@MainActor
final class BotChatHistoryView: NSView {
    static let maximumWidth: CGFloat = 680
    private var rows: [BotChatHistoryRow] = []
    private var height: CGFloat = 0
    private(set) var measurementCount = 0

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    override var frame: NSRect {
        didSet { if frame.width != oldValue.width { needsLayout = true } }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        arrange(width: bounds.width)
    }

    func show(_ next: [BotChatHistoryRow]) {
        guard rows.count != next.count || zip(rows, next).contains(where: { $0 !== $1 }) else { return }
        let retained = Set(next.map(ObjectIdentifier.init))
        rows.filter { !retained.contains(ObjectIdentifier($0)) }.forEach { $0.removeFromSuperview() }
        next.filter { $0.superview == nil }.forEach { addSubview($0) }
        rows = next
        setAccessibilityChildren(next)
    }

    func arrange(width availableWidth: CGFloat) {
        // 分隔欄收合時可能先縮到容不下固定寬度的頭像與按鈕。等捲動區定寬再量。
        guard availableWidth >= 160 else { return }
        let width = min(Self.maximumWidth, floor(availableWidth - Spacing.section * 2))
        let x = floor((availableWidth - width) / 2)
        var y = Spacing.section
        for row in rows {
            if row.measure(width: width) { measurementCount += 1 }
            let frame = NSRect(x: x, y: y, width: width, height: row.measuredHeight)
            if row.frame != frame { row.frame = frame }
            y = frame.maxY + Spacing.section
        }
        guard height != y else { return }
        height = y
        invalidateIntrinsicContentSize()
    }

    func anchor(at y: CGFloat) -> BotChatHistoryRow? { rows.first { $0.frame.maxY >= y } }
}

@MainActor
final class BotChatHistoryRow: NSView {
    let stack: NSStackView
    var prepare: ((CGFloat) -> Void)?
    private var widthConstraint: NSLayoutConstraint!
    private var measuredWidth: CGFloat?
    private(set) var measuredHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    init(_ stack: NSStackView) {
        self.stack = stack
        super.init(frame: .zero)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        widthConstraint = stack.widthAnchor.constraint(equalToConstant: BotChatHistoryView.maximumWidth)
        NSLayoutConstraint.activate([
            widthConstraint, stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func invalidateMeasurement() { measuredWidth = nil }

    func measure(width: CGFloat) -> Bool {
        guard measuredWidth != width else { return false }
        measuredWidth = width
        widthConstraint.constant = width
        prepare?(width)
        layoutSubtreeIfNeeded()
        measuredHeight = ceil(stack.fittingSize.height)
        return true
    }
}
