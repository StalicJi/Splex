import AppKit

/// 右側 Inspector：目前 Workspace 的摘要資訊。預設收起，需要時再展開（⌃⌘I）。
///
/// 第一版只顯示已有的資料（Workspace、Project、終端機數量、需要注意的提示）；
/// Agent 狀態、Mission、Git diff 等之後再擴充，先保留位置。
@MainActor
final class InspectorViewController: NSViewController {
    private let manager: WorkspaceManager
    private let workspaceValue = InspectorViewController.valueLabel()
    private let directoryValue = InspectorViewController.valueLabel()
    private let projectValue = InspectorViewController.valueLabel()
    private let sessionsValue = InspectorViewController.valueLabel()
    private let attentionValue = InspectorViewController.valueLabel()
    private let agentValue = InspectorViewController.valueLabel()

    init(manager: WorkspaceManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("InspectorViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        let header = NSTextField(labelWithString: "INSPECTOR")
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor

        let future = NSTextField(wrappingLabelWithString: "之後會加入：Mission、Git diff、測試結果")
        future.font = .systemFont(ofSize: 11)
        future.textColor = .tertiaryLabelColor

        let stack = NSStackView(views: [
            header,
            section("Workspace", workspaceValue, directoryValue),
            section("Project", projectValue),
            section("終端機", sessionsValue),
            section("需要注意", attentionValue),
            separator(),
            section("Agent 狀態", agentValue),
            separator(),
            future,
        ])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

        let container = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),
        ])
        view = container
        view.setAccessibilityLabel("Inspector")
    }

    func reload() {
        guard isViewLoaded else { return }
        guard let workspace = manager.selectedWorkspace else {
            [workspaceValue, directoryValue, projectValue, sessionsValue, attentionValue, agentValue]
                .forEach { $0.stringValue = "—" }
            return
        }
        workspaceValue.stringValue = workspace.name
        directoryValue.stringValue = (manager.currentDirectory(in: workspace.id).map {
            ($0 as NSString).abbreviatingWithTildeInPath
        }) ?? "—"
        projectValue.stringValue = manager.project(workspace.projectID)?.name ?? "未關聯"
        let total = workspace.tabs.reduce(0) { $0 + $1.paneSessions.count }
        let running = manager.runningSessionCount(in: workspace.id)
        sessionsValue.stringValue = "\(running)／\(total) 執行中，\(workspace.tabs.count) 個 Tab"
        attentionValue.stringValue = manager.latestAttention(in: workspace.id)?.attention.summary ?? "沒有"
        agentValue.stringValue = "尚未支援（之後偵測 Claude Code 等 Agent）"
    }

    // MARK: - 版面輔助

    private func section(_ title: String, _ values: NSTextField...) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        let stack = NSStackView(views: [titleLabel] + values)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        return stack
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private static func valueLabel() -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "—")
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = 200
        return label
    }
}
