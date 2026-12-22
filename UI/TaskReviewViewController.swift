import AppKit

/// 任務的審閱畫面：上方摘要列（檔案數、增刪行數、基底前進了幾個 commit），下方沿用 Git 歷史的「變更」分頁。
///
/// 只負責內容（看 diff、留意見、貼回）；「繼續修改」「合併…」「丟棄任務…」等生命週期動作只在任務列。
/// 比較範圍是任務 worktree 目前的內容對上它和基底的分岔點，包含尚未 commit 與未追蹤的檔案。
/// 不自動輪詢；進入審閱與按重新整理（⌘R）時才讀取。Esc 等同「繼續修改」。
///
/// 審閱意見存在外層傳進來的 `ReviewCommentBook`：雙擊、右鍵或選取後按 Return 打開編輯 popover，
/// 摘要列的「意見 (N)」打開清單，「貼到 {agent}」（⌘↩）交給外層處理。
///
/// 右欄是可收合的簡報面板（`TaskBriefPanel`）：任務描述、驗收條件與檢查結果；收合狀態只記在記憶體。
@MainActor
final class TaskReviewViewController: NSViewController, GitDiffCommenting, NSPopoverDelegate {
    /// 摘要列的「貼到 {agent}」送 `.pasteFeedback`；Esc（沒有開著的 popover 時）送 `.resume`。
    var onAction: ((TaskBarAction) -> Void)?
    /// 測試用：目前開著的編輯 popover。
    var editor: ReviewCommentEditor? { editing?.editor }
    /// 測試用：目前開著的意見清單 popover。
    private(set) var commentList: ReviewCommentList?
    /// 任務檢查：簡報面板的動作、附上檢查失敗的旗標，以及進入審閱與 ⌘R 時重算過期。
    weak var checks: TaskCheckCoordinator?
    /// 簡報面板顯示的檢查狀態；主視窗換成可在測試注入的 `checkStatusProvider`。
    var checkStatus: ((TaskID) -> TaskCheckStatus)?
    /// 「意見 (N)」與「貼到 {agent}」依這個數量；沒設定時只算程式碼意見。
    var pendingFeedbackCount: ((TaskID) -> Int)?
    /// 簡報面板的「編輯檢查…」。
    var onEditChecks: (() -> Void)?
    /// 使用者要不要顯示簡報面板；同一次 App 執行期間記住（不存檔）。
    /// 審閱畫面太窄時面板會暫時收起（像系統的側欄），寬度夠了再出現，這個值不變。
    var isBriefVisible = true {
        didSet { updateBriefVisibility() }
    }

    private let comments: ReviewCommentBook
    private let summaryLabel = NSTextField(labelWithString: "")
    private let commentsButton = NSButton(title: "", target: nil, action: nil)
    private let pasteButton = CommandReturnButton(title: "貼到 claude", target: nil, action: nil)
    private let changes = GitChangesPane()
    private let briefPanel = TaskBriefPanel()
    private weak var checksPopoverPanel: TaskBriefPanel?
    /// 分隔線與簡報面板的外框；寬度優先度低於視窗保持大小，面板不會把視窗撐寬（640pt 仍放得下審閱畫面）。
    private let briefContainer = NSView()
    /// 變更區至少要留的寬度；審閱畫面比這個加上面板還窄時收起面板。
    private static let minimumChangesWidth: CGFloat = 360
    private weak var tasks: TaskManager?
    private var task: TaskModel?
    private var loadRequest: Task<Void, Never>?
    /// 有意見、但畫面沒載入 diff 的檔案，目前的 diff 列；只用來判斷意見位置有沒有變動。
    private var commentedRows: [String: [GitDiffRow]] = [:]
    /// 最近一次讀到的修改檔案路徑，判斷意見的檔案是否已無修改；nil 表示還沒讀到或讀取失敗。
    private var reviewedPaths: Set<String>?
    /// 編輯或清單 popover，同時只開一個（測試會讀取）。
    private(set) var popover: NSPopover?
    /// 開著的編輯 popover 與它的草稿放在哪裡。
    private var editing: Editing?
    /// 編輯 popover 不是按「儲存」或「取消」關掉時（點外面）留下的內容；只在記憶體，離開審閱時清空。
    private var drafts: [DraftKey: String] = [:]

