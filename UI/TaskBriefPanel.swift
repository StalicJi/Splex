import AppKit

/// 審閱畫面右欄的任務簡報（spec 8.4）：任務描述、驗收條件、檢查結果。
///
/// 沒有標題，三個區段用 Subsection Title；只放內容動作（勾選驗收條件、執行／停止檢查、附上失敗、看完整輸出），
/// 生命週期動作在任務列（Task Actions Live in the Task Bar Rule）。正常狀態不顯示說明行。
@MainActor
final class TaskBriefPanel: NSView {
    static let width: CGFloat = 320
    /// 三個區段標題的 identifier（測試用來找區段）。
    static let sectionTitleIdentifier = NSUserInterfaceItemIdentifier("TaskBriefPanel.sectionTitle")
    private static let maximumOutputHeight: CGFloat = 150
    private static let maximumListedPaths = 5
    private static let contentWidth = width - 2 * Spacing.gutter
    /// 步驟的符號欄寬；展開的內容從名稱那一欄排起。
    private static let symbolWidth: CGFloat = 14
    private static let detailIndent = symbolWidth + Spacing.small

    var onToggleCriterion: ((Int) -> Void)?
    var onToggleRun: (() -> Void)?
    var onSetAttachesFailure: ((Bool) -> Void)?
    var onShowFullOutput: ((URL) -> Void)?
    var onEditChecks: (() -> Void)?
    /// 步驟的完整輸出 log；nil 表示寫不進去或已清除，「完整輸出…」停用。
    var logURLForStep: (Int) -> URL? = { _ in nil }
    /// 執行中步驟的經過時間以這個時間計算；測試換成固定時間。
    var now: () -> Date = Date.init
    /// 審閱畫面把面板接進變更區的 Tab 循環（搜尋欄 → 檔案清單 → diff → 面板）；面板的控制項按 Tab 時先問它。
    weak var keyViewLoop: KeyViewLoop?

    /// 面板裡能用 Tab 走到的控制項（按鈕、勾選框、輸出尾段），依視覺順序：上到下、同一列左到右。
    /// 每次都從目前的子 View 找，重建後自然是新的那一批。
    var keyViews: [NSView] { Self.keyViews(in: stack) }

    private struct Content: Equatable {
        let task: TaskModel
        let status: TaskCheckStatus
        let attachesFailure: Bool
        let hasChecks: Bool
    }

    private let stack = NSStackView()
    private let includesTaskDetails: Bool
    private weak var checkSection: NSView?
    private var content: Content?
    /// 執行中那一步的耗時 label；內容沒變時只原地改它的文字，其他 view 都不動（焦點與 VoiceOver 位置才不會被踢走）。
    private var runningElapsed: (label: NSTextField, index: Int)?
    /// 輸出尾段依步驟與內容沿用；不得不重建時也不換掉，捲動位置與選取才會留著。
    private var outputViews: [OutputKey: NSScrollView] = [:]
    /// 重建期間可沿用的上一批輸出。
    private var reusableOutputs: [OutputKey: NSScrollView] = [:]

    private struct OutputKey: Hashable {
        let index: Int
        let text: String
    }
    /// 使用者收起的失敗步驟；換了任務或換了一次檢查（`startedAt` 不同）就回到預設展開。
    private var collapsedSteps: Set<Int> = []

    init(includesTaskDetails: Bool = true) {
        self.includesTaskDetails = includesTaskDetails
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.section
        stack.edgeInsets = NSEdgeInsets(
            top: Spacing.gutter, left: Spacing.gutter, bottom: Spacing.gutter, right: Spacing.gutter)
        let scroll = VerticalScrollView(content: stack)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TaskBriefPanel 不支援從 Interface Builder 建立")
    }

