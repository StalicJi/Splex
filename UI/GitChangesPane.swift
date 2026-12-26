import AppKit

/// 「變更」分頁，有兩種顯示範圍：
/// - 逐檔：左邊是搜尋框與變更檔案的資料夾樹，右邊是工具列（路徑、上一個／下一個修改）與 diff 檢視器。
/// - 全部：所有變更檔案排成一條可以展開 diff 的長清單（`GitExpandedChangesList`）。
///
/// 範圍（「逐檔／全部」文字切換）與並排／單欄（圖示按鈕）放在 `accessoryView`，由外層放到分頁列或卡片標題列右側；
/// 範圍記在 UserDefaults。不用系統的分段控制，跟 Splex 的 Tab 一樣用文字與粗體底線表示選取。
@MainActor
final class GitChangesPane: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    /// 並排檢視的圖示；窗格分割用另一個圖示（`PaneHeaderView.splitSymbolName`），避免同一個符號代表兩件事。
    static let sideBySideSymbolName = "rectangle.split.2x1"

    enum Scope: String {
        case singleFile, all
    }

    let view = NSView()
    /// 範圍與並排／單欄的切換控制項。
    let accessoryView = NSStackView()
    private(set) var scope: Scope = Scope(rawValue: UserDefaults.standard.string(forKey: GitChangesPane.scopeDefaultsKey) ?? "")
        ?? .singleFile

    /// NSOutlineView 用物件身分記住展開狀態，Swift struct 每次都會被包成新物件，所以轉成 class 節點。
    private final class TreeItem {
        let node: GitChangeTreeNode
        let children: [TreeItem]

        init(_ node: GitChangeTreeNode) {
            self.node = node
            children = node.children.map(TreeItem.init)
        }
    }

    private static let scopeDefaultsKey = "SplexGitChangesScope"

    private let singleFileView = NSView()
    private let expandedList = GitExpandedChangesList()
    /// 「全部」清單只在顯示時才依目前的 commit 重建；大型 commit 有幾百個檔案，隱藏時不必建。
    private var expandedListNeedsReload = true
    private lazy var singleFileButton = scopeButton("逐檔", scope: .singleFile, toolTip: "一次看一個檔案")
    private lazy var allButton = scopeButton("全部", scope: .all, toolTip: "所有檔案排成一條清單")
    private lazy var sideBySideButton = GitPaneCard.iconButton(
        Self.sideBySideSymbolName, label: "左右並排", shortcut: nil, target: self, action: #selector(showSideBySide))
    private lazy var unifiedButton = GitPaneCard.iconButton(
        "rectangle", label: "單欄", shortcut: nil, target: self, action: #selector(showUnified))
    private let searchField = KeyViewLoopSearchField()
    private let outline = KeyViewLoopOutlineView()
    private let diffView = GitDiffView()
    /// 逐檔範圍不用滑鼠也能審閱：Tab／⇧Tab 在搜尋檔案 → 檔案清單 → diff 之間循環。
    /// 外層可以用 `trailingViews` 把自己的控制項接在 diff 後面（審閱畫面的簡報面板）。
    private(set) var keyViewLoop: KeyViewLoop?
    private let pathLabel = Typography.dataLabel()
    private let diffRequest = LatestRequest()
    private var source: GitChangeSource?
    private var items: [TreeItem] = []
    private var selectedChange: GitFileChange?
    /// 逐檔 diff 目前顯示的是哪個檔案（已載入完成）；讀取中或說明文字時為 nil。
    private var loadedChange: GitFileChange?
    /// `reveal` 時 diff 還沒載入完，記下要捲到的行，載入後才捲。
    private var pendingReveal: PendingReveal?

    private struct PendingReveal {
        let change: GitFileChange
        let line: Int
        let side: ReviewCommentAnchor.Side
    }

    /// 逐檔或「全部」清單裡某個檔案的 diff 載入完成。
    var onDiffLoad: (() -> Void)?

    /// 傳給逐檔與「全部」清單裡的每個 diff 檢視器；Git 歷史不設定。
    weak var commenting: GitDiffCommenting? {
        didSet {
            diffView.commenting = commenting
            expandedList.commenting = commenting
        }
    }

    override init() {
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        // 欄位在 scroll view 還沒有大小時建立，給初始寬度並只調整最後一欄，否則會停在十幾點寬。
        column.width = 260
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.headerView = nil
        outline.rowHeight = GitStyle.rowHeight
        outline.indentationPerLevel = 14
        if #available(macOS 11.0, *) { outline.style = .fullWidth }
        outline.dataSource = self
        outline.delegate = self
        outline.backgroundColor = MainWindowSurface.textPanel
        outline.setAccessibilityLabel("變更檔案")
        let outlineScroll = NSScrollView()
        outlineScroll.documentView = outline
        outlineScroll.backgroundColor = MainWindowSurface.textPanel
        outlineScroll.hasVerticalScroller = true
        outlineScroll.borderType = .noBorder
        outlineScroll.drawsBackground = false

        searchField.placeholderString = "搜尋檔案"
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.controlSize = .small

        let files = NSView()
        for subview in [searchField, outlineScroll] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            files.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: files.topAnchor, constant: Spacing.tight + 2),
            searchField.leadingAnchor.constraint(equalTo: files.leadingAnchor, constant: Spacing.small),
            searchField.trailingAnchor.constraint(equalTo: files.trailingAnchor, constant: -Spacing.small),
            outlineScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.tight + 2),
            outlineScroll.leadingAnchor.constraint(equalTo: files.leadingAnchor),
            outlineScroll.trailingAnchor.constraint(equalTo: files.trailingAnchor),
            outlineScroll.bottomAnchor.constraint(equalTo: files.bottomAnchor),
        ])

        layoutSideBySide(in: singleFileView, leading: files, trailing: makeDiffArea(), leadingWidth: 250)
        // 兩種範圍都貼滿窗格，切換時只改 isHidden。
        for subview in [singleFileView, expandedList.view] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
            NSLayoutConstraint.activate([
                subview.topAnchor.constraint(equalTo: view.topAnchor),
                subview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                subview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                subview.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }
        expandedList.onOpenChange = { [weak self] change in
            self?.setScope(.singleFile)
            self?.select(change)
        }
        expandedList.onDiffLoad = { [weak self] in self?.onDiffLoad?() }

        for view in [singleFileButton, allButton, GitInlineSeparator(), sideBySideButton, unifiedButton] as [NSView] {
            accessoryView.addArrangedSubview(view)
        }
        accessoryView.spacing = Spacing.gutter
        accessoryView.setCustomSpacing(Spacing.tight, after: sideBySideButton)
        accessoryView.setAccessibilityElement(true)
        accessoryView.setAccessibilityRole(.group)
        accessoryView.setAccessibilityLabel("顯示範圍")
        // 審閱區很窄時裁掉控制項，不要把整個視窗撐大。
        accessoryView.setClippingResistancePriority(.defaultLow, for: .horizontal)
        let loop = KeyViewLoop(members: { [weak self] in self?.keyViewMembers ?? [] })
        searchField.keyViewLoop = loop
        outline.keyViewLoop = loop
        diffView.keyViewLoopMember.keyViewLoop = loop
        expandedList.keyViewLoop = loop
        keyViewLoop = loop
        applyScope()
    }

    /// Tab 循環的成員：逐檔範圍是搜尋欄、檔案清單、diff；「全部」範圍沒有前兩者，是各檔案區段展開中的 diff。
    private var keyViewMembers: [any KeyViewLoopMember] {
        scope == .singleFile ? [searchField, outline, diffView.keyViewLoopMember] : expandedList.keyViewMembers
    }

    /// 焦點交給檔案清單；「全部」範圍沒有檔案清單、或還不在視窗裡時回傳 false。
    @discardableResult
    func focusFileList() -> Bool {
        guard scope == .singleFile, let window = view.window else { return false }
        return window.makeFirstResponder(outline)
    }

    /// 切換逐檔／全部；切到全部時展開前幾個檔案的 diff。
    func setScope(_ scope: Scope) {
        guard scope != self.scope else { return }
        self.scope = scope
        UserDefaults.standard.set(scope.rawValue, forKey: Self.scopeDefaultsKey)
        applyScope()
    }

    private func applyScope() {
        GitPaneCard.setTextButtonTitle(singleFileButton, "逐檔", isSelected: scope == .singleFile)
        GitPaneCard.setTextButtonTitle(allButton, "全部", isSelected: scope == .all)
        singleFileButton.setAccessibilityValue(scope == .singleFile)
        allButton.setAccessibilityValue(scope == .all)
        singleFileView.isHidden = scope != .singleFile
        expandedList.view.isHidden = scope != .all
        if scope == .all {
            reloadExpandedListIfNeeded()
        } else if view.window != nil {
            sizeColumnToFit()
        }
    }

    private func reloadExpandedListIfNeeded() {
        guard expandedListNeedsReload else { return }
        expandedListNeedsReload = false
        if let source {
            expandedList.show(source)
            expandedList.expandAll()
        } else {
            expandedList.showMessage("")
        }
    }

    /// 範圍的文字按鈕；identifier 是 `changesScope.<範圍>`，測試用它找按鈕。
    private func scopeButton(_ title: String, scope: Scope, toolTip: String) -> NSButton {
        let button = GitPaneCard.textButton(title, target: self, action: #selector(scopeButtonPressed(_:)))
        button.identifier = NSUserInterfaceItemIdentifier("changesScope.\(scope.rawValue)")
        button.toolTip = toolTip
        return button
    }

    @objc private func scopeButtonPressed(_ sender: NSButton) {
        setScope(sender === allButton ? .all : .singleFile)
    }

    func show(_ source: GitChangeSource?) {
        self.source = source
        diffRequest.cancel()
        selectedChange = nil
        loadedChange = nil
        pendingReveal = nil
        expandedListNeedsReload = true
        if scope == .all { reloadExpandedListIfNeeded() }
        reloadTree()
        if let first = firstFile(in: items)?.node.change {
            select(first)
        } else {
            pathLabel.stringValue = ""
            diffView.showMessage(source?.emptyMessage ?? "")
        }
    }

    /// 分頁隱藏時 outline 寬度是 0，欄寬要在顯示後才能算對。
    func sizeColumnToFit() {
        view.layoutSubtreeIfNeeded()
        outline.sizeLastColumnToFit()
    }

    func showMessage(_ message: String) {
        source = nil
        diffRequest.cancel()
        loadedChange = nil
        pendingReveal = nil
        reloadTree()
        pathLabel.stringValue = ""
        diffView.showMessage(message)
        expandedListNeedsReload = false
        expandedList.showMessage(message)
    }

    /// 選取檔案並顯示它的 diff；搜尋把它過濾掉時先清除搜尋。
    func select(_ change: GitFileChange) {
        if item(for: change, in: items) == nil, !searchField.stringValue.isEmpty {
            searchField.stringValue = ""
            reloadTree()
        }
        guard let item = item(for: change, in: items) else { return }
        let row = outline.row(forItem: item)
        if row >= 0 {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
        loadDiff(for: change)
    }

    private func loadDiff(for change: GitFileChange) {
        guard let source, change != selectedChange else { return }
        selectedChange = change
        loadedChange = nil
        pathLabel.stringValue = change.oldPath.map { "\($0) → \(change.path)" } ?? change.path
        pathLabel.toolTip = pathLabel.stringValue
        diffView.showMessage("讀取中…")
        diffView.commentChange = change
        diffRequest.start({ try await source.diff(of: change) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let diff):
                self.diffView.show(diff, path: change.path)
                self.loadedChange = change
                self.applyPendingReveal()
            case .failure(let error):
                self.diffView.showMessage(GitStyle.message(for: error))
            }
            self.onDiffLoad?()
        }
    }

    // MARK: - 意見

    func reloadCommentMarkers() {
        diffView.reloadCommentMarkers()
        expandedList.reloadCommentMarkers()
    }

    /// 逐檔或「全部」清單已經載入 `path` 的 diff 時回傳它目前的列，否則 nil（審閱畫面判斷意見位置是否變動）。
    /// 不為了判斷而另外讀 diff。
    func displayedRows(forPath path: String) -> [GitDiffRow]? {
        if loadedChange?.path == path { return diffView.rows }
        // 「全部」清單只在顯示時才依目前的變更重建；還沒重建時裡面是上一次的 diff，不能拿來判斷。
        guard !expandedListNeedsReload else { return nil }
        return expandedList.loadedRows(forPath: path)
    }

    /// 切到逐檔、選取該檔案，diff 載入後捲到那一行。路徑不在目前的變更裡時什麼都不做。
    func reveal(path: String, line: Int, side: ReviewCommentAnchor.Side) {
        guard let change = source?.changes.first(where: { $0.path == path }) else { return }
        setScope(.singleFile)
        pendingReveal = PendingReveal(change: change, line: line, side: side)
        select(change)
        applyPendingReveal()
    }

    private func applyPendingReveal() {
        guard let pendingReveal, pendingReveal.change == loadedChange else { return }
        self.pendingReveal = nil
        diffView.scrollToLine(pendingReveal.line, side: pendingReveal.side)
    }

    // MARK: - 資料夾樹與搜尋

    private func reloadTree() {
        items = GitChangeTree.build(source?.changes ?? [], filter: searchField.stringValue).map(TreeItem.init)
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
        if let selectedChange, let item = item(for: selectedChange, in: items) {
            let row = outline.row(forItem: item)
            if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        }
    }

    @objc private func searchChanged() {
        reloadTree()
    }

    private func item(for change: GitFileChange, in items: [TreeItem]) -> TreeItem? {
        for item in items {
            if item.node.change == change { return item }
            if let found = self.item(for: change, in: item.children) { return found }
        }
        return nil
    }

    private func firstFile(in items: [TreeItem]) -> TreeItem? {
        for item in items {
            if !item.node.isFolder { return item }
            if let found = firstFile(in: item.children) { return found }
        }
        return nil
    }

    // MARK: - 工具列

    /// 路徑在左，上一個／下一個修改在右，下面是 diff 檢視器。並排／單欄切換放在 `accessoryView`。
    private func makeDiffArea() -> NSView {
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.textColor = .labelColor
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let previous = toolbarButton("chevron.up", "上一個修改（⌥⌘↑）", #selector(previousChange), NSUpArrowFunctionKey)
        let next = toolbarButton("chevron.down", "下一個修改（⌥⌘↓）", #selector(nextChange), NSDownArrowFunctionKey)

        applyModeButtons(diffView.mode)
        diffView.onModeChange = { [weak self] mode in self?.applyModeButtons(mode) }

        let bar = NSStackView(views: [pathLabel, NSView(), previous, next])
        bar.spacing = Spacing.small
        bar.edgeInsets = NSEdgeInsets(top: Spacing.tight, left: Spacing.gutter, bottom: Spacing.tight, right: Spacing.gutter)
        bar.setHuggingPriority(.defaultLow, for: .horizontal)
        let separator = NSBox()
        separator.boxType = .separator
        separator.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let area = NSView()
        for subview in [bar, separator, diffView] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            area.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: area.topAnchor),
            bar.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 30),
            separator.topAnchor.constraint(equalTo: bar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            diffView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            diffView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            diffView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            diffView.bottomAnchor.constraint(equalTo: area.bottomAnchor),
        ])
        return area
    }

    private func toolbarButton(_ symbol: String, _ toolTip: String, _ action: Selector, _ arrowKey: Int) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)!, target: self, action: action)
        button.isBordered = false
        button.toolTip = toolTip
        button.keyEquivalent = String(Character(UnicodeScalar(arrowKey)!))
        button.keyEquivalentModifierMask = [.command, .option]
        return button
    }

    @objc private func previousChange() {
        diffView.goToPreviousChange()
    }

    @objc private func nextChange() {
        diffView.goToNextChange()
    }

    @objc private func showSideBySide() {
        setDiffMode(.sideBySide)
    }

    @objc private func showUnified() {
        setDiffMode(.unified)
    }

    private func setDiffMode(_ mode: GitDiffView.Mode) {
        diffView.mode = mode
        expandedList.setDiffMode(mode)
        applyModeButtons(mode)
    }

    /// 選取中的模式用主要文字色，另一個用次要色。
    private func applyModeButtons(_ mode: GitDiffView.Mode) {
        sideBySideButton.contentTintColor = mode == .sideBySide ? .labelColor : .tertiaryLabelColor
        unifiedButton.contentTintColor = mode == .unified ? .labelColor : .tertiaryLabelColor
        sideBySideButton.setAccessibilityValue(mode == .sideBySide)
        unifiedButton.setAccessibilityValue(mode == .unified)
    }

    // MARK: - NSOutlineViewDataSource / NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? TreeItem)?.children.count ?? items.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? TreeItem)?.children[index] ?? items[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? TreeItem)?.node.isFolder ?? false
    }

    /// 資料夾：灰色等寬的「名稱/」；檔案：狀態字母＋等寬檔名（太長從中間截斷）。不放檔案類型圖示。
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = (item as? TreeItem)?.node else { return nil }
        var views: [NSView] = []
        if let change = node.change { views.append(GitStatusBadge(change.status)) }
        let name = NSTextField(labelWithString: node.isFolder ? "\(node.name)/" : node.name)
        name.font = Typography.data
        name.textColor = node.isFolder ? .secondaryLabelColor : .labelColor
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        views.append(name)
        let stack = NSStackView(views: views)
        stack.spacing = Spacing.tight + 1
        let cell = NSTableCellView()
        cell.textField = name
        cell.toolTip = node.change.flatMap { change in change.oldPath.map { "\($0) → \(change.path)" } } ?? node.path
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard let change = (outline.item(atRow: outline.selectedRow) as? TreeItem)?.node.change else { return }
        loadDiff(for: change)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !((item as? TreeItem)?.node.isFolder ?? true)
    }
}

// MARK: - Tab 循環的成員

private final class KeyViewLoopSearchField: NSSearchField, KeyViewLoopMember {
    weak var keyViewLoop: KeyViewLoop?

    override var nextValidKeyView: NSView? {
        keyViewLoop?.next(after: self) ?? super.nextValidKeyView
    }

    override var previousValidKeyView: NSView? {
        keyViewLoop?.previous(before: self) ?? super.previousValidKeyView
    }
}

private final class KeyViewLoopOutlineView: NSOutlineView, KeyViewLoopMember {
    weak var keyViewLoop: KeyViewLoop?

    override var nextValidKeyView: NSView? {
        keyViewLoop?.next(after: self) ?? super.nextValidKeyView
    }

    override var previousValidKeyView: NSView? {
        keyViewLoop?.previous(before: self) ?? super.previousValidKeyView
    }
}
