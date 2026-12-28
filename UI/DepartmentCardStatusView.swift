import AppKit

private extension DepartmentActivity.Status {
    var words: (prefix: String, suffix: String) {
        switch self {
        case .needsDecision: ("和", "· 等你決定")
        case .paused: ("和", "· 已暫停")
        case .needsAuthorization: ("和", "· 等你授權")
        case .needsAnswer: ("和", "· 等你回答")
        case .replying: ("正在回覆", "")
        case .processing: ("和", "· 處理中")
        case .deliveryUnconfirmed: ("", "沒有確認收到")
        case .incoming: ("和", "· 有訊息待處理")
        case .partnerStopped: ("", "停下了，沒有回覆")
        case .awaitingAvailability: ("等", "有空")
        case .awaitingReply: ("等", "回覆")
        case .stopped: ("和", "· 已停下")
        }
    }

    var requiresAttention: Bool {
        switch self {
        case .needsDecision, .needsAuthorization, .needsAnswer, .deliveryUnconfirmed: true
        default: false
        }
    }
    var showsActivity: Bool { self == .replying || self == .processing }
}

@MainActor
final class DepartmentCardStatusView: NSView {
    let peerName: NSTextField
    let mark: DepartmentMarkView
    let statusText: String
    let other: NSTextField?
    let dots: DepartmentCardActivityDots?
    private let status: DepartmentActivity.Status
    private let prefix: NSTextField?
    private let fullSuffixSize: NSSize
    private static let ellipsisWidth = DepartmentViews.label("…").intrinsicContentSize.width
    let suffix: NSTextField?

    init(_ activity: DepartmentActivity) {
        let words = activity.status.words
        status = activity.status
        statusText = [words.prefix, activity.partner.name, words.suffix].filter { !$0.isEmpty }.joined(separator: " ")
        prefix = words.prefix.isEmpty ? nil : DepartmentViews.label(words.prefix, color: .secondaryLabelColor)
        let suffix = words.suffix.isEmpty ? nil : DepartmentViews.label(words.suffix, color: .secondaryLabelColor)
        self.suffix = suffix
        fullSuffixSize = suffix?.intrinsicContentSize ?? .zero
        peerName = DepartmentViews.label(activity.partner.name)
        mark = DepartmentMarkView(number: activity.partner.markNumber, size: 16)
        other = activity.otherCount > 0
            ? DepartmentViews.label("另 \(activity.otherCount) 段", color: .secondaryLabelColor) : nil
        dots = activity.status.showsActivity ? DepartmentCardActivityDots() : nil
        super.init(frame: .zero)
        setAccessibilityElement(false)
        for view in [prefix, mark, peerName, suffix, dots, other] as [NSView?] {
            guard let view else { continue }
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        heightAnchor.constraint(equalToConstant: 16).isActive = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateColors), name: StatusBadge.paletteDidChange, object: nil)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func layout() {
        super.layout()

        let prefixSize = prefix?.intrinsicContentSize ?? .zero
        let markSize = mark.fittingSize
        let nameSize = peerName.intrinsicContentSize
        let dotsSize = dots.map { $0.intrinsicContentSize } ?? .zero
        let otherSize = other.map { $0.intrinsicContentSize } ?? .zero
        let suffixGap = suffix == nil ? 0 : Spacing.hairline
        let dotsGap = dots == nil ? 0 : Spacing.tight
        let countGap = other == nil ? 0 : (dots == nil ? Spacing.hairline : Spacing.tight + Spacing.hairline)
        let prefixWidth = prefix == nil ? 0 : prefixSize.width + Spacing.hairline
        let remaining = bounds.width - markSize.width - fullSuffixSize.width - suffixGap
            - dotsSize.width - dotsGap - otherSize.width - countGap

        // 先用完整狀態分配寬度。收起名稱後才省略句首或縮短「停下了，沒有回覆」。
        let hidesConjunction = prefix?.stringValue == "和" && remaining < prefixWidth
        prefix?.isHidden = hidesConjunction
        let nameWidth = min(nameSize.width, remaining - prefixWidth - Spacing.hairline)
        peerName.isHidden = nameWidth < min(nameSize.width, Self.ellipsisWidth)
        let compact = status == .partnerStopped && remaining < 0
        let suffixText = compact ? "沒有回覆" : status.words.suffix
        if let suffix, suffix.stringValue != suffixText { suffix.stringValue = suffixText }
        let suffixSize = compact ? suffix?.intrinsicContentSize ?? .zero : fullSuffixSize

        func place(_ view: NSView, size: NSSize, x: CGFloat) {
            let alignment = NSRect(x: x, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
            view.frame = view.frame(forAlignmentRect: alignment)
        }

        var x = bounds.minX
        if let prefix, !hidesConjunction {
            place(prefix, size: prefixSize, x: x)
            x += prefixWidth
        }
        place(mark, size: markSize, x: x)
        x += markSize.width
        if !peerName.isHidden {
            x += Spacing.hairline
            place(peerName, size: NSSize(width: nameWidth, height: nameSize.height), x: x)
            x += nameWidth
        }
        if let suffix {
            x += suffixGap
            place(suffix, size: suffixSize, x: x)
            x += suffixSize.width
        }
        if let dots { place(dots, size: dotsSize, x: x + dotsGap) }
        if let other { place(other, size: otherSize, x: bounds.maxX - otherSize.width) }
    }

    @objc private func updateColors() {
        if status.requiresAttention {
            suffix?.textColor = StatusColors.color(for: .waiting, palette: StatusBadge.palette,
                                                   appearance: effectiveAppearance)
        }
    }
}

@MainActor
final class DepartmentCardActivityDots: NSView {
    private static let diameter: CGFloat = 4
    private static let gap = Spacing.hairline
    private static let size = NSSize(width: diameter * 3 + gap * 2, height: diameter)
    private static let animationKey = "department-turn"
    private let dots = (0..<3).map { _ in CALayer() }

    var isAnimating: Bool { dots.contains { $0.animation(forKey: Self.animationKey) != nil } }
    override var intrinsicContentSize: NSSize { Self.size }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setAccessibilityElement(false)
        wantsLayer = true
        for (index, dot) in dots.enumerated() {
            let offset = CGFloat(index) * (Self.diameter + Self.gap)
            dot.frame = CGRect(x: offset, y: 0, width: Self.diameter, height: Self.diameter)
            dot.cornerRadius = Self.diameter / 2
            dot.opacity = 0.65
            layer?.addSublayer(dot)
        }
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func updateAnimation(visible: Bool, reduceMotion: Bool) {
        let shouldAnimate = visible && !reduceMotion
        guard shouldAnimate != isAnimating else { return }
        for (index, dot) in dots.enumerated() {
            if shouldAnimate {
                let animation = CAKeyframeAnimation(keyPath: "opacity")
                let intensities = (0..<3).map { $0 == index ? 1.0 : 0.35 }
                animation.values = intensities + [intensities[0]]
                animation.keyTimes = [0, 0.33, 0.67, 1]
                animation.duration = 1
                animation.repeatCount = .infinity
                dot.add(animation, forKey: Self.animationKey)
            } else {
                dot.removeAnimation(forKey: Self.animationKey)
            }
        }
    }

    private func updateColor() {
        let color = StatusColors.color(for: .running, palette: StatusBadge.palette, appearance: effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for dot in dots { dot.backgroundColor = color.cgColor }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { updateAnimation(visible: false, reduceMotion: false) }
    }
}