    func update(task: TaskModel, status: TaskCheckStatus, attachesFailure: Bool, hasChecks: Bool) {
        if content?.task.id != task.id || content?.status.startedAt != status.startedAt { collapsedSteps = [] }
        let next = Content(task: task, status: status, attachesFailure: attachesFailure, hasChecks: hasChecks)
        // 每秒都會呼叫；內容沒變時只更新經過時間，不重建。
        guard next != content else { return refreshElapsed() }
        content = next
        rebuild()
    }

    func revealChecks() {
        layoutSubtreeIfNeeded()
        guard let section = checkSection else { return }
        let height = min(bounds.height, section.bounds.height)
        let top = section.isFlipped ? section.bounds.minY : section.bounds.maxY - height
        section.scrollToVisible(NSRect(x: 0, y: top, width: section.bounds.width, height: height))
    }

    private func refreshElapsed() {
        guard let runningElapsed, let status = content?.status, status.steps.indices.contains(runningElapsed.index)
        else { return }
        let index = runningElapsed.index
        runningElapsed.label.stringValue = elapsedText(
            of: status.steps[index], state: Self.displayedState(of: status.steps[index], in: status), at: index,
            status: status) ?? ""
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        // 符號顏色依這個 view 的外觀取（Legible Text Rule）。
        rebuild()
    }

    // MARK: - 區段

    /// 結構變了（步驟、展開、勾選、按鈕標題）才重建；重建前記下焦點的語意位置，重建後還原。
    private func rebuild() {
        let focus = focusedKey()
        reusableOutputs = outputViews
        outputViews = [:]
        runningElapsed = nil
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buildSections()
        reusableOutputs = [:]
        if let focus { restoreFocus(focus) }
    }

    private func buildSections() {
        guard let content else { return }
        let task = content.task
        if includesTaskDetails {
            addSection("任務描述", accessories: [], rows: [Self.wrappingLabel(task.prompt, width: Self.contentWidth)])
            if !task.acceptanceCriteria.isEmpty {
                let count = "\(task.confirmedCriteria.count)/\(task.acceptanceCriteria.count)"
                addSection("驗收條件", accessories: [Typography.dataLabel(count)], rows: criterionRows(of: task))
            }
        }
        guard content.hasChecks else {
            let edit = Self.button("編輯檢查…", focusKey: "editChecks") { [weak self] in self?.onEditChecks?() }
            checkSection = addSection("檢查", accessories: [edit], rows: [])
            return
        }
        let status = content.status
        var accessories: [NSView] = []
        if let summary = Self.summaryText(of: status) { accessories.append(Self.secondaryLabel(summary)) }
        let runTitle = Self.isInProgress(status.phase) ? "停止檢查" : "執行檢查"
        accessories.append(Self.button(runTitle, focusKey: "run") { [weak self] in self?.onToggleRun?() })
        checkSection = addSection("檢查", accessories: accessories, rows: checkRows(content))
    }

    @discardableResult
    private func addSection(_ title: String, accessories: [NSView], rows: [NSView]) -> NSStackView {
        let titleLabel = Typography.subsectionTitle(title)
        titleLabel.identifier = Self.sectionTitleIdentifier
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = NSStackView(views: [titleLabel, spacer] + accessories)
        header.spacing = Spacing.small
        let section = NSStackView(views: [header] + rows)
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = Spacing.small
        stack.addArrangedSubview(section)
        for view in [section, header] {
            view.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        }
        return section
    }

    private func criterionRows(of task: TaskModel) -> [NSView] {
        task.acceptanceCriteria.enumerated().map { index, criterion in
            let toggle: () -> Void = { [weak self] in self?.onToggleCriterion?(index) }
            let checkbox = Self.checkbox("", isOn: task.confirmedCriteria.contains(index)) { _ in toggle() }
            checkbox.setAccessibilityLabel(criterion)
            checkbox.identifier = Self.focusIdentifier("criterion-\(index)")
            let label = Self.wrappingLabel(criterion, width: Self.contentWidth - Self.detailIndent)
            // 點文字也算勾選，跟有標題的勾選框一樣好按；文字不能選取（否則點擊變成選字），
            // 也不單獨朗讀（勾選框的 label 已經是同一段文字）。
            label.isSelectable = false
            label.setAccessibilityElement(false)
            label.addGestureRecognizer(ClickRecognizer(handler: toggle))
            let row = NSStackView(views: [checkbox, label])
            row.alignment = .firstBaseline
            row.spacing = Spacing.tight
            return row
        }
    }

