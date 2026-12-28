import AppKit

private extension DepartmentActivity.Status {
    var words: (prefix: String, suffix: String) {
        switch self {
        case .needsDecision: ("和", "· 等你決定")
        case .paused: ("和", "· 已暫停")
        case .needsAuthorization: ("和", "· 等你授權")
        case .replying: ("正在回覆", "")
        case .processing: ("和", "· 處理中")
        case .incoming: ("和", "· 有訊息待處理")
        case .awaitingAvailability: ("等", "有空")
        case .awaitingReply: ("等", "回覆")
        case .stopped: ("和", "· 已停下")
        }
    }

    var requiresAttention: Bool { self == .needsDecision || self == .needsAuthorization }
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
    private let prefix: NSTextField
    let suffix: NSTextField?

    init(_ activity: DepartmentActivity) {
        let words = activity.status.words
        status = activity.status
        statusText = [words.prefix, activity.partner.name, words.suffix].filter { !$0.isEmpty }.joined(separator: " ")
        prefix = DepartmentViews.label(words.prefix, color: .secondaryLabelColor)
        suffix = words.suffix.isEmpty ? nil : DepartmentViews.label(words.suffix, color: .secondaryLabelColor)
        peerName = DepartmentViews.label(activity.partner.name)
        mark = DepartmentMarkView(number: activity.partner.markNumber, size: 16)
        other = activity.otherCount > 0
            ? DepartmentViews.label("另 \(activity.otherCount) 段", color: .secondaryLabelColor) : nil
        dots = activity.status.showsActivity ? DepartmentCardActivityDots() : nil
        super.init(frame: .zero)
        setAccessibilityElement(false)
        peerName.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let ellipsisWidth = DepartmentViews.label("…").intrinsicContentSize.width
        let minimumName = peerName.widthAnchor.constraint(greaterThanOrEqualToConstant: ellipsisWidth)
        minimumName.priority = .defaultHigh + 10
        minimumName.isActive = true
        for label in [prefix, suffix, other].compactMap({ $0 }) {
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        var flow: [NSView] = [prefix, mark, peerName]
        if let suffix { flow.append(suffix) }
        if let dots { flow.append(dots) }
        for view in flow + [other].compactMap({ $0 }) {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setAccessibilityElement(false)
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        prefix.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
        for (left, right) in zip(flow, flow.dropFirst()) {
            let gap = right === dots ? Spacing.tight : Spacing.hairline
            right.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: gap).isActive = true
        }
        let tail = dots.map { $0 as NSView } ?? suffix ?? peerName
        if let other {
            other.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
            tail.trailingAnchor.constraint(lessThanOrEqualTo: other.leadingAnchor, constant: -Spacing.hairline).isActive = true
        } else {
            tail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor).isActive = true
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

    func inCardLine() -> NSView {
        let line = NSView()
        translatesAutoresizingMaskIntoConstraints = false
        line.addSubview(self)
        // 和第一行對齊。空間最窄時借用列內留白，讓對象至少能保留刪節號。
        let alignedStart = leadingAnchor.constraint(equalTo: line.leadingAnchor)
        alignedStart.priority = .defaultHigh + 1
        let alignedEnd = trailingAnchor.constraint(equalTo: line.trailingAnchor)
        alignedEnd.priority = .defaultHigh
        NSLayoutConstraint.activate([
            alignedStart, alignedEnd,
            leadingAnchor.constraint(greaterThanOrEqualTo: line.leadingAnchor, constant: -Spacing.tight),
            trailingAnchor.constraint(lessThanOrEqualTo: line.trailingAnchor, constant: Spacing.small),
            topAnchor.constraint(equalTo: line.topAnchor),
            bottomAnchor.constraint(equalTo: line.bottomAnchor),
        ])
        return line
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
    private static let animationKey = "department-turn"
    private let dots = (0..<3).map { _ in CALayer() }

    var isAnimating: Bool { dots.contains { $0.animation(forKey: Self.animationKey) != nil } }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        wantsLayer = true
        for (index, dot) in dots.enumerated() {
            let offset = CGFloat(index) * (Self.diameter + Self.gap)
            dot.frame = CGRect(x: offset, y: 0, width: Self.diameter, height: Self.diameter)
            dot.cornerRadius = Self.diameter / 2
            dot.opacity = 0.65
            layer?.addSublayer(dot)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.diameter),
            widthAnchor.constraint(equalToConstant: Self.diameter * 3 + Self.gap * 2),
        ])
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
