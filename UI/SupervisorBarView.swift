import AppKit

/// 主管列上的動作，交給 `MainWindowController` 處理。
enum SupervisorBarAction: Equatable {
    case pause, resume, runNow, edit, openFolder, restart, regenerate
}

/// 主管列與 Sidebar 第二行共用的主管狀態；文字只在這裡決定，兩處不各自判斷。
struct SupervisorBarStatus: Equatable {
    var isPaused: Bool
    var nextRunAt: Date?
    var lastSkip: KnockSkipReason?
    var folderMissing: Bool
    /// 資料夾還在，但 `supervisor.json`（或 `RULES.md`）讀不懂。
    var configUnreadable = false
    var isRunning: Bool

    /// 依序取第一個成立的：資料夾不見 → 設定檔讀不懂 → 沒在執行 → 已暫停 → 上一輪沒送出的原因 → 下一輪時間。
    var text: String {
        if folderMissing { return "資料夾不見了" }
        if configUnreadable { return "設定檔讀不懂" }
        if !isRunning { return "主管沒在執行" }
        if isPaused { return "已暫停" }
        if let lastSkip, let skipText = Self.skipText(for: lastSkip) { return skipText }
        guard let nextRunAt else { return "" }
        return "下一輪 \(Self.clockFormatter.string(from: nextRunAt))"
    }

    /// 上一輪（含手動「立即執行」）沒送出的原因；只有使用者需要知道的才有文字。
    /// 暫停、資料夾不見、沒在執行已由前面的狀態涵蓋；使用者正在看、還沒到時間不是問題，回到「下一輪」。
    private static func skipText(for reason: KnockSkipReason) -> String? {
        switch reason {
        case .unsentInput: "主管窗格有未送出的輸入"
        case .busy: "主管忙碌中，這輪沒送出"
        case .waiting: "主管在等你，這輪沒送出"
        case .unknown: "讀不到主管狀態，這輪沒送出"
        case .paused, .folderMissing, .notRunning, .userWatching, .notDue: nil
        }
    }

    /// Sidebar 第二行：「主管 · <狀態>」；沒有狀態文字時只寫「主管」。
    var sidebarText: String {
        text.isEmpty ? "主管" : "主管 · \(text)"
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

/// 主管 Workspace 內容區最上方的一列：暫停／繼續、立即執行、編輯主管、開啟資料夾，與目前狀態。
///
/// 外觀沿用任務列（高度、字型、按鈕樣式）；資料夾不見、設定讀不懂或主管沒在執行時，多一顆修復用的按鈕。
@MainActor
final class SupervisorBarView: NSView {
    static let height: CGFloat = TaskBarView.height

    var onAction: ((SupervisorBarAction) -> Void)?

    private let statusLabel = NSTextField(labelWithString: "")
    private let pauseButton = NSButton(title: "暫停", target: nil, action: nil)
    private let runNowButton = NSButton(title: "立即執行", target: nil, action: nil)
    private let editButton = NSButton(title: "編輯主管", target: nil, action: nil)
    private let folderButton = NSButton(title: "開啟資料夾", target: nil, action: nil)
    private let repairButton = NSButton(title: "", target: nil, action: nil)
    private var isPaused = false
    private var repairAction: SupervisorBarAction?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let icon = NSImageView(image: NSImage(systemSymbolName: "person.2", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let titleLabel = NSTextField(labelWithString: "主管")
        titleLabel.font = Typography.textEmphasized
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusLabel.font = Typography.text
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(250), for: .horizontal)

        let actions: [(NSButton, Selector)] = [
            (pauseButton, #selector(pausePressed)), (runNowButton, #selector(runNowPressed)),
            (editButton, #selector(editPressed)), (folderButton, #selector(folderPressed)),
            (repairButton, #selector(repairPressed)),
        ]
        for (button, action) in actions {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = action
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let stack = NSStackView(views: [
            icon, titleLabel, GitInlineSeparator(), statusLabel, NSView(),
            repairButton, pauseButton, runNowButton, editButton, folderButton,
        ])
        stack.spacing = Spacing.small
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.gutter, bottom: 0, right: Spacing.gutter)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let rule = NSBox()
        rule.boxType = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        addSubview(rule)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: rule.topAnchor),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SupervisorBarView 不支援從 Interface Builder 建立")
    }

    func update(status: SupervisorBarStatus) {
        statusLabel.stringValue = status.text
        isPaused = status.isPaused
        pauseButton.title = status.isPaused ? "繼續" : "暫停"
        // 資料夾不見或設定讀不懂時優先修資料夾；它會一併讓重新啟動失敗，所以不同時顯示兩顆。
        if status.folderMissing || status.configUnreadable {
            repairAction = .regenerate
            repairButton.title = "重新產生"
        } else if !status.isRunning {
            repairAction = .restart
            repairButton.title = "重新啟動"
        } else {
            repairAction = nil
        }
        repairButton.isHidden = repairAction == nil
        setAccessibilityLabel(["主管", status.text].filter { !$0.isEmpty }.joined(separator: "，"))
    }

    @objc private func pausePressed() { onAction?(isPaused ? .resume : .pause) }
    @objc private func runNowPressed() { onAction?(.runNow) }
    @objc private func editPressed() { onAction?(.edit) }
    @objc private func folderPressed() { onAction?(.openFolder) }
    @objc private func repairPressed() { repairAction.map { onAction?($0) } }
}