    private struct Editing {
        let editor: ReviewCommentEditor
        let draftKey: DraftKey
    }

    /// 新意見的草稿依錨定的位置保存，編輯既有意見的草稿依該意見保存。
    private struct DraftKey: Hashable {
        enum Target: Hashable {
            case anchor(path: String, side: ReviewCommentAnchor.Side, lines: ClosedRange<Int>)
            case comment(UUID)
        }

        let task: TaskID
        let target: Target
    }

    init(comments: ReviewCommentBook) {
        self.comments = comments
        super.init(nibName: nil, bundle: nil)
        changes.commenting = self
        // ⌘R 後清單先於 diff 更新；diff 載入後再更新一次，「位置已變動」才對得上。
        changes.onDiffLoad = { [weak self] in self?.refreshCommentList() }
        comments.onChange = { [weak self] id in
            guard let self, id == task?.id else { return }
            commentsDidChange()
        }
        updateCommentButtons()
        connectBriefPanel(briefPanel)
        connectBriefKeyViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TaskReviewViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        let root = ReviewRootView()
        root.identifier = NSUserInterfaceItemIdentifier("TaskReview")
        root.onCancel = { [weak self] in self?.cancelOperation() }

        summaryLabel.font = Typography.text
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let refreshButton = NSButton(title: "重新整理", target: self, action: #selector(refresh))
        refreshButton.keyEquivalent = "r"
        refreshButton.keyEquivalentModifierMask = .command
        refreshButton.toolTip = "重新整理（⌘R）"
        commentsButton.target = self
        commentsButton.action = #selector(showCommentList)
        commentsButton.toolTip = "列出這次審閱的意見"
        pasteButton.target = self
        pasteButton.action = #selector(pasteFeedback)
        for button in [commentsButton, pasteButton, refreshButton] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        let header = NSStackView(views: [
            summaryLabel, NSView(), changes.accessoryView, commentsButton, pasteButton, refreshButton,
        ])
        header.spacing = Spacing.small
        header.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.gutter, bottom: 0, right: Spacing.gutter)
        header.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let rule = NSBox()
        rule.boxType = .separator

        buildBriefContainer()
        // 變更區吃掉多出來的寬度，簡報面板固定 320pt；面板收起（隱藏）時從排列中拿掉，變更區撐滿整個寬度。
        // 預設的 gravityAreas 不會把變更區拉到 body 的尾端，收起後右側會留下一片空白，所以用 fill。
        changes.view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let body = NSStackView(views: [changes.view, briefContainer])
        body.distribution = .fill
        body.detachesHiddenViews = true
        body.spacing = 0
        body.alignment = .height
        body.setHuggingPriority(.defaultLow, for: .vertical)

        let stack = NSStackView(views: [header, rule, body])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        changes.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            // alignment .width 只讓排列的 View 彼此等寬，不保證貼齊 stack 兩側；body 明確撐滿審閱畫面的寬度。
            body.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateBriefVisibility()
    }

