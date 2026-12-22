import AppKit

enum InspectorAction: Equatable {
    case terminal(SessionID)
    case taskChecks(TaskID)
    case draft(IssueCommentTarget)
}

struct InspectorActionRow: Equatable {
    let action: InspectorAction
    let title: String
    let detail: String
    let symbol: String
    let tone: SessionStatus?
}

@MainActor
final class InspectorActionListView: NSView {
    var onSelect: ((InspectorAction) -> Void)?

    private let heading: NSTextField
    private let count = Typography.dataLabel("")
    private let rows = NSStackView()
    private var displayed: [InspectorActionRow] = []

    init(title: String) {
        heading = Typography.sectionHeader(title)
        super.init(frame: .zero)

        let header = NSStackView(views: [heading, NSView(), count])
        header.alignment = .firstBaseline
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = Spacing.tight
        let column = NSStackView(views: [header, rows])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = Spacing.tight
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -2 * InspectorGroup.padding),
            rows.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
        heading.setAccessibilityElement(false)
        count.setAccessibilityElement(false)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("InspectorActionListView 不支援從 Interface Builder 建立") }

    func show(_ entries: [InspectorActionRow]) {
        guard displayed != entries else { return }
        displayed = entries
        isHidden = entries.isEmpty
        count.stringValue = String(entries.count)
        setAccessibilityValue("\(entries.count) 項")
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in entries {
            let button = InspectorActionButton(entry: entry)
            button.onSelect = { [weak self] in self?.onSelect?(entry.action) }
            rows.addArrangedSubview(button)
            button.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
    }
}

@MainActor
private final class InspectorActionButton: NSButton {
    var onSelect: (() -> Void)?

    private let icon = NSImageView()
    private let tone: SessionStatus?

    init(entry: InspectorActionRow) {
        tone = entry.tone
        super.init(frame: .zero)
        isBordered = false
        target = self
        action = #selector(selectEntry)
        focusRingType = .exterior
        setAccessibilityLabel("\(entry.title)，\(entry.detail)")
        toolTip = "\(entry.title)\n\(entry.detail)"

        let title = NSTextField(labelWithString: entry.title)
        title.font = Typography.textEmphasized
        let detail = NSTextField(labelWithString: entry.detail)
        detail.font = Typography.text
        detail.textColor = .secondaryLabelColor
        for label in [title, detail] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let labels = NSStackView(views: [title, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = Spacing.hairline

        let symbolSize = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        icon.image = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolSize)
        let arrow = NSImageView()
        arrow.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        arrow.contentTintColor = .secondaryLabelColor
        let row = NSStackView(views: [icon, labels, arrow])
        row.alignment = .centerY
        row.spacing = Spacing.small
        let card = InspectorGroupView(content: row)
        card.setAccessibilityElement(false)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor), card.bottomAnchor.constraint(equalTo: bottomAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor), card.trailingAnchor.constraint(equalTo: trailingAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16), arrow.widthAnchor.constraint(equalToConstant: 10),
            title.widthAnchor.constraint(equalTo: labels.widthAnchor), detail.widthAnchor.constraint(equalTo: labels.widthAnchor),
        ])
        updateIconColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("InspectorActionButton 不支援從 Interface Builder 建立") }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point).map { _ in self } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateIconColor()
    }

    private func updateIconColor() {
        icon.contentTintColor = tone.map {
            StatusColors.color(for: $0, palette: StatusBadge.palette, appearance: effectiveAppearance)
        } ?? .controlAccentColor
    }

    @objc private func selectEntry() { onSelect?() }
}
