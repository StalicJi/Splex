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
    /// 收起時略過的更新；展開後第一次顯示時把作用中窗格的卡片捲出來。
    private var skippedWhileCollapsed = false
    /// 已排定「展開後補上略過的更新」，同一次展開只排一次。
    private var isCatchUpScheduled = false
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
        scheduleCatchUpIfExpanded()
    }

    /// 切換 Workspace、Tab、窗格或窗格開關，以及 Inspector 展開時呼叫。
    func reload() {
        showAgentPanes()
    }

    /// `AgentMonitor` 每讀完一輪時呼叫。
    func refreshAgents() {
        showAgentPanes()
    }

    /// 作用中窗格沒變也把它的卡片捲出來（點作用中窗格的「子代理 N」）。
    func revealActivePane() {
        workbench.revealActiveCard()
    }

    /// 放在主視窗的 split view 裡、而且被收起；單獨使用（測試）時不算收起。
    private var isCollapsed: Bool {
        (parent as? NSSplitViewController)?.splitViewItem(for: self)?.isCollapsed ?? false
    }

    /// 拖分隔線展開不會經過主視窗的 `reload()`，由展開後的第一次排版補上收起時略過的更新。
    /// 排版途中換卡片內容會再觸發排版，所以延到這次排版結束後；選單或快速鍵展開時主視窗已經 `reload()` 過，
    /// 到時 `skippedWhileCollapsed` 已清掉，不會再更新一次。
    /// 不用 KVO 觀察 `isCollapsed`：文件沒保證拖曳改變時會發出通知，展開後的排版則一定會發生。
    private func scheduleCatchUpIfExpanded() {
        guard skippedWhileCollapsed, !isCatchUpScheduled, !isCollapsed else { return }
        isCatchUpScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isCatchUpScheduled = false
            if skippedWhileCollapsed { showAgentPanes() }
        }
    }

    /// 收起時看不到，略過更新，卡片不必每 2 秒重畫；展開時主視窗會呼叫 `reload()`，拖分隔線展開時見 `scheduleCatchUpIfExpanded()`。
    private func showAgentPanes() {
        guard isViewLoaded else { return }
        guard !isCollapsed else {
            skippedWhileCollapsed = true
            return
        }
        guard let workspace = manager.selectedWorkspace else {
            workbench.isHidden = true
            return
        }
        workbench.isHidden = false
        workbench.show(manager.agentPaneSummaries(in: workspace.id, activity: agentActivity), now: Date())
        if skippedWhileCollapsed {
            skippedWhileCollapsed = false
            workbench.revealActiveCard()
        }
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
