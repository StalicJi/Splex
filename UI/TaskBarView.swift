import AppKit

/// 任務列上的動作，交給 `MainWindowController` 處理。
enum TaskBarAction: Equatable {
    case review, resume, discard, retryCleanup
    /// 審閱中任務列的「合併…」（任務選單 ⇧⌘M 也走這裡）。
    case merge
    /// 清理一直失敗或任務遺失時，只移除紀錄。
    case forget
    /// 審閱畫面的「貼到 {agent}」：把審閱意見貼進任務的 agent。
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

    /// 任務列、Sidebar 的狀態文字，依序加上「{agent} 閒置」與未貼上的意見數。
    ///
    /// 意見數只在進行中顯示：離開審閱會保留意見，要提醒回到審閱後再貼；審閱中摘要列已有「意見 (N)」。
    /// `idleAgent` 由呼叫端判斷：agent 閒置時傳入任務的 agent（Sidebar 只在 Workspace 沒有提示時傳）。
    func title(unpastedComments: Int, idleAgent: TaskAgent? = nil) -> String {
        var parts = [title]
        if let idleAgent {
            parts.append("\(idleAgent.rawValue) 閒置")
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

extension TaskModel {
    /// tooltip 依序是傳入的文字、「由 {agent} 執行」，CLI 開啟的任務再加一行開啟者；以換行連接。
    func tooltip(addingAgentAndOriginTo tooltip: String?) -> String {
        let origin = origin.map { "由「\($0.workspaceName)」的終端機以 splex 開啟" }
        return [tooltip, "由 \(botName ?? agentType.rawValue) 執行", origin].compactMap { $0 }.joined(separator: "\n")
    }
}

/// 任務列需要的、不屬於任務紀錄本身的資訊。
struct TaskBarContext: Equatable {
    let unpastedComments: Int
    let agentStatus: AgentPaneStatus
    /// 檢查狀態；沒有設定檢查或還沒跑過時為 nil，任務列不顯示。
    var checkSummary: TaskCheckSummary?
    var worktreeTabAgents: WorktreeTabAgents = .none
    var botStatus: String?
}

/// 任務 worktree 裡的 Tab agent 是否還開著（窗格前景仍是 agent）、有沒有在忙，決定任務列取代「可以審閱」的句子。
enum WorktreeTabAgents: Equatable {
    case none
    /// 至少一個開著，但都沒有在忙（閒置、在等使用者或讀不到狀態）。
    case open
    /// 至少一個在忙；和自動檢查暫緩的「忙」同一個判斷（`AgentPaneStatus.busy`）。
    case working

    static func summarize(_ statuses: [AgentPaneStatus]) -> WorktreeTabAgents {
        if statuses.contains(.busy) { return .working }
        return statuses.contains { $0 != .none } ? .open : .none
    }

    /// 取代「可以審閱」提示的句子；沒有 Tab agent 開著時為 nil。
    var reviewHintReplacement: String? {
        switch self {
        case .none: nil
        case .open: "worktree 還有 Tab agent 開著"
        case .working: "Tab agent 還在這個 worktree 工作"
        }
    }
}

/// 任務 Workspace 內容區最上方的一列：任務名稱、`task/<slug> ← 基底`、狀態，右側是主要動作與更多選單。
///
/// 任務的生命週期動作只放在這裡（審閱畫面只負責內容）。主要動作依狀態切換：進行中是「審閱變更」、
/// 審閱中是「繼續修改」再加「合併…」、清理未完成是「重試清理」，遺失時沒有；「丟棄任務…」一律放在更多選單。
@MainActor
final class TaskBarView: NSView {
    static let height: CGFloat = 28

    var onAction: ((TaskBarAction) -> Void)?

    private let nameLabel = NSTextField(labelWithString: "")
    private let branchLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private let checkSeparatorLabel = NSTextField(labelWithString: "·")
    private let checkIcon = NSImageView()
    private let checkLabel = NSTextField(labelWithString: "")
    private var checkSummary: TaskCheckSummary?
    private let nextStepLabel = NSTextField(labelWithString: "")
    private let errorLabel = NSTextField(labelWithString: "")
    private let primaryButton = NSButton(title: "", target: nil, action: nil)
    private let mergeButton = NSButton(title: "合併…", target: nil, action: nil)
    private let moreButton = NSButton(
        image: NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "更多") ?? NSImage(),
        target: nil, action: nil)
    private var primaryAction: TaskBarAction?
    /// 目前 ⋯ 選單有沒有「只移除紀錄…」；任務列每秒更新一次，內容沒變就不重建，不會換掉使用者正打開的選單。
    private var moreMenuIncludesForget: Bool?

    /// 視窗窄時的壓縮順序，數字越小越先被截斷：下一步 → 錯誤訊息 → branch → 檢查短句 → 名稱；狀態字與按鈕不壓縮。
    private enum CompressionOrder {
        static let nextStep = NSLayoutConstraint.Priority(240)
        static let error = NSLayoutConstraint.Priority(245)
        static let branch = NSLayoutConstraint.Priority(250)
        static let check = NSLayoutConstraint.Priority(252)
        static let name = NSLayoutConstraint.Priority(255)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        nameLabel.font = Typography.textEmphasized
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(CompressionOrder.name, for: .horizontal)
        branchLabel.font = Typography.data
        branchLabel.textColor = .secondaryLabelColor
        // 頭尾（task/ 前綴與基底）比中段好辨認，從中間截斷。
        branchLabel.lineBreakMode = .byTruncatingMiddle
        branchLabel.setContentCompressionResistancePriority(CompressionOrder.branch, for: .horizontal)
        stateLabel.font = Typography.text
        stateLabel.textColor = .secondaryLabelColor
        stateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        for label in [checkSeparatorLabel, checkLabel] {
            label.font = Typography.text
            label.textColor = .secondaryLabelColor
        }
        checkSeparatorLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        checkIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        checkIcon.setContentHuggingPriority(.required, for: .horizontal)
        checkLabel.lineBreakMode = .byTruncatingTail
        checkLabel.setContentCompressionResistancePriority(CompressionOrder.check, for: .horizontal)
        for view in [checkSeparatorLabel, checkIcon, checkLabel] as [NSView] { view.isHidden = true }
        nextStepLabel.font = Typography.text
        nextStepLabel.textColor = .secondaryLabelColor
        nextStepLabel.lineBreakMode = .byTruncatingTail
        nextStepLabel.setContentCompressionResistancePriority(CompressionOrder.nextStep, for: .horizontal)
        errorLabel.font = Typography.text
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.setContentCompressionResistancePriority(CompressionOrder.error, for: .horizontal)

        for button in [primaryButton, mergeButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        primaryButton.action = #selector(primaryPressed)
        mergeButton.action = #selector(mergePressed)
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
            icon, nameLabel, branchLabel, GitInlineSeparator(), stateLabel,
            checkSeparatorLabel, checkIcon, checkLabel, nextStepLabel, errorLabel, NSView(),
            primaryButton, mergeButton, moreButton,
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

    /// 狀態字後面的一句下一步；清理未完成、worktree 遺失沒有下一步。
    ///
    /// 分不出「忙」與「等授權」的 agent（`reportsWaitingForApproval == false`）用另一組句子，關鍵詞放前面，
    /// 因為下一步是任務列最先被截斷的欄位。
    ///
    /// 任務進行中、原本會提示可以審閱時，若 worktree 裡還有 Tab agent 開著，改提醒它（在忙時說還在工作）。
    static func nextStep(
        for task: TaskModel, status: AgentPaneStatus, worktreeTabAgents: WorktreeTabAgents = .none, botStatus: String? = nil
    ) -> String? {
        if let bot = task.botName { return "\(bot) \(botStatus ?? "工作狀態無法取得")" }
        let agent = task.agentType.rawValue
        let canTellApproval = task.agentType.reportsWaitingForApproval
        let tabAgentHint = worktreeTabAgents.reviewHintReplacement
        switch (task.state, status) {
        case (.working, .idle) where tabAgentHint != nil, (.working, .none) where tabAgentHint != nil:
            return tabAgentHint
        case (.working, .idle): return "下一步：審閱（⌥⌘R）"
        case (.working, .busy):
            return canTellApproval ? "\(agent) 在做，等它做完再審閱" : "\(agent) 在做或等授權，等它停下來再審閱"
        case (.working, .waiting(let text)): return text == "等你授權" ? "\(agent) 在等你授權" : "\(agent) 在等你回覆"
        case (.working, .unknown): return canTellApproval ? "\(agent) 啟動中…" : "讀不到 \(agent) 的狀態"
        case (.working, .none): return "沒有執行中的 \(agent)，可以審閱"
        case (.reviewing, .idle): return "下一步：貼意見（⌘↩）或合併（⇧⌘M）"
        case (.reviewing, .busy):
            return canTellApproval ? "\(agent) 在做，等它做完再貼意見" : "\(agent) 在做或等授權，等它停下來再貼意見"
        case (.reviewing, .waiting): return "\(agent) 在等你授權 · ⌥⌘R 回到終端機（意見保留）"
        // 審閱中沒有 agent 或讀不到狀態時，spec 沒有對應句子，不顯示。
        case (.reviewing, .none), (.reviewing, .unknown), (.cleanupFailed, _), (.missing, _): return nil
        }
    }

    func update(_ task: TaskModel, context: TaskBarContext) {
        nameLabel.stringValue = task.name
        nameLabel.toolTip = task.tooltip(addingAgentAndOriginTo: nil)
        branchLabel.stringValue = "\(task.branch) ← \(task.baseBranch) · \(task.agentType.rawValue)"
        stateLabel.stringValue = task.state.title(unpastedComments: context.unpastedComments)
        stateLabel.toolTip = task.state.tooltip
        updateCheck(context.checkSummary)
        let nextStep = Self.nextStep(
            for: task, status: context.agentStatus, worktreeTabAgents: context.worktreeTabAgents, botStatus: context.botStatus)
        nextStepLabel.stringValue = nextStep ?? ""
        nextStepLabel.isHidden = nextStep == nil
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
        primaryButton.toolTip = switch primaryAction {
        case .review: "審閱變更（⌥⌘R）"
        case .resume: "回到終端機，意見會保留（Esc／⌥⌘R）"
        default: nil
        }
        primaryButton.isHidden = primaryAction == nil
        mergeButton.isHidden = task.state != .reviewing
        mergeButton.toolTip = "合併回 \(task.baseBranch)，會先確認（⇧⌘M）"
        if case .cleanupFailed(_, let message) = task.state {
            errorLabel.stringValue = message
            errorLabel.toolTip = message
            errorLabel.isHidden = false
        } else {
            errorLabel.isHidden = true
        }
        setAccessibilityLabel(
            (["任務 \(task.name)", stateLabel.stringValue] + [context.checkSummary?.accessibilityLabel, nextStep].compactMap { $0 })
            .joined(separator: "，"))
        updateMoreMenu(for: task.state)
    }

    /// 檢查短句接在狀態字後面，不能點；細節在 tooltip。顏色取自這個 view 的外觀（`viewDidChangeEffectiveAppearance` 會重套）。
    private func updateCheck(_ summary: TaskCheckSummary?) {
        checkSummary = summary
        for view in [checkSeparatorLabel, checkIcon, checkLabel] as [NSView] { view.isHidden = summary == nil }
        checkLabel.stringValue = summary?.text ?? ""
        checkLabel.toolTip = summary?.tooltip
        checkIcon.toolTip = summary?.tooltip
        checkIcon.image = summary?.symbolImage()
        applyCheckColor()
    }

    private func applyCheckColor() {
        guard let checkSummary else { return }
        let color = checkSummary.color(in: effectiveAppearance)
        checkIcon.contentTintColor = color
        checkLabel.textColor = color
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCheckColor()
    }

    /// 「丟棄任務…」一律都有；清理未完成或遺失時多一個「只移除紀錄…」作為最後的出口。
    private func updateMoreMenu(for state: TaskState) {
        let includesForget = switch state {
        case .cleanupFailed, .missing: true
        case .working, .reviewing: false
        }
        guard includesForget != moreMenuIncludesForget else { return }
        moreMenuIncludesForget = includesForget
        let menu = NSMenu()
        menu.addItem(menuItem("丟棄任務…", action: #selector(discardPressed)))
        if includesForget {
            menu.addItem(menuItem("只移除紀錄…", action: #selector(forgetPressed)))
        }
        moreButton.menu = menu
    }

    private func menuItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func forgetPressed() {
        onAction?(.forget)
    }

    @objc private func primaryPressed() {
        primaryAction.map { onAction?($0) }
    }

    @objc private func mergePressed() {
        onAction?(.merge)
    }

    @objc private func discardPressed() {
        onAction?(.discard)
    }

    @objc private func showMoreMenu() {
        moreButton.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.maxY + 4), in: moreButton)
    }
}