    // MARK: - 檢查

    private func checkRows(_ content: Content) -> [NSView] {
        let status = content.status
        var rows: [NSView] = []
        if case let .couldNotStart(reason) = status.phase {
            rows.append(Self.wrappingLabel("無法開始：\(reason)", width: Self.contentWidth, color: .secondaryLabelColor))
        }
        for (index, step) in status.steps.enumerated() {
            let isExpandable = Self.isFailure(step.state)
            let isExpanded = isExpandable && !collapsedSteps.contains(index)
            rows.append(stepRow(step, at: index, status: status, isExpandable: isExpandable, isExpanded: isExpanded))
            if isExpanded {
                let attaches: Bool? = status.phase == .failed(step: index) ? content.attachesFailure : nil
                rows.append(details(of: step, at: index, agentName: content.task.agentType.rawValue, attaches: attaches))
            }
        }
        if !status.modifiedPaths.isEmpty { rows += modifiedPathRows(status.modifiedPaths) }
        return rows
    }

    private func stepRow(
        _ step: TaskCheckStep, at index: Int, status: TaskCheckStatus, isExpandable: Bool, isExpanded: Bool
    ) -> NSView {
        let state = Self.displayedState(of: step, in: status)
        let symbol = NSImageView()
        if let category = Self.category(of: state) {
            symbol.image = TaskCheckSummary.symbolImage(for: category)
            symbol.contentTintColor = TaskCheckSummary.color(for: category, isStale: status.isStale, in: effectiveAppearance)
        }
        symbol.widthAnchor.constraint(equalToConstant: Self.symbolWidth).isActive = true
        // 使用者停止時，被打斷的步驟記回 pending，之後的步驟也是 pending；第一個 pending 就是被停止的那一步。
        let isStopped = status.incompleteReason == .stopped && index == Self.firstPendingIndex(in: status)
        let name = NSTextField(labelWithString: step.name)
        name.font = Typography.text
        // 灰用 secondary：tertiary 對比只有約 1.9:1，不符合 Legible Text Rule。
        name.textColor = state == .pending && !isStopped ? .secondaryLabelColor : .labelColor
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        var views: [NSView] = [symbol, name, spacer]
        if isStopped {
            views.append(Self.secondaryLabel("已停止"))
        } else if step.state == .skipped {
            views.append(Self.secondaryLabel("略過"))
        } else if let time = elapsedText(of: step, state: state, at: index, status: status) {
            let label = Typography.dataLabel(time)
            if state == .running { runningElapsed = (label, index) }
            views.append(label)
        }
        if isExpandable {
            let disclosure = ActionButton(title: "", handler: {})
            disclosure.bezelStyle = .disclosure
            disclosure.setButtonType(.pushOnPushOff)
            disclosure.state = isExpanded ? .on : .off
            disclosure.setAccessibilityLabel("\(step.name) 的輸出")
            disclosure.identifier = Self.focusIdentifier("disclosure-\(index)")
            disclosure.handler = { [weak self] in self?.toggleExpanded(index) }
            views.append(disclosure)
        }
        let row = NSStackView(views: views)
        row.spacing = Spacing.small
        row.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        return row
    }

