import AppKit

@MainActor
final class BotWorkTimelineView: NSStackView {
    private(set) var updateTime: ((Date) -> Void)?

    init(nodes: [BotWorkTimeline.Node], disclosure: (Int, Int, String) -> [NSView]) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        var round = 1
        for (index, node) in nodes.enumerated() {
            if let number = node.round { round = number }
            let row = NSView()
            let badge = node.status.badge()
            let title = BotUI.label(node.title, wraps: true)
            title.font = Typography.textEmphasized
            title.isSelectable = true
            let time = BotUI.label("")
            time.textColor = BotUI.workSecondaryColor
            time.setContentHuggingPriority(.required, for: .horizontal)
            time.setContentCompressionResistancePriority(.required, for: .horizontal)
            time.setAccessibilityElement(false)
            let header = NSView()
            for label in [title, time] {
                label.translatesAutoresizingMaskIntoConstraints = false
                header.addSubview(label)
            }
            NSLayoutConstraint.activate([
                title.topAnchor.constraint(equalTo: header.topAnchor),
                title.bottomAnchor.constraint(equalTo: header.bottomAnchor),
                title.leadingAnchor.constraint(equalTo: header.leadingAnchor),
                title.trailingAnchor.constraint(equalTo: time.leadingAnchor, constant: -Spacing.tight),
                time.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
                time.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            ])
            let notes = node.round.map { ["第 \($0) 輪"] } ?? []
            var details = notes + node.notes
            let column = BotUI.column([header], spacing: Spacing.hairline)
            header.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            func append(_ view: NSView) {
                column.addArrangedSubview(view)
                let width = view is NSButton ? view.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor)
                    : view.widthAnchor.constraint(equalTo: column.widthAnchor)
                width.isActive = true
            }
            for text in details { append(Self.note(text)) }
            for (stepIndex, step) in node.steps.enumerated() {
                let result: String = switch step.state {
                case .pending, .skipped: "未執行"
                case .running: "執行中"
                case .passed: "通過"
                case .failed: "失敗"
                case .timedOut: "逾時"
                }
                let duration = step.duration.map { " · \(BotUI.duration($0))" } ?? ""
                let summary = "\(step.name) · \(result)\(duration)"
                details.append(summary)
                append(Self.note(summary))
                switch step.state {
                case .failed, .timedOut:
                    if !step.outputTail.isEmpty { disclosure(round, stepIndex, step.outputTail).forEach(append) }
                default: break
                }
            }

            row.addSubview(badge)
            row.addSubview(column)
            for connectsAbove in [true, false] where connectsAbove ? index > 0 : index < nodes.count - 1 {
                let line = ChromeRuleView()
                line.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(line)
                NSLayoutConstraint.activate([
                    line.widthAnchor.constraint(equalToConstant: 1),
                    line.centerXAnchor.constraint(equalTo: badge.centerXAnchor, constant: 0.5),
                    connectsAbove ? line.topAnchor.constraint(equalTo: row.topAnchor)
                                  : line.topAnchor.constraint(equalTo: badge.centerYAnchor, constant: 5),
                    connectsAbove ? line.bottomAnchor.constraint(equalTo: badge.centerYAnchor, constant: -5)
                                  : line.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                ])
            }
            badge.translatesAutoresizingMaskIntoConstraints = false
            column.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                badge.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                badge.topAnchor.constraint(equalTo: row.topAnchor, constant: Spacing.tight),
                column.topAnchor.constraint(equalTo: badge.topAnchor),
                column.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: Spacing.tight),
                column.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                column.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -Spacing.small),
                row.bottomAnchor.constraint(greaterThanOrEqualTo: badge.bottomAnchor, constant: Spacing.tight),
            ])
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

            func showTime(_ text: String) {
                if time.stringValue != text { time.stringValue = text }
                let spoken = ([node.status.spokenName, node.title, text] + details)
                    .filter { !$0.isEmpty }.joined(separator: "，")
                if title.accessibilityLabel() != spoken { title.setAccessibilityLabel(spoken) }
            }
            if let date = node.date {
                let today = Calendar.current.isDateInToday(date)
                showTime(date.formatted(today ? .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
                                       .locale(Locale(identifier: "en_GB")) : .dateTime.month(.defaultDigits).day(.defaultDigits)))
                time.toolTip = date.formatted(date: .complete, time: .standard)
            } else if let start = node.startedAt {
                updateTime = { showTime(BotUI.duration($0.timeIntervalSince(start))) }
                updateTime?(Date())
            } else {
                showTime("")
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func note(_ text: String) -> NSTextField {
        let label = BotUI.label(text, subdued: true, wraps: true)
        label.textColor = BotUI.workSecondaryColor
        label.isSelectable = true
        label.setAccessibilityElement(false)
        return label
    }
}

@MainActor
final class BotWorkFlow: NSView {
    private let centersSingleRow: Bool

    init(_ views: [NSView], centersSingleRow: Bool = false) {
        self.centersSingleRow = centersSingleRow
        super.init(frame: .zero)
        views.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: frames().map(\.maxY).max() ?? 0)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != bounds.width
        super.setFrameSize(newSize)
        if widthChanged {
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        for (view, frame) in zip(subviews, frames()) { view.frame = view.frame(forAlignmentRect: frame) }
    }

    private func frames() -> [NSRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var bottom: CGFloat = 0
        let positions = subviews.map { view in
            let size = view.fittingSize
            if x > 0 && x + size.width > bounds.width {
                x = 0
                y = bottom + Spacing.tight
            }
            let frame = NSRect(origin: .init(x: x, y: y), size: size)
            x = frame.maxX + Spacing.tight
            bottom = max(bottom, frame.maxY)
            return frame
        }
        guard centersSingleRow, y == 0 else { return positions }
        return positions.map { $0.offsetBy(dx: 0, dy: (bottom - $0.height) / 2) }
    }
}
