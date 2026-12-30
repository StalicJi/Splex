import AppKit

@MainActor
final class BotChatHistoryView: NSView {
    static let maximumWidth: CGFloat = 680
    private var rows: [BotChatHistoryItem] = []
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

    func show(_ next: [BotChatHistoryItem]) {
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
        for (index, row) in rows.enumerated() {
            let connects = row.thread != nil && index + 1 < rows.count && rows[index + 1].thread == row.thread
            if row.measure(width: width) { measurementCount += 1 }
            let padding = connects ? row.threadSpacing : 0
            let frame = NSRect(x: x, y: y, width: width, height: row.measuredHeight + padding)
            if row.frame != frame {
                if row.frame.height != frame.height { row.needsDisplay = true }
                row.frame = frame
            }
            y = frame.maxY + (connects ? 0 : Spacing.section)
        }
        guard height != y else { return }
        height = y
        invalidateIntrinsicContentSize()
    }

    func anchor(at y: CGFloat) -> BotChatHistoryItem? { rows.first { $0.frame.maxY >= y } }
}

@MainActor
class BotChatHistoryItem: NSView {
    let stack: NSStackView
    var prepare: ((CGFloat) -> Void)?
    var thread: BotWorkID? {
        didSet {
            guard (thread == nil) != (oldValue == nil) else { return }
            leadingConstraint.constant = thread == nil ? 0 : Self.indent
            invalidateMeasurement()
            needsDisplay = true
        }
    }
    var threadSpacing = Spacing.section
    private static let indent: CGFloat = 30
    private var leadingConstraint: NSLayoutConstraint!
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
        leadingConstraint = stack.leadingAnchor.constraint(equalTo: leadingAnchor)
        NSLayoutConstraint.activate([widthConstraint, leadingConstraint, stack.topAnchor.constraint(equalTo: topAnchor)])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard thread != nil else { return }
        Chrome.hairline(increasesContrast: Chrome.increasesContrast).setFill()
        NSRect(x: Spacing.gutter - 1, y: 0, width: Spacing.hairline, height: bounds.height).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func invalidateMeasurement() { measuredWidth = nil }

    func measure(width: CGFloat) -> Bool {
        guard measuredWidth != width else { return false }
        measuredWidth = width
        let contentWidth = width - leadingConstraint.constant
        widthConstraint.constant = contentWidth
        prepare?(contentWidth)
        layoutSubtreeIfNeeded()
        measuredHeight = ceil(stack.fittingSize.height)
        return true
    }
}

@MainActor
final class BotChatHistoryRow: BotChatHistoryItem {}