    /// 展開的內容：指令、結束碼、127 提示、輸出尾段、附上勾選框（只有決定結果的那一步）、「完整輸出…」。
    private func details(of step: TaskCheckStep, at index: Int, agentName: String, attaches: Bool?) -> NSView {
        let width = Self.contentWidth - Self.detailIndent
        let command = Self.wrappingLabel(step.command, width: width, font: Typography.data)
        command.isSelectable = true
        var views: [NSView] = [command, Self.secondaryLabel(Self.exitDescription(of: step))]
        if step.state == .failed(exitCode: 127) {
            views.append(Self.wrappingLabel("找不到指令，請確認 PATH 或檢查設定", width: width))
        }
        if !step.outputTail.isEmpty { views.append(outputView(step.outputTail, at: index, width: width)) }
        if let attaches {
            let attach = Self.checkbox("貼到 \(agentName) 時附上這段", isOn: attaches) { [weak self] isOn in
                self?.onSetAttachesFailure?(isOn)
            }
            attach.identifier = Self.focusIdentifier("attach")
            views.append(attach)
        }
        let logURL = logURLForStep(index)
        let fullOutput = Self.button("完整輸出…", focusKey: "fullOutput-\(index)") { [weak self] in
            if let logURL { self?.onShowFullOutput?(logURL) }
        }
        fullOutput.isEnabled = logURL != nil
        fullOutput.toolTip = logURL == nil ? "沒有這一步的完整輸出（log 寫不進去或已清除）" : "用預設的 App 打開 log"
        views.append(fullOutput)
        let details = NSStackView(views: views)
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = Spacing.tight
        details.edgeInsets = NSEdgeInsets(top: 0, left: Self.detailIndent, bottom: 0, right: 0)
        return details
    }

    private func modifiedPathRows(_ paths: [String]) -> [NSView] {
        var rows: [NSView] = paths.prefix(Self.maximumListedPaths).map { path in
            let label = Typography.dataLabel(path, color: .labelColor)
            label.widthAnchor.constraint(lessThanOrEqualToConstant: Self.contentWidth).isActive = true
            return label
        }
        if paths.count > Self.maximumListedPaths {
            rows.append(Self.secondaryLabel("等 \(paths.count - Self.maximumListedPaths) 個"))
        }
        rows.append(Self.wrappingLabel(
            "合併時會一起帶入；不需要的話加進 .gitignore", width: Self.contentWidth, color: .secondaryLabelColor))
        return rows
    }

    private func toggleExpanded(_ index: Int) {
        if collapsedSteps.contains(index) { collapsedSteps.remove(index) } else { collapsedSteps.insert(index) }
        rebuild()
    }

    /// 結束的步驟寫耗時；執行中的步驟寫經過時間（從前面步驟的耗時推回這一步的開始時間）。
    private func elapsedText(
        of step: TaskCheckStep, state: TaskCheckStep.StepState, at index: Int, status: TaskCheckStatus
    ) -> String? {
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        if state == .running, let startedAt = status.startedAt {
            let before = status.steps.prefix(index).compactMap(\.duration).reduce(0, +)
            return AgentPaneSummary.elapsed(from: startedAt.addingTimeInterval(before), to: now())
        }
        guard state != .pending, let duration = step.duration else { return nil }
        return AgentPaneSummary.elapsed(from: origin, to: origin.addingTimeInterval(duration))
    }

    // MARK: - 焦點

    private static let focusPrefix = "TaskBriefPanel.focus."

