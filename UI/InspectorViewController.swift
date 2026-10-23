import AppKit

/// 右側 Inspector：AI 工作台。預設收起，需要時再展開（⌃⌘I）。
///
/// 只有一個「AI 窗格」區段（`AgentWorkbenchView`）：目前 Workspace 每個 Claude Code／Codex 窗格一張卡片，
/// 顯示狀態、最後回答與執行中的子代理，點卡片切換到那個窗格。資料由 `AgentMonitor` 每 2 秒更新。
///
/// 區段跟內容一樣高，下方留白；卡片多時在區段內捲動，內容多寡不影響視窗高度。
/// Inspector 窄於 `InspectorGroup.compactWidth` 時改用精簡版面（狀態欄位只有符號、經過時間移到 tooltip）。
@MainActor
final class InspectorViewController: NSViewController {
    private let manager: WorkspaceManager
    /// 點卡片時呼叫，主視窗接到共用的 `reveal`。
    var onRevealSession: ((SessionID) -> Void)?

    private let workbench = AgentWorkbenchView()
    /// 某個終端機目前的 AI CLI 狀態（來自 `AgentMonitor`）；預設都沒有。
    private let agentActivity: (SessionID) -> AgentActivity?
    /// 打開時的寬度，也是可以拖到的最寬。
    static let preferredWidth: CGFloat = 320

    init(manager: WorkspaceManager, agentActivity: @escaping (SessionID) -> AgentActivity? = { _ in nil }) {
        self.manager = manager
        self.agentActivity = agentActivity
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("InspectorViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        workbench.onReveal = { [weak self] in self?.reveal($0) }

        // 與 Sidebar 相同的側欄材質，左右兩側欄看起來是同一套。
        let background = NSVisualEffectView()
        background.material = .sidebar
        background.blendingMode = .behindWindow
        background.state = .followsWindowActiveState
        workbench.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(workbench)
        NSLayoutConstraint.activate([
            // 視窗內容延伸到工具列底下，上緣貼齊 safe area 才不會被工具列蓋住。
            workbench.topAnchor.constraint(equalTo: background.safeAreaLayoutGuide.topAnchor, constant: Spacing.gutter),
            workbench.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: Spacing.gutter),
            background.trailingAnchor.constraint(equalTo: workbench.trailingAnchor, constant: Spacing.gutter),
            // 區段跟內容一樣高，下方留白；內容再多也只用到 Inspector 的下緣。
            background.bottomAnchor.constraint(greaterThanOrEqualTo: workbench.bottomAnchor, constant: Spacing.gutter),
        ])
        view = background
        view.setAccessibilityLabel("Inspector")
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // 收起時寬度是 0，不算變窄。
        guard view.bounds.width > 0 else { return }
        workbench.isCompact = view.bounds.width < InspectorGroup.compactWidth
    }

    /// 切換 Workspace、Tab、窗格或窗格開關時呼叫。
    func reload() {
        showAgentPanes()
    }

    /// `AgentMonitor` 每讀完一輪時呼叫。
    func refreshAgents() {
        showAgentPanes()
    }

    private func showAgentPanes() {
        guard isViewLoaded else { return }
        guard let workspace = manager.selectedWorkspace else {
            workbench.isHidden = true
            return
        }
        workbench.isHidden = false
        workbench.show(manager.agentPaneSummaries(in: workspace.id, activity: agentActivity), now: Date())
    }

    /// 有接主視窗的 `reveal` 時交給它（離開審閱、交出焦點）；沒接時只切換到那個窗格。
    private func reveal(_ sessionID: SessionID) {
        if let onRevealSession {
            onRevealSession(sessionID)
        } else {
            manager.revealSession(sessionID)
        }
    }
}
