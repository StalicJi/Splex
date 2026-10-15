import AppKit

/// 右側 Inspector：目前 Workspace 的摘要。預設收起，需要時再展開（⌃⌘I）。
///
/// 層次：區段名稱（11pt medium）→ 值（12pt）；終端機數量是唯一的數字指標，用大字讓人一眼看到。
/// 只列出有內容的資訊，沒有需要注意的提示時整段隱藏。之後的 Agent 狀態也會以新的區段加在這裡。
@MainActor
final class InspectorViewController: NSViewController {
    private let manager: WorkspaceManager

    private let workspaceName = InspectorViewController.valueLabel()
    private let workspaceDirectory = InspectorViewController.valueLabel(secondary: true)
    private let projectName = InspectorViewController.valueLabel()
    private let runningCount = NSTextField(labelWithString: "")
    private let sessionsDetail = InspectorViewController.valueLabel(secondary: true)
    private let attentionSummary = InspectorViewController.valueLabel()
    private var attentionSection = NSView()

    init(manager: WorkspaceManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("InspectorViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        runningCount.font = Typography.metric
        runningCount.textColor = .labelColor
        attentionSummary.lineBreakMode = .byTruncatingTail
        workspaceDirectory.lineBreakMode = .byTruncatingMiddle
        attentionSection = section("需要注意", attentionSummary)

        let stack = NSStackView(views: [
            Typography.sectionHeader("INSPECTOR"),
            section("Workspace", workspaceName, workspaceDirectory),
            section("Project", projectName),
            section("執行中的終端機", runningCount, sessionsDetail),
            attentionSection,
        ])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = Spacing.section
        stack.setCustomSpacing(Spacing.gutter, after: stack.arrangedSubviews[0])
        stack.edgeInsets = NSEdgeInsets(
            top: Spacing.gutter, left: Spacing.gutter, bottom: Spacing.gutter, right: Spacing.gutter)

        // 與 Sidebar 相同的側欄材質，左右兩側欄看起來是同一套。
        let background = NSVisualEffectView()
        background.material = .sidebar
        background.blendingMode = .behindWindow
        background.state = .followsWindowActiveState
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            // 視窗內容延伸到工具列底下，上緣貼齊 safe area 才不會被工具列蓋住。
            stack.topAnchor.constraint(equalTo: background.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: background.bottomAnchor),
        ])
        view = background
        view.setAccessibilityLabel("Inspector")
    }

    func reload() {
        guard isViewLoaded else { return }
        guard let workspace = manager.selectedWorkspace else {
            set(workspaceName, "—")
            set(workspaceDirectory, "")
            set(projectName, "—")
            runningCount.stringValue = "0"
            set(sessionsDetail, "")
            attentionSection.isHidden = true
            return
        }
        set(workspaceName, workspace.name)
        set(workspaceDirectory, manager.currentDirectory(in: workspace.id).map {
            ($0 as NSString).abbreviatingWithTildeInPath
        } ?? "")
        set(projectName, manager.project(workspace.projectID)?.name ?? "未關聯")

        let total = workspace.tabs.reduce(0) { $0 + $1.paneSessions.count }
        let running = manager.runningSessionCount(in: workspace.id)
        runningCount.stringValue = "\(running)"
        var detail = "共 \(total) 個，\(workspace.tabs.count) 個 Tab"
        if running < total {
            detail += "，\(total - running) 個已結束"
        }
        set(sessionsDetail, detail)
        runningCount.setAccessibilityLabel("\(running) 個執行中，\(detail)")

        let attention = manager.latestAttention(in: workspace.id)?.attention.summary
        attentionSection.isHidden = attention == nil
        set(attentionSummary, attention ?? "")
    }

    // MARK: - 版面輔助

    /// 值只顯示一行，過長時截斷；完整內容放在 tooltip。
    private func set(_ label: NSTextField, _ value: String) {
        label.stringValue = value
        label.toolTip = value.isEmpty ? nil : value
    }

    /// 區段名稱與值為一組，VoiceOver 以區段名稱念出整組，不會逐行念到失去對應。
    private func section(_ title: String, _ values: NSView...) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = Typography.label
        titleLabel.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [titleLabel] + values)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.hairline
        stack.setCustomSpacing(Spacing.tight, after: titleLabel)
        stack.setAccessibilityElement(true)
        stack.setAccessibilityRole(.group)
        stack.setAccessibilityLabel(title)
        return stack
    }

    private static func valueLabel(secondary: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: "—")
        label.font = secondary ? Typography.caption : Typography.body
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
}