    private static func focusIdentifier(_ key: String) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier(focusPrefix + key)
    }

    /// 目前焦點所在控制項的語意位置（例如 criterion-0、attach、run）；焦點不在面板裡時為 nil。
    private func focusedKey() -> NSUserInterfaceItemIdentifier? {
        var view = window?.firstResponder as? NSView
        while let current = view, current !== self {
            if let identifier = current.identifier, identifier.rawValue.hasPrefix(Self.focusPrefix) { return identifier }
            view = current.superview
        }
        return nil
    }

    private func restoreFocus(_ key: NSUserInterfaceItemIdentifier) {
        guard let window, let target = Self.descendant(identifiedBy: key, in: self) else { return }
        window.makeFirstResponder((target as? NSScrollView)?.documentView ?? target)
    }

    /// stack 的子 View 依排列順序存放，深度優先走一遍就是視覺順序。
    /// 前提是面板只用 `NSStackView(views:)`／`addArrangedSubview` 依序建立；改用其他方式插入子 View 時要重新確認順序。
    private static func keyViews(in root: NSView) -> [NSView] {
        root.subviews.flatMap { subview -> [NSView] in
            subview is BriefKeyView ? [subview] : keyViews(in: subview)
        }
    }

    private static func descendant(identifiedBy key: NSUserInterfaceItemIdentifier, in root: NSView) -> NSView? {
        for subview in root.subviews {
            if subview.identifier == key { return subview }
            if let found = descendant(identifiedBy: key, in: subview) { return found }
        }
        return nil
    }

    // MARK: - 文字

    /// 檢查區右側的摘要：`k/N 通過`、`檢查中`，過期時加 `（過期）`。
    private static func summaryText(of status: TaskCheckStatus) -> String? {
        let text: String
        switch status.phase {
        case .none, .neverRun: return nil
        case .queued: text = "檢查排隊"
        case .running: text = "檢查中"
        case .couldNotStart: text = "檢查無法開始"
        case .passed, .failed, .incomplete:
            text = "\(status.steps.filter { $0.state == .passed }.count)/\(status.steps.count) 通過"
        }
        return status.isStale ? "\(text)（過期）" : text
    }

    /// 被訊號結束時記為 128＋訊號編號（`TaskCheckStep.StepState`），這裡換回訊號名稱。
    private static func exitDescription(of step: TaskCheckStep) -> String {
        switch step.state {
        case .timedOut:
            // 紀錄沒有當時的逾時設定；逾時的耗時約等於設定值，換回分鐘（Ruling 15）。
            return "逾時（\(max(1, Int(((step.duration ?? 0) / 60).rounded()))) 分鐘）"
        case let .failed(exitCode):
            guard exitCode > 128, let signal = signalNames[exitCode - 128] else { return "結束碼 \(exitCode)" }
            return "被 \(signal) 結束（結束碼 \(exitCode)）"
        case .pending, .running, .passed, .skipped:
            return ""
        }
    }

    private static let signalNames: [Int32: String] = [
        1: "SIGHUP", 2: "SIGINT", 3: "SIGQUIT", 6: "SIGABRT", 9: "SIGKILL", 10: "SIGBUS", 11: "SIGSEGV",
        13: "SIGPIPE", 14: "SIGALRM", 15: "SIGTERM",
    ]

    /// 只有 phase 是執行中時，`.running` 的步驟才真的在跑；App 當掉留下的紀錄（phase 為 `.incomplete`）比照 pending。
    private static func displayedState(of step: TaskCheckStep, in status: TaskCheckStatus) -> TaskCheckStep.StepState {
        guard step.state == .running else { return step.state }
        if case .running = status.phase { return .running }
        return .pending
    }

    private static func firstPendingIndex(in status: TaskCheckStatus) -> Int? {
        status.steps.indices.first { displayedState(of: status.steps[$0], in: status) == .pending }
    }

    private static func isInProgress(_ phase: TaskCheckStatus.Phase) -> Bool {
        switch phase {
        case .queued, .running: true
        default: false
        }
    }

    private static func isFailure(_ state: TaskCheckStep.StepState) -> Bool {
        switch state {
        case .failed, .timedOut: true
        default: false
        }
    }

    private static func category(of state: TaskCheckStep.StepState) -> TaskCheckSummary.Category? {
        switch state {
        case .passed: .passed
        case .failed, .timedOut: .failed
        case .running: .running
        case .pending, .skipped: nil
        }
    }

    // MARK: - 元件

    private static func secondaryLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = Typography.text
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func wrappingLabel(
        _ text: String, width: CGFloat, font: NSFont = Typography.text, color: NSColor = .labelColor
    ) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.preferredMaxLayoutWidth = width
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        return label
    }

    private static func button(_ title: String, focusKey: String, handler: @escaping () -> Void) -> ActionButton {
        let button = ActionButton(title: title, handler: handler)
        button.identifier = focusIdentifier(focusKey)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = Typography.text
        button.setAccessibilityLabel(title)
        return button
    }

    private static func checkbox(_ title: String, isOn: Bool, handler: @escaping (Bool) -> Void) -> ActionButton {
        let checkbox = ActionButton(title: title, handler: {})
        checkbox.setButtonType(.switch)
        checkbox.font = Typography.text
        checkbox.state = isOn ? .on : .off
        checkbox.handler = { [weak checkbox] in handler(checkbox?.state == .on) }
        return checkbox
    }

    /// 輸出尾段：Data 字型、可捲動，高度跟著內容、最高 150pt。同一步、同樣內容沿用上一次的 view。
    private func outputView(_ text: String, at index: Int, width: CGFloat) -> NSView {
        let key = OutputKey(index: index, text: text)
        let scroll = reusableOutputs[key] ?? Self.makeOutputView(text, width: width)
        scroll.identifier = Self.focusIdentifier("output-\(index)")
        outputViews[key] = scroll
        return scroll
    }

    private static func makeOutputView(_ text: String, width: CGFloat) -> NSScrollView {
        let scroll = OutputTextView.scrollableTextView()
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let textView = scroll.documentView as? NSTextView
        textView?.isEditable = false
        textView?.isSelectable = true
        textView?.drawsBackground = false
        textView?.font = Typography.data
        textView?.textContainerInset = .zero
        textView?.string = text
        textView?.setAccessibilityLabel("輸出最後幾行")
        let padding = (textView?.textContainer?.lineFragmentPadding ?? 0) * 2
        let fitted = (text as NSString).boundingRect(
            with: NSSize(width: width - padding, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: Typography.data]).height
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: width),
            scroll.heightAnchor.constraint(equalToConstant: min(maximumOutputHeight, ceil(fitted) + 2)),
        ])
        return scroll
    }
}

