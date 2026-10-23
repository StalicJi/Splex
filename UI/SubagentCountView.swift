import AppKit

/// 窗格標題列 AI icon 旁的子代理計數：`子代理 2` 表示兩個子代理執行中，0 個時隱藏。
///
/// 只是文字，不畫色塊（色塊只給 WAIT，由標題列的 `StatusBadge` 負責）；點一下打開 Inspector。
@MainActor
final class SubagentCountView: NSView {
    private static let height: CGFloat = 16

    private let label = NSTextField(labelWithString: "")

    /// 點一下計數；標題列轉給內容區處理。
    var onClick: (() -> Void)?

    var badge: AgentBadge? {
        didSet {
            guard badge != oldValue else { return }
            apply()
        }
    }

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("subagentCount")
        label.font = Typography.token
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(false)
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SubagentCountView 不支援從 Interface Builder 建立")
    }

    /// 給標題列的輔助說明與 tooltip 使用，例如「子代理：2 個執行中」。
    var spokenText: String? {
        badge.map { "子代理：\($0.running) 個執行中" }
    }

    /// 整個計數都是點擊目標，不讓內部的文字欄位吃掉滑鼠事件。
    override func hitTest(_ point: NSPoint) -> NSView? {
        isHidden ? nil : (frame.contains(point) ? self : nil)
    }

    override func mouseDown(with event: NSEvent) {
        // 不交給標題列：點計數不是拖曳終端機的起點。
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply()
    }

    private func apply() {
        isHidden = badge == nil
        toolTip = spokenText
        guard let badge else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let running = StatusColors.resolve(
                .running, palette: StatusBadge.palette, appearance: effectiveAppearance, isPlate: false).foreground
            label.attributedStringValue = NSAttributedString(
                string: "子代理 \(badge.running)", attributes: [.foregroundColor: running, .font: Typography.token])
        }
    }
}
