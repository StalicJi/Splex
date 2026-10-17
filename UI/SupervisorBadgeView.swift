import AppKit

/// 窗格標題列 AI icon 旁的子代理計數：`●2` 兩個執行中、`●2 !1` 其中有一個被擋住、`WAIT 1` 主對話在等你決定。
///
/// 只有在等你時用黃色色塊（跟狀態欄位的 WAIT 一樣），其他是彩色文字：執行中綠色、被擋住橘色。
/// 代理之間互相卡住不需要你介入，所以只是橘字，不會變成色塊。
@MainActor
final class SupervisorBadgeView: NSView {
    private static let height: CGFloat = 16

    private let label = NSTextField(labelWithString: "")
    private let plate = CALayer()
    /// 只有 WAIT 色塊需要左右內距；純文字時貼齊，跟旁邊的 icon、名稱保持一般間距。
    private lazy var leadingInset = label.leadingAnchor.constraint(equalTo: leadingAnchor)
    private lazy var trailingInset = label.trailingAnchor.constraint(equalTo: trailingAnchor)

    var badge: SupervisorBadge? {
        didSet {
            guard badge != oldValue else { return }
            apply()
        }
    }

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("supervisorBadge")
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
        fatalError("SupervisorBadgeView 不支援從 Interface Builder 建立")
    }

    /// 給標題列的輔助說明與 tooltip 使用，例如「子代理：2 個執行中、1 個被擋住」。
    var spokenText: String? {
        guard let badge else { return nil }
        if badge.waitingForUser > 0 {
            return "Claude Code 在等你決定"
        }
        let parts = [
            badge.running > 0 ? "\(badge.running) 個執行中" : nil,
            badge.blocked > 0 ? "\(badge.blocked) 個被擋住" : nil,
        ].compactMap { $0 }
        return "子代理：" + parts.joined(separator: "、")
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
        let inset = badge.waitingForUser > 0 ? Spacing.tight : 0
        leadingInset.constant = inset
        trailingInset.constant = -inset
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if badge.waitingForUser > 0 {
                let colors = StatusColors.resolve(
                    .waiting, palette: StatusBadge.palette, appearance: effectiveAppearance, isPlate: true)
                label.attributedStringValue = NSAttributedString(
                    string: "WAIT \(badge.waitingForUser)", attributes: [.foregroundColor: colors.foreground, .font: Typography.token])
                plate.backgroundColor = colors.plate?.cgColor
                return
            }
            plate.backgroundColor = nil
            let running = StatusColors.resolve(
                .running, palette: StatusBadge.palette, appearance: effectiveAppearance, isPlate: false).foreground
            let background = NSColor.windowBackgroundColor.resolvedSRGB
            let blocked = NSColor.systemOrange.adjusted(toContrast: StatusColors.minimumTextContrast, against: background)
            let text = NSMutableAttributedString()
            if badge.running > 0 {
                text.append(NSAttributedString(string: "●\(badge.running)", attributes: [.foregroundColor: running]))
            }
            if badge.blocked > 0 {
                if text.length > 0 { text.append(NSAttributedString(string: " ")) }
                text.append(NSAttributedString(string: "!\(badge.blocked)", attributes: [.foregroundColor: blocked]))
            }
            text.addAttribute(.font, value: Typography.token, range: NSRange(location: 0, length: text.length))
            label.attributedStringValue = text
        }
    }
}
