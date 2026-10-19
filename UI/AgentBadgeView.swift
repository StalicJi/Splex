import AppKit

/// 窗格標題列 AI icon 旁的計數：`●2` 兩個子代理執行中、`WAIT` 主對話在等你（授權、回答問題）。
///
/// 只有在等你時用黃色色塊（跟狀態欄位的 WAIT 一樣），執行中是綠色文字。
@MainActor
final class AgentBadgeView: NSView {
    private static let height: CGFloat = 16

    private let label = NSTextField(labelWithString: "")
    private let plate = CALayer()
    /// 只有 WAIT 色塊需要左右內距；純文字時貼齊，跟旁邊的 icon、名稱保持一般間距。
    private lazy var leadingInset = label.leadingAnchor.constraint(equalTo: leadingAnchor)
    private lazy var trailingInset = label.trailingAnchor.constraint(equalTo: trailingAnchor)

    var badge: AgentBadge? {
        didSet {
            guard badge != oldValue else { return }
            apply()
        }
    }

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("agentBadge")
        wantsLayer = true
        plate.cornerRadius = 3
        layer?.addSublayer(plate)
        label.font = Typography.token
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            leadingInset,
            trailingInset,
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
        fatalError("AgentBadgeView 不支援從 Interface Builder 建立")
    }

    /// 給標題列的輔助說明與 tooltip 使用，例如「子代理：2 個執行中」。
    var spokenText: String? {
        guard let badge else { return nil }
        return badge.isWaitingForUser ? "Claude Code 在等你" : "子代理：\(badge.running) 個執行中"
    }

    override func layout() {
        super.layout()
        plate.frame = bounds
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply()
    }

    private func apply() {
        isHidden = badge == nil
        toolTip = spokenText
        guard let badge else { return }
        let inset = badge.isWaitingForUser ? Spacing.tight : 0
        leadingInset.constant = inset
        trailingInset.constant = -inset
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if badge.isWaitingForUser {
                let colors = StatusColors.resolve(
                    .waiting, palette: StatusBadge.palette, appearance: effectiveAppearance, isPlate: true)
                label.attributedStringValue = NSAttributedString(
                    string: "WAIT", attributes: [.foregroundColor: colors.foreground, .font: Typography.token])
                plate.backgroundColor = colors.plate?.cgColor
                return
            }
            plate.backgroundColor = nil
            let running = StatusColors.resolve(
                .running, palette: StatusBadge.palette, appearance: effectiveAppearance, isPlate: false).foreground
            label.attributedStringValue = NSAttributedString(
                string: "●\(badge.running)", attributes: [.foregroundColor: running, .font: Typography.token])
        }
    }
}
