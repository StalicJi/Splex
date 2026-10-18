import AppKit

/// 任務的審閱畫面：上方摘要列（檔案數、增刪行數、基底前進了幾個 commit）與動作，下方沿用 Git 歷史的「變更」分頁。
///
/// 比較範圍是任務 worktree 目前的內容對上它和基底的分岔點，包含尚未 commit 與未追蹤的檔案。
/// 不自動輪詢；進入審閱與按重新整理（⌘R）時才讀取。Esc 等同「繼續修改」。
@MainActor
final class TaskReviewViewController: NSViewController {
    /// 摘要列上的動作；`.resume`、`.discard`、`.merge`。
    var onAction: ((TaskBarAction) -> Void)?

    private let summaryLabel = NSTextField(labelWithString: "")
    private let changes = GitChangesPane()
    private weak var tasks: TaskManager?
    private var task: TaskModel?
    private var loadRequest: Task<Void, Never>?

    override func loadView() {
        let root = ReviewRootView()
        root.identifier = NSUserInterfaceItemIdentifier("TaskReview")
        root.onCancel = { [weak self] in self?.onAction?(.resume) }

        summaryLabel.font = Typography.text
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let refreshButton = NSButton(title: "重新整理", target: self, action: #selector(refresh))
        refreshButton.keyEquivalent = "r"
        refreshButton.keyEquivalentModifierMask = .command
        refreshButton.toolTip = "重新整理（⌘R）"
        let resumeButton = NSButton(title: "繼續修改", target: self, action: #selector(resume))
        resumeButton.toolTip = "回到任務的終端機（Esc）"
        let discardButton = NSButton(title: "丟棄…", target: self, action: #selector(discard))
        let mergeButton = NSButton(title: "合併…", target: self, action: #selector(merge))
        for button in [refreshButton, resumeButton, discardButton, mergeButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        let header = NSStackView(views: [
            summaryLabel, NSView(), changes.accessoryView, refreshButton, GitInlineSeparator(),
            resumeButton, discardButton, mergeButton,
        ])
        header.spacing = Spacing.small
        header.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.gutter, bottom: 0, right: Spacing.gutter)
        header.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let rule = NSBox()
        rule.boxType = .separator

        let stack = NSStackView(views: [header, rule, changes.view])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        changes.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    /// 開始審閱這個任務：重新讀取摘要與變更。
    func load(_ task: TaskModel, from tasks: TaskManager) {
        self.task = task
        self.tasks = tasks
        reload()
    }

    func cancelRequests() {
        loadRequest?.cancel()
        loadRequest = nil
    }

    /// 讓 Esc 送到審閱畫面。
    func focus() {
        view.window?.makeFirstResponder(view)
    }

    private func reload() {
        guard let task, let tasks else { return }
        loadRequest?.cancel()
        summaryLabel.stringValue = "讀取中…"
        changes.showMessage("讀取中…")
        loadRequest = Task { [weak self] in
            do {
                let source = try await tasks.reviewChanges(task.id)
                guard !Task.isCancelled, let self else { return }
                summaryLabel.stringValue = Self.summary(of: source.review, baseBranch: task.baseBranch)
                changes.show(source)
                changes.sizeColumnToFit()
            } catch {
                guard !Task.isCancelled, let self else { return }
                let message = GitStyle.message(for: error)
                summaryLabel.stringValue = message
                changes.showMessage(message)
            }
        }
    }

    static func summary(of review: TaskReview, baseBranch: String) -> String {
        let counts = "修改 \(review.changes.count) 個檔案  +\(review.insertions) −\(review.deletions)"
        guard review.baseAheadCount > 0 else { return counts }
        return "\(counts)  ·  \(baseBranch) 已前進 \(review.baseAheadCount) 個 commit"
    }

    @objc private func refresh() { reload() }
    @objc private func resume() { onAction?(.resume) }
    @objc private func discard() { onAction?(.discard) }
    @objc private func merge() { onAction?(.merge) }
}

/// 審閱畫面的根 View：可以取得焦點，Esc（cancelOperation）交給審閱畫面處理。
private final class ReviewRootView: NSView {
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
