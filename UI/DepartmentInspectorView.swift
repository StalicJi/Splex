import AppKit

@MainActor
final class DepartmentInspectorView: NSView {
    private struct Snapshot: Equatable {
        let conversation: DepartmentConversationID?
        let state: String
        let participants: String
        let count: Int
        let limit: Int
        let department: Department?
        let workspace: String
        let tab: String
        let canReveal: Bool
    }

    private var last: Snapshot?
    private let column = NSStackView()
    var onAction: ((DepartmentAction, DepartmentActionContext) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let scroll = VerticalScrollView(content: column)
        scroll.setAccessibilityLabel("部門 Inspector")
        column.orientation = .vertical
        column.alignment = .width
        column.spacing = Spacing.small
        DepartmentViews.pin(scroll, in: self, inset: Spacing.gutter)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(
        conversation: DepartmentConversation?, allPaused: Bool, department: Department?,
        workspace: String, tab: String, canReveal: Bool
    ) {
        let state: String = switch conversation?.state {
        case .ended: "已結束"
        case .paused: "已暫停"
        case .active: allPaused ? "已暫停" : "進行中"
        case nil: "未選擇對話"
        }
        let snapshot = Snapshot(conversation: conversation?.id, state: state,
                                participants: conversation?.participants.map(\.name).joined(separator: "、") ?? "—",
                                count: conversation?.departmentMessageCount ?? 0,
                                limit: conversation?.messageLimit ?? 10, department: department,
                                workspace: workspace, tab: tab, canReveal: canReveal)
        guard snapshot != last else { return }
        last = snapshot

        let progress = DepartmentProgressView(count: snapshot.count, limit: snapshot.limit)
        let thread = card("這段對話", [
            pair("狀態", state),
            pair("參與部門", snapshot.participants),
            pair("來回次數", conversation == nil ? "—" : "\(snapshot.count) / \(snapshot.limit)"),
            progress,
        ])
        let autopause = card("自動暫停", [pair("來回滿", "10 次"), pair("5h 用量到", "80%")])
        let selected: NSView
        if let department {
            let reveal = button(.goToTerminal, department.id)
            reveal.isEnabled = canReveal
            selected = card("\(department.name) 部門", [
                pair("職責", department.duty, wraps: true),
                pair("Workspace", workspace),
                pair("分頁", tab),
                DepartmentViews.row([reveal, button(.edit, department.id), DepartmentViews.spacer()], spacing: 4),
            ], department: department)
        } else {
            selected = card("選到的部門", [DepartmentViews.wrapped("尚未選取部門", color: .secondaryLabelColor)])
        }
        let approval = card("一定要你核准", [
            DepartmentViews.wrapped("合併、push、刪除都需要你的核准。部門之間的同意不能代替核准。",
                                    color: .secondaryLabelColor),
        ])
        for view in column.arrangedSubviews { column.removeArrangedSubview(view); view.removeFromSuperview() }
        for view in [thread, autopause, selected, approval] {
            column.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
    }

    private func card(_ title: String, _ views: [NSView], department: Department? = nil) -> NSView {
        let label = DepartmentViews.label(title, font: Typography.textEmphasized)
        let heading: NSView = if let department {
            DepartmentViews.row([DepartmentMarkView(number: department.markNumber, size: 16), label,
                                 DepartmentViews.spacer()])
        } else {
            label
        }
        let stack = DepartmentViews.column([heading] + views)
        return InspectorGroupView(content: stack)
    }

    private func pair(_ title: String, _ value: String, wraps: Bool = false) -> NSView {
        let key = DepartmentViews.label(title, color: .secondaryLabelColor)
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        let text = wraps ? DepartmentViews.wrapped(value) : DepartmentViews.label(value)
        text.alignment = .right
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return DepartmentViews.row([key, DepartmentViews.spacer(), text])
    }

    private func button(_ action: DepartmentAction, _ department: DepartmentID) -> DepartmentButton {
        DepartmentButton(action == .edit ? "編輯…" : action.title) { [weak self] in
            self?.onAction?(action, .department(department))
        }
    }
}

@MainActor
private final class DepartmentProgressView: NSView {
    private let fraction: CGFloat

    init(count: Int, limit: Int) {
        fraction = min(1, CGFloat(count) / CGFloat(max(1, limit)))
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 5).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("來回 \(count)／\(limit)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.selected.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
        guard fraction > 0 else { return }
        TechAccent.color.setFill()
        var completed = bounds
        completed.size.width *= fraction
        NSBezierPath(roundedRect: completed, xRadius: 2, yRadius: 2).fill()
    }
}
