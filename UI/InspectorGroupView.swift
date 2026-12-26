import AppKit

/// Inspector 的無彩圓角卡片，把同一件事的資訊收在一起（例如 `AgentPaneCardView`）。
///
/// 卡片用無彩底與 8pt 圓角。一般卡片只在提高對比時加 1pt 外框，作用中 AI 卡片另用強調色標示。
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
    private var contrastOverride: Bool?
    var increasesContrast: Bool {
        get { contrastOverride ?? chromeIncreasesContrast }
        set {
            contrastOverride = newValue
            applyColors()
        }
    }

    var isActiveAgent = false {
        didSet { if isActiveAgent != oldValue { applyColors() } }
    }

    /// 卡片外框的寬度。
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyColors()
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        applyColors()
    }

    private func applyInsets() {
        let padding = isCompact ? InspectorGroup.compactPadding : InspectorGroup.padding
        contentInsets.forEach { $0.constant = padding }
    }

    private func applyColors() {
        let appearance = effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            let fill = InspectorGroup.fill
            let background = fill.composited(over: Chrome.panel)
            // 混好的底色會遮住作用中卡片光暈的內側。
            card.layer?.backgroundColor = (isActiveAgent ? background : fill).cgColor
            card.layer?.borderColor = isActiveAgent
                ? TechAccent.border(against: background, in: appearance).cgColor
                : NSColor.separatorColor.cgColor
        }
        card.layer?.borderWidth = isActiveAgent ? (increasesContrast ? 2 : 1)
            : (increasesContrast ? InspectorGroup.increasedContrastBorderWidth : 0)
    }
}
