import AppKit

struct IssueHandoffRecord: Equatable {
    enum Destination: Equatable {
        case workspace(WorkspaceID)
        case conversation(BotSelection)
    }

    let createdAt: Date
    let title: String
    let status: String
    let destination: Destination?
}

@MainActor
final class IssueHandoffListView: NSStackView {
    private var records: [IssueHandoffRecord] = []
    var onNavigate: ((IssueHandoffRecord.Destination) -> Void)?

    func show(_ records: [IssueHandoffRecord]) {
        guard records != self.records else { return }
        self.records = records
        for row in arrangedSubviews { row.removeFromSuperview() }
        isHidden = records.isEmpty

        for (index, record) in records.enumerated() {
            let title = NSTextField(labelWithString: record.title)
            title.font = Typography.text
            title.lineBreakMode = .byTruncatingTail
            title.toolTip = record.title
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let status = NSTextField(labelWithString: record.status)
            status.font = Typography.text
            status.textColor = BotChatColors.secondary
            var views: [NSView] = [title, status]
            if let destination = record.destination {
                let action = if case .conversation = destination { "開啟對話" } else { "前往" }
                let button = GitLabTextButton(title: action, action: #selector(navigate(_:)), target: self)
                button.tag = index
                button.setAccessibilityLabel("\(action)\(record.title)")
                views.append(button)
            }
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: views + [spacer])
            row.spacing = Spacing.small
            row.alignment = .firstBaseline
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
    }

    func setNavigationEnabled(_ enabled: Bool) {
        for case let row as NSStackView in arrangedSubviews {
            for case let button as GitLabTextButton in row.arrangedSubviews { button.isEnabled = enabled }
        }
    }

    @objc private func navigate(_ sender: NSButton) {
        guard sender.isEnabled, records.indices.contains(sender.tag) else { return }
        if let destination = records[sender.tag].destination { onNavigate?(destination) }
    }
}
