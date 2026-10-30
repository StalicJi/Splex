import AppKit

/// 合併任務的 commit 訊息 sheet（spec 5.1 步驟 5、6）。
///
/// 開啟時 squash 已經放進主工作目錄的暫存區；按「合併」才 commit 並清理，按「取消」還原 squash。
/// commit 失敗（例如 pre-commit hook 拒絕）時由呼叫端還原並說明原因，sheet 先關閉。
@MainActor
final class TaskMergeSheet: NSObject {
    private static var presented: TaskMergeSheet?

    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    private let messageScrollView = NSTextView.scrollableTextView()
    private var messageView: NSTextView { messageScrollView.documentView as! NSTextView }
    private let progress = NSProgressIndicator()
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
    private let mergeButton = NSButton(title: "合併", target: nil, action: nil)
    private let onMerge: (String) async -> Void
    private let onCancel: () async -> Void

    /// 說明下一行的檢查參考狀態，例如「檢查：✕ 測試失敗（過期）」；檢查改了檔案時再接一句。沒有檢查結果為 nil。
    static func checkLine(for summary: TaskCheckSummary?, modifiedFileCount: Int) -> String? {
        guard let summary else { return nil }
        let glyph = switch summary.category {
        case .running: "…"
        case .passed: "✓"
        case .failed: "✕"
        case .incomplete: "−"
        }
        var line = "檢查：\(glyph) \(summary.text)"
        if modifiedFileCount > 0 { line += "。檢查改了 \(modifiedFileCount) 個檔案，會一起合併" }
        return line
    }

    /// `onMerge` 收到使用者確認的訊息，完成（成功或失敗）後 sheet 關閉。
    static func present(
        task: TaskModel, message: String, checkLine: String? = nil, on window: NSWindow,
        onMerge: @escaping (String) async -> Void, onCancel: @escaping () async -> Void
    ) {
        guard presented == nil else { return }
        let sheet = TaskMergeSheet(task: task, message: message, checkLine: checkLine, onMerge: onMerge, onCancel: onCancel)
        presented = sheet
        window.beginSheet(sheet.panel) { _ in presented = nil }
        sheet.panel.makeFirstResponder(sheet.messageView)
    }

    private init(
        task: TaskModel, message: String, checkLine: String?, onMerge: @escaping (String) async -> Void,
        onCancel: @escaping () async -> Void
    ) {
        self.onMerge = onMerge
        self.onCancel = onCancel
        super.init()
        panel.contentView = makeContentView(task: task, checkLine: checkLine)
        messageView.string = message
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.setContentSize(panel.contentView?.fittingSize ?? .zero)
    }

    private func makeContentView(task: TaskModel, checkLine: String?) -> NSView {
        let title = NSTextField(labelWithString: "合併任務「\(task.name)」到 \(task.baseBranch)")
        title.font = .boldSystemFont(ofSize: 13)
        let note = NSTextField(wrappingLabelWithString:
            "修改已經以 squash 放進主工作目錄的暫存區，確認 commit 訊息後合併成一個 commit。"
            + "合併後會結束這個任務的終端機，並移除 worktree 與 branch \(task.branch)。")
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: 11)
        note.preferredMaxLayoutWidth = 460

        messageScrollView.borderType = .bezelBorder
        messageScrollView.widthAnchor.constraint(equalToConstant: 460).isActive = true
        messageScrollView.heightAnchor.constraint(equalToConstant: 140).isActive = true
        messageView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        messageView.isRichText = false
        messageView.isAutomaticQuoteSubstitutionEnabled = false
        messageView.isAutomaticDashSubstitutionEnabled = false
        messageView.allowsUndo = true

        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        mergeButton.target = self
        mergeButton.action = #selector(merge)
        let buttons = NSStackView(views: [progress, NSView(), cancelButton, mergeButton])

        var views: [NSView] = [title, note]
        if let checkLine {
            let checkLabel = NSTextField(wrappingLabelWithString: checkLine)
            checkLabel.textColor = .secondaryLabelColor
            checkLabel.font = Typography.text
            checkLabel.preferredMaxLayoutWidth = 460
            views.append(checkLabel)
        }
        let stack = NSStackView(views: views + [messageScrollView, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        buttons.widthAnchor.constraint(equalTo: messageScrollView.widthAnchor).isActive = true
        messageScrollView.trailingAnchor.constraint(
            lessThanOrEqualTo: stack.trailingAnchor, constant: -stack.edgeInsets.right).isActive = true
        return stack
    }

    @objc private func merge() {
        let message = messageView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        setBusy()
        Task {
            await onMerge(message)
            close()
        }
    }

    @objc private func cancel() {
        setBusy()
        Task {
            await onCancel()
            close()
        }
    }

    private func setBusy() {
        mergeButton.isEnabled = false
        cancelButton.isEnabled = false
        messageView.isEditable = false
        progress.startAnimation(nil)
    }

    private func close() {
        panel.sheetParent?.endSheet(panel)
    }
}