    private func buildBriefContainer() {
        // NSBox 依 frame 的長寬決定方向；零大小會當成橫線、以 750 抱緊高度，把整個審閱畫面壓扁。
        let separator = NSBox(frame: NSRect(x: 0, y: 0, width: 1, height: 100))
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        briefPanel.translatesAutoresizingMaskIntoConstraints = false
        briefContainer.addSubview(separator)
        briefContainer.addSubview(briefPanel)
        briefContainer.clipsToBounds = true
        let width = briefContainer.widthAnchor.constraint(equalToConstant: TaskBriefPanel.width + 1)
        width.priority = .windowSizeStayPut - 10
        NSLayoutConstraint.activate([
            width,
            separator.topAnchor.constraint(equalTo: briefContainer.topAnchor),
            separator.bottomAnchor.constraint(equalTo: briefContainer.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: briefContainer.leadingAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
            briefPanel.topAnchor.constraint(equalTo: briefContainer.topAnchor),
            briefPanel.bottomAnchor.constraint(equalTo: briefContainer.bottomAnchor),
            briefPanel.leadingAnchor.constraint(equalTo: separator.trailingAnchor),
        ])
    }

    /// 簡報面板接在變更區 Tab 循環（搜尋欄 → 檔案清單 → diff）的尾端；面板收起時它的控制項隱藏，loop 自動略過。
    /// 由這裡接，`GitChangesPane` 不必認識簡報面板。
    private func connectBriefKeyViews() {
        guard let loop = changes.keyViewLoop else { return }
        loop.trailingViews = { [weak briefPanel] in briefPanel?.keyViews ?? [] }
        briefPanel.keyViewLoop = loop
    }

    private func updateBriefVisibility() {
        guard isViewLoaded else { return }
        // 還沒排版（寬度 0）時先照使用者的偏好。
        let width = view.bounds.width
        let hasRoom = width == 0 || width >= Self.minimumChangesWidth + TaskBriefPanel.width + 1
        let isHidden = !(isBriefVisible && hasRoom)
        guard briefContainer.isHidden != isHidden else { return }
        // 焦點在面板裡時先交還變更區，否則隱藏後焦點會掉到視窗本身，鍵盤操作要重新點一下才接得上。
        if isHidden, let focused = view.window?.firstResponder as? NSView, focused.isDescendant(of: briefPanel) {
            focus()
        }
        briefContainer.isHidden = isHidden
    }

    func revealChecks() {
        isBriefVisible = true
        view.layoutSubtreeIfNeeded()
        if !briefContainer.isHidden {
            briefPanel.revealChecks()
            return
        }
        // 窄視窗下用同一個檢查介面顯示結果，保留審閱畫面的寬度。
        let panel = TaskBriefPanel(includesTaskDetails: false)
        connectBriefPanel(panel)
        panel.frame.size = NSSize(width: TaskBriefPanel.width, height: 300)
        let controller = NSViewController()
        controller.view = panel
        controller.preferredContentSize = panel.frame.size
        if showPopover(controller, relativeTo: summaryLabel.bounds, of: summaryLabel) {
            checksPopoverPanel = panel
            refreshBrief()
        }
    }

    /// 開始審閱這個任務：重新讀取摘要與變更。
    func load(_ task: TaskModel, from tasks: TaskManager) {
        if self.task?.id != task.id {
            closePopover()
            reviewedPaths = nil
            commentedRows = [:]
        }
        self.task = task
        self.tasks = tasks
        pasteButton.title = "貼到 \(task.agentType.rawValue)"
        pasteButton.toolTip = "把意見貼到任務的 \(task.agentType.rawValue)（⌘↩）"
        refreshBrief()
        reload()
    }

    /// 檢查狀態、附上旗標或驗收條件變了：更新簡報面板與意見數，不重新讀 diff。
    func refreshBrief() {
        guard let id = task?.id, let current = tasks?.task(id) else { return }
        task = current
        let status = checkStatus?(id) ?? checks?.status(of: id) ?? Self.noChecks
        for panel in [briefPanel, checksPopoverPanel].compactMap({ $0 }) {
            panel.update(task: current, status: status, attachesFailure: checks?.attachesFailure(id) ?? false,
                         hasChecks: status.phase != .none)
        }
        updateCommentButtons()
        // 每秒都會呼叫；開著的意見清單只在檢查失敗那一列變了才重排，避免一直重建。
        if commentList?.checkFailureName != attachedFailureName { refreshCommentList() }
    }

    private static let noChecks = TaskCheckStatus(
        phase: .none, isStale: false, modifiedPaths: [], steps: [], startedAt: nil, finishedAt: nil)

    private func connectBriefPanel(_ briefPanel: TaskBriefPanel) {
        briefPanel.onToggleCriterion = { [weak self] index in
            guard let self, let task, let tasks else { return }
            var confirmed = task.confirmedCriteria
            if confirmed.remove(index) == nil { confirmed.insert(index) }
            tasks.setConfirmedCriteria(confirmed, for: task.id)
        }
        briefPanel.onToggleRun = { [weak self] in
            guard let self, let id = task?.id else { return }
            checks?.toggleRun(id)
        }
        briefPanel.onSetAttachesFailure = { [weak self] attaches in
            guard let self, let id = task?.id else { return }
            checks?.setAttachesFailure(attaches, for: id)
        }
        briefPanel.onShowFullOutput = { NSWorkspace.shared.open($0) }
        briefPanel.onEditChecks = { [weak self] in self?.onEditChecks?() }
        briefPanel.logURLForStep = { [weak self] step in
            guard let self, let id = task?.id else { return nil }
            return checks?.logURL(for: id, step: step)
        }
    }

    func cancelRequests() {
        loadRequest?.cancel()
        loadRequest = nil
        closePopover()
        drafts.removeAll()
    }

    /// 進入審閱時焦點交給檔案清單，接著用 Tab 到 diff；Esc 會沿 responder chain 送到審閱畫面。
    /// 「全部」範圍沒有檔案清單，改交給審閱畫面本身，Esc 照樣有效。
    func focus() {
        if !changes.focusFileList() {
            view.window?.makeFirstResponder(view)
        }
    }

    private func reload() {
        guard let task, let tasks else { return }
        loadRequest?.cancel()
        summaryLabel.stringValue = "讀取中…"
        changes.showMessage("讀取中…")
        // spec 5.5 第 3 條：進入審閱與 ⌘R 時重算指紋，內容與檢查結束時不同就標成過期。
        if let checks { Task { await checks.refreshStaleness(of: task.id) } }
        loadRequest = Task { [weak self] in
            do {
                let source = try await tasks.reviewChanges(task.id)
                guard !Task.isCancelled, let self else { return }
                summaryLabel.stringValue = Self.summary(of: source.review, baseBranch: task.baseBranch)
                reviewedPaths = Set(source.changes.map(\.path))
                changes.show(source)
                changes.sizeColumnToFit()
                refreshCommentList()
                await loadCommentedRows(from: source, taskID: task.id)
            } catch {
                guard !Task.isCancelled, let self else { return }
                reviewedPaths = nil
                let message = GitStyle.message(for: error)
                summaryLabel.stringValue = message
                changes.showMessage(message)
            }
        }
    }

    /// 回到審閱時，沒打開的檔案也要能判斷意見位置有沒有變動（spec C3），所以替有意見的檔案讀一次 diff。
    /// 讀不到的檔案略過（維持「沒變動」，不誤報）；中途被取消或換了任務就整批丟掉。
    private func loadCommentedRows(from source: GitChangeSource, taskID: TaskID) async {
        let commentedPaths = Set(comments.comments(for: taskID).map(\.path))
        var loaded: [String: [GitDiffRow]] = [:]
        for change in source.changes where commentedPaths.contains(change.path) {
            guard let diff = try? await source.diff(of: change) else { continue }
            guard !Task.isCancelled, task?.id == taskID else { return }
            loaded[change.path] = GitDiffLayout.unified(diff)
        }
        guard !Task.isCancelled, task?.id == taskID else { return }
        commentedRows = loaded
        changes.reloadCommentMarkers()
        refreshCommentList()
    }

    static func summary(of review: TaskReview, baseBranch: String) -> String {
        let counts = "修改 \(review.changes.count) 個檔案  +\(review.insertions) −\(review.deletions)"
        guard review.baseAheadCount > 0 else { return counts }
        return "\(counts)  ·  \(baseBranch) 已前進 \(review.baseAheadCount) 個 commit"
    }

    @objc private func refresh() { reload() }
    @objc private func pasteFeedback() { onAction?(.pasteFeedback) }

    // MARK: - 意見

    func commentMarker(for row: GitDiffRow, rows: [GitDiffRow], change: GitFileChange) -> GitDiffCommentMarker? {
        guard let task, let comment = comments.comment(for: task.id, path: change.path, covering: row) else { return nil }
        return comment.anchor.matches(rows) ? .current : .stale
    }

    /// 只選一列且那一列已經有意見就編輯那則，否則依選取範圍建新的。
    func requestComment(rows: [GitDiffRow], selection: IndexSet, clickedSide: ReviewCommentAnchor.Side?,
                        change: GitFileChange, anchorView: NSView, anchorRect: NSRect) {
        guard let task else { return }
        let anchor = ReviewCommentAnchor(rows: rows, selection: selection, clickedSide: clickedSide)
        let selectedRows = selection.filter { rows.indices.contains($0) && !rows[$0].isHunkHeader }
        if selectedRows.count == 1, let index = selectedRows.first,
           let existing = existingComment(on: rows[index], anchorSide: clickedSide == nil ? nil : anchor?.side,
                                          taskID: task.id, path: change.path) {
            openEditor(for: existing, isNew: false, relativeTo: anchorRect, of: anchorView)
        } else if let anchor {
            openEditor(for: ReviewComment(change: change, anchor: anchor, body: ""), isNew: true,
                       relativeTo: anchorRect, of: anchorView)
        }
    }

    /// anchorSide：並排時新意見會錨定的那一側，只用這一側找既有意見，點左欄的刪除行才不會打開右欄新增行的意見；
    /// 單欄時為 nil，整列都算。
    private func existingComment(
        on row: GitDiffRow, anchorSide: ReviewCommentAnchor.Side?, taskID: TaskID, path: String
    ) -> ReviewComment? {
        let searchedRow = anchorSide.map { side in
            GitDiffRow(kind: row.kind, old: side == .old ? row.old : nil, new: side == .new ? row.new : nil)
        } ?? row
        return comments.comment(for: taskID, path: path, covering: searchedRow)
    }

    /// 清單每則意見的狀態。`.moved` 要比對 diff，優先用畫面已載入的 diff，沒有再用 `commentedRows`，都沒有（還在讀或讀取失敗）視為 `.current`。
    func commentListEntries() -> [ReviewCommentList.Entry] {
        guard let task else { return [] }
        return comments.comments(for: task.id).map { comment in
            ReviewCommentList.Entry(comment: comment, state: state(of: comment))
        }
    }

    private func state(of comment: ReviewComment) -> ReviewCommentList.State {
        if let reviewedPaths, !reviewedPaths.contains(comment.path) { return .fileGone }
        let rows = changes.displayedRows(forPath: comment.path) ?? commentedRows[comment.path]
        if let rows, !comment.anchor.matches(rows) { return .moved }
        return .current
    }

    /// isNew：還沒存進 `comments` 的新意見；草稿依錨點保存，既有意見依 id 保存。
    private func openEditor(for comment: ReviewComment, isNew: Bool, relativeTo rect: NSRect,
                            of positioningView: NSView) {
        guard let taskID = task?.id else { return }
        let draftKey = DraftKey(
            task: taskID,
            target: isNew
                ? .anchor(path: comment.path, side: comment.anchor.side, lines: comment.anchor.lines)
                : .comment(comment.id))
        let editor = ReviewCommentEditor(
            title: ReviewCommentEditor.title(for: comment), body: drafts[draftKey] ?? comment.body
        ) { [weak self] body in
            guard let self else { return }
            var edited = comment
            edited.body = body
            finishEditing()
            comments.save(edited, for: taskID)
        }
        editor.onCancel = { [weak self] in self?.finishEditing() }
        guard showPopover(editor, relativeTo: rect, of: positioningView) else { return }
        editing = Editing(editor: editor, draftKey: draftKey)
    }

    /// Esc：先關開著的 popover，沒有才離開審閱。popover 不會成為 key window，它收不到 Esc，
    /// Esc 會落到審閱畫面；編輯 popover 視同按「取消」丟掉草稿。
    private func cancelOperation() {
        if editing != nil {
            finishEditing()
        } else if popover != nil {
            closePopover()
        } else {
            onAction?(.resume)
        }
    }

    /// 按「儲存」或「取消」：草稿不再需要，關掉 popover。
    private func finishEditing() {
        if let editing { drafts[editing.draftKey] = nil }
        editing = nil
        closePopover()
    }

    /// 編輯 popover 被其他方式關掉（點外面、換成別的 popover）時留下草稿；內容空白就不留。
    private func keepDraft(of editing: Editing) {
        let text = editing.editor.text
        drafts[editing.draftKey] = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// 附上的檢查失敗（清單最上面那一列）；沒有失敗或沒勾附上時為 nil。
    private var attachedFailureName: String? {
        task.flatMap { checks?.failureFeedback(for: $0.id)?.name }
    }

    @objc private func showCommentList() {
        let list = ReviewCommentList(
            entries: commentListEntries(),
            checkFailureName: attachedFailureName,
            onRemoveCheckFailure: { [weak self] in
                guard let self, let id = task?.id else { return }
                checks?.setAttachesFailure(false, for: id)
            },
            onReveal: { [weak self] comment in
                self?.closePopover()
                self?.changes.reveal(path: comment.path, line: comment.anchor.lines.lowerBound, side: comment.anchor.side)
            },
            onEdit: { [weak self] comment in
                guard let self else { return }
                openEditor(for: comment, isNew: false, relativeTo: commentsButton.bounds, of: commentsButton)
            },
            onDelete: { [weak self] comment in
                guard let self, let task else { return }
                comments.remove(comment.id, for: task.id)
            })
        guard showPopover(list, relativeTo: commentsButton.bounds, of: commentsButton) else { return }
        commentList = list
    }

    private func commentsDidChange() {
        updateCommentButtons()
        changes.reloadCommentMarkers()
        refreshCommentList()
    }

    private func updateCommentButtons() {
        let count = task.map { pendingFeedbackCount?($0.id) ?? comments.comments(for: $0.id).count } ?? 0
        commentsButton.title = "意見 (\(count))"
        commentsButton.isHidden = count == 0
        pasteButton.isEnabled = count > 0
    }

    /// 清單開著時跟著更新；刪到一則都不剩就關掉。
    private func refreshCommentList() {
        guard let commentList else { return }
        let entries = commentListEntries()
        let failureName = attachedFailureName
        if entries.isEmpty, failureName == nil {
            closePopover()
        } else {
            commentList.update(entries: entries, checkFailureName: failureName)
        }
    }

    /// 定位的 View 不在視窗裡時 NSPopover 會丟例外，這時不顯示並回傳 false。
    private func showPopover(_ content: NSViewController, relativeTo rect: NSRect, of positioningView: NSView) -> Bool {
        closePopover()
        guard positioningView.window != nil else { return false }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = content
        popover.delegate = self
        self.popover = popover
        popover.show(relativeTo: rect, of: positioningView, preferredEdge: .maxY)
        return true
    }

    private func closePopover() {
        let popover = popover
        clearPopoverState()
        popover?.close()
    }

    private func clearPopoverState() {
        if let editing { keepDraft(of: editing) }
        popover = nil
        editing = nil
        commentList = nil
        checksPopoverPanel = nil
    }

    /// 點 popover 外面（`.transient`）關閉時也要清掉；先前已經換成別的 popover 時不理會。
    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        clearPopoverState()
    }
}

/// 審閱畫面的根 View：可以取得焦點，Esc（cancelOperation）交給審閱畫面處理。
private final class ReviewRootView: NSView {
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
