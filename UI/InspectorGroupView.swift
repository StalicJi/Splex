import AppKit

/// Inspector 的無彩圓角卡片，把同一件事的資訊收在一起（例如 `AgentPaneCardView`）。
///
/// 卡片只有淺灰底與 8pt 圓角，沒有陰影；系統「提高對比」開啟時再加 1pt 分隔線色外框。
/// 卡片高度跟著內容，內容自己決定要不要捲動。
@MainActor
final class InspectorGroupView: NSView {
    /// Inspector 很窄時改用較小的內距。
    var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            applyInsets()
        }
    }

    /// 系統「提高對比」是否開啟；預設跟著系統設定，測試可直接指定。
    var increasesContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
        didSet {
            guard increasesContrast != oldValue else { return }
            applyColors()
        }
    }

    /// 卡片外框的寬度（只有提高對比時才有）。
    var contentBorderWidth: CGFloat { card.layer?.borderWidth ?? 0 }

    private let card = NSView()
    private var contentInsets: [NSLayoutConstraint] = []

    init(content: NSView) {
        super.init(frame: .zero)

        card.wantsLayer = true
        card.layer?.cornerRadius = InspectorGroup.cornerRadius
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)

        contentInsets = [
            content.topAnchor.constraint(equalTo: card.topAnchor),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ]
        NSLayoutConstraint.activate(contentInsets + [
            card.topAnchor.constraint(equalTo: topAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        applyInsets()
        applyColors()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityDisplayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("InspectorGroupView 不支援從 Interface Builder 建立")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        increasesContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private func applyInsets() {
        let padding = isCompact ? InspectorGroup.compactPadding : InspectorGroup.padding
        contentInsets.forEach { $0.constant = padding }
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = InspectorGroup.fill.cgColor
            card.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        card.layer?.borderWidth = increasesContrast ? InspectorGroup.increasedContrastBorderWidth : 0
    }
}
