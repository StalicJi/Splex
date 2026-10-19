import AppKit

/// Inspector 的一個分組：卡片外的 L1 標題（可省略）與右側附件（例如數量），下面是無彩圓角卡片。
///
/// 卡片只有淺灰底與 8pt 圓角，沒有陰影；系統「提高對比」開啟時再加 1pt 分隔線色外框。
/// 標題與卡片內文字從同一條線開始。卡片高度跟著內容，內容自己決定要不要捲動。
@MainActor
final class InspectorGroupView: NSView {
    /// 卡片內距怎麼給。
    enum ContentInset {
        /// 一般內容：四邊都是 `InspectorGroup.padding`。
        case standard
        /// 內容是可選取的列，列自己左右各帶 `Spacing.tight` 給選取底；卡片少給這段，列裡的文字仍與標題對齊。
        case rows
    }

    /// 卡片外的 L1 標題，也是這個分組的語音名稱；nil 時沒有標題列（除非有附件）。
    var title: String? {
        didSet {
            guard title != oldValue else { return }
            applyTitle()
        }
    }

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

    private let contentInset: ContentInset
    private let hasAccessory: Bool
    private let titleLabel = NSTextField(labelWithString: "")
    private let header: NSStackView
    private let card = NSView()
    private var cardTopWithHeader: NSLayoutConstraint!
    private var cardTopWithoutHeader: NSLayoutConstraint!
    /// 標題列左右縮排，讓標題與卡片內文字對齊。
    private var headerInsets: [NSLayoutConstraint] = []
    private var contentHorizontalInsets: [NSLayoutConstraint] = []
    private var contentVerticalInsets: [NSLayoutConstraint] = []

    init(title: String? = nil, accessory: NSView? = nil, contentInset: ContentInset = .standard, content: NSView) {
        self.title = title
        self.contentInset = contentInset
        hasAccessory = accessory != nil
        header = NSStackView(views: [titleLabel, NSView()] + [accessory].compactMap { $0 })
        super.init(frame: .zero)

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 標題已經是整個分組的語音名稱，不再單獨念一次。
        titleLabel.setAccessibilityElement(false)
        header.spacing = Spacing.tight
        header.alignment = .firstBaseline
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)

        card.wantsLayer = true
        card.layer?.cornerRadius = InspectorGroup.cornerRadius
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)

        cardTopWithHeader = card.topAnchor.constraint(equalTo: header.bottomAnchor, constant: Spacing.tight)
        cardTopWithoutHeader = card.topAnchor.constraint(equalTo: topAnchor)
        headerInsets = [
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            trailingAnchor.constraint(equalTo: header.trailingAnchor),
        ]
        contentHorizontalInsets = [
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ]
        contentVerticalInsets = [
            content.topAnchor.constraint(equalTo: card.topAnchor),
            card.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ]
        NSLayoutConstraint.activate(headerInsets + contentHorizontalInsets + contentVerticalInsets + [
            header.topAnchor.constraint(equalTo: topAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        applyTitle()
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

    private func applyTitle() {
        titleLabel.attributedStringValue = Typography.sectionHeaderText(title ?? "")
        titleLabel.isHidden = title == nil
        // 沒有標題也沒有附件時，卡片直接從最上面開始。
        let hasHeader = title != nil || hasAccessory
        header.isHidden = !hasHeader
        cardTopWithHeader.isActive = hasHeader
        cardTopWithoutHeader.isActive = !hasHeader
        if let title { setAccessibilityLabel(title) }
    }

    private func applyInsets() {
        let padding = isCompact ? InspectorGroup.compactPadding : InspectorGroup.padding
        let contentHorizontal = contentInset == .rows ? padding - Spacing.tight : padding
        headerInsets.forEach { $0.constant = padding }
        contentHorizontalInsets.forEach { $0.constant = contentHorizontal }
        contentVerticalInsets.forEach { $0.constant = padding }
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = InspectorGroup.fill.cgColor
            card.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        card.layer?.borderWidth = increasesContrast ? InspectorGroup.increasedContrastBorderWidth : 0
    }
}