/// 面板裡能用 Tab 走到的 View：按 Tab／⇧Tab 時先問面板接上的 `KeyViewLoop`，沒接上時照 AppKit 的順序。
@MainActor
private protocol BriefKeyView: NSView {}

extension BriefKeyView {
    var briefKeyViewLoop: KeyViewLoop? {
        var view = superview
        while let current = view {
            if let panel = current as? TaskBriefPanel { return panel.keyViewLoop }
            view = current.superview
        }
        return nil
    }
}

/// 點了就呼叫 handler 的按鈕；面板每次重建，用閉包比用 tag 對回步驟簡單。
@MainActor
private final class ActionButton: NSButton, BriefKeyView {
    var handler: () -> Void

    override var nextValidKeyView: NSView? {
        briefKeyViewLoop?.next(after: self) ?? super.nextValidKeyView
    }

    override var previousValidKeyView: NSView? {
        briefKeyViewLoop?.previous(before: self) ?? super.previousValidKeyView
    }

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        target = self
        action = #selector(runHandler)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ActionButton 不支援從 Interface Builder 建立")
    }

    @objc private func runHandler() { handler() }
}

/// 輸出尾段的文字：可選取、可用 Tab 走到。
@MainActor
private final class OutputTextView: NSTextView, BriefKeyView {
    override var nextValidKeyView: NSView? {
        briefKeyViewLoop?.next(after: self) ?? super.nextValidKeyView
    }

    override var previousValidKeyView: NSView? {
        briefKeyViewLoop?.previous(before: self) ?? super.previousValidKeyView
    }
}

@MainActor
private final class ClickRecognizer: NSClickGestureRecognizer {
    private let handler: () -> Void

    init(handler: @escaping () -> Void) {
        self.handler = handler
        super.init(target: nil, action: nil)
        target = self
        action = #selector(click)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ClickRecognizer 不支援從 Interface Builder 建立")
    }

    @objc private func click() { handler() }
}
