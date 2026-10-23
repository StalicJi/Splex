import AppKit

/// 任務列上的動作，交給 `MainWindowController` 處理。
enum TaskBarAction: Equatable {
    case review, resume, discard, retryCleanup
    /// 審閱畫面的「合併…」。
    case merge
    /// 清理一直失敗或任務遺失時，只移除紀錄。
    case forget
    /// 審閱畫面的「貼到 claude」：把審閱意見貼進任務的 claude。
    case pasteFeedback
}

extension TaskState {
    /// 任務列、Sidebar 顯示的狀態文字。
    var title: String {
        switch self {
        case .working: "進行中"
        case .reviewing: "審閱中"
        case .missing: "worktree 遺失"
        case .cleanupFailed: "清理未完成"
        }
    }

    /// 任務列、Sidebar 的狀態文字，依序加上「claude 閒置」與未貼上的意見數。
    ///
    /// 意見數只在進行中顯示：離開審閱會保留意見，要提醒回到審閱後再貼；審閱中摘要列已有「意見 (N)」。
    /// `isClaudeIdle` 由呼叫端判斷（Sidebar 只在 Workspace 沒有提示時傳 true）。
    func title(unpastedComments: Int, isClaudeIdle: Bool = false) -> String {
        var parts = [title]
        if isClaudeIdle {
            parts.append("claude 閒置")
        }
        if self == .working, unpastedComments > 0 {
            parts.append("意見 \(unpastedComments)")
        }
        return parts.joined(separator: " · ")
    }

    /// 狀態的白話說明（tooltip 用）；進行中與審閱中不需要說明。
    var explanation: String? {
        switch self {
        case .missing: "找不到這個任務的 Workspace、worktree 資料夾或 branch，只能丟棄或只移除紀錄"
        case .cleanupFailed: "合併或丟棄後，刪除 worktree 或 branch 失敗；可以重試清理"
        case .working, .reviewing: nil
        }
    }

    /// 說明加上失敗訊息（清理未完成時），以空行隔開。
    var tooltip: String? {
        var parts = [explanation].compactMap { $0 }
        if case .cleanupFailed(_, let message) = self { parts.append("失敗訊息：\(message)") }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }
}

/// 任務 Workspace 內容區最上方的一列：任務名稱、`task/<slug> ← 基底`、狀態，右側是主要動作與更多選單。
///
/// 主要動作依狀態切換：進行中是「審閱變更」、審閱中是「繼續修改」、清理未完成是「重試清理」，遺失時沒有；
/// 「丟棄任務…」一律放在更多選單。
@MainActor
final class TaskBarView: NSView {
    static let height: CGFloat = 28

    var onAction: ((TaskBarAction) -> Void)?

    private let nameLabel = NSTextField(labelWithString: "")
    private let branchLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private let errorLabel = NSTextField(labelWithString: "")
    private let primaryButton = NSButton(title: "", target: nil, action: nil)
    private let moreButton = NSButton(
        image: NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "更多") ?? NSImage(),
        target: nil, action: nil)
    private var primaryAction: TaskBarAction?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        nameLabel.font = Typography.textEmphasized
        branchLabel.font = Typography.data
        branchLabel.textColor = .secondaryLabelColor
        stateLabel.font = Typography.text
        stateLabel.textColor = .secondaryLabelColor
        errorLabel.font = Typography.text
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        primaryButton.bezelStyle = .rounded
        primaryButton.controlSize = .small
        primaryButton.target = self
        primaryButton.action = #selector(primaryPressed)
        // NSButton(image:) 的預設標題是「按鈕」，只顯示圖示時要清掉。
        moreButton.title = ""
        moreButton.imagePosition = .imageOnly
        moreButton.isBordered = false
        moreButton.contentTintColor = .secondaryLabelColor
        moreButton.setAccessibilityLabel("更多")
        moreButton.toolTip = "更多"
        moreButton.target = self
        moreButton.action = #selector(showMoreMenu)
        moreButton.menu = NSMenu()

        let icon = NSImageView(image: NSImage(systemSymbolName: "checklist", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let stack = NSStackView(views: [
            icon, nameLabel, branchLabel, GitInlineSeparator(), stateLabel, errorLabel, NSView(), primaryButton, moreButton,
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
        fatalError("TaskBarView 不支援從 Interface Builder 建立")
    }

    func update(_ task: TaskModel, unpastedComments: Int = 0) {
        nameLabel.stringValue = task.name
        branchLabel.stringValue = "\(task.branch) ← \(task.baseBranch)"
        stateLabel.stringValue = task.state.title(unpastedComments: unpastedComments)
        stateLabel.toolTip = task.state.tooltip
        switch task.state {
        case .working: primaryAction = .review
        case .reviewing: primaryAction = .resume
        case .cleanupFailed: primaryAction = .retryCleanup
        case .missing: primaryAction = nil
        }
        primaryButton.title = switch primaryAction {
        case .review: "審閱變更"
        case .resume: "繼續修改"
        case .retryCleanup: "重試清理"
        default: ""
        }
        primaryButton.isHidden = primaryAction == nil
        if case .cleanupFailed(_, let message) = task.state {
            errorLabel.stringValue = message
            errorLabel.toolTip = message
            errorLabel.isHidden = false
        } else {
            errorLabel.isHidden = true
        }
        setAccessibilityLabel("任務 \(task.name)，\(stateLabel.stringValue)")
        rebuildMoreMenu(for: task.state)
    }

    /// 「丟棄任務…」一律都有；清理未完成或遺失時多一個「只移除紀錄…」作為最後的出口。
    private func rebuildMoreMenu(for state: TaskState) {
        let menu = NSMenu()
        let discardItem = NSMenuItem(title: "丟棄任務…", action: #selector(discardPressed), keyEquivalent: "")
        discardItem.target = self
        menu.addItem(discardItem)
        switch state {
        case .cleanupFailed, .missing:
            let forgetItem = NSMenuItem(title: "只移除紀錄…", action: #selector(forgetPressed), keyEquivalent: "")
            forgetItem.target = self
            menu.addItem(forgetItem)
        case .working, .reviewing:
            break
        }
        moreButton.menu = menu
    }

    @objc private func forgetPressed() {
        onAction?(.forget)
    }

    @objc private func primaryPressed() {
        primaryAction.map { onAction?($0) }
    }

    @objc private func discardPressed() {
        onAction?(.discard)
    }

    @objc private func showMoreMenu() {
        moreButton.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.maxY + 4), in: moreButton)
    }
}
