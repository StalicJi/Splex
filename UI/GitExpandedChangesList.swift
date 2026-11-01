import AppKit

/// 「變更」分頁的「全部」模式：每個變更檔案一個可以展開 diff 的區塊，由上往下排成一條長清單。
///
/// 點檔名展開或收合該檔的 diff，嵌在檔名下方，高度依內容、最多 `maximumDiffHeight`；「全部展開」一次展開前
/// `expandAllLimit` 個，diff 依序一個一個載入，不會同時啟動大量 git 程序。檔名右側的按鈕交給 `onOpenChange`，
/// 切回「逐檔」模式看那個檔案。
@MainActor
final class GitExpandedChangesList: NSObject {
    static let maximumDiffHeight: CGFloat = 600
    /// 全部展開最多展開的檔案數：一次建立幾百個 diff 檢視器會讓排版卡住好幾分鐘（曾在 407 個檔案的 commit 發生）。
    static let expandAllLimit = 30

    var view: NSView { scrollView }
    /// 「逐檔檢視」：切到逐檔模式並選取該檔案。
    var onOpenChange: ((GitFileChange) -> Void)?
    /// 某個檔案的 diff 載入完成（成功或失敗）。
    var onDiffLoad: (() -> Void)?

    /// Tab 循環；各區段的 diff 表格建立時、區段重建時都要接上。
    weak var keyViewLoop: KeyViewLoop? {
        didSet { sections.forEach { $0.keyViewLoop = keyViewLoop } }
    }

    /// 展開且已載入的區段的 diff 表格，依由上到下的順序。
    var keyViewMembers: [any KeyViewLoopMember] { sections.compactMap(\.keyViewMember) }

    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var expandAllButton = NSButton(title: "全部展開", target: self, action: #selector(toggleAll))
    private let expandLimitNote = NSTextField(labelWithString: "")
    private var headerRow: NSView?
    private var sections: [GitCommitFileSection] = []
    private var source: GitChangeSource?

    /// 傳給每個檔案的 diff 檢視器；Git 歷史不設定。
    weak var commenting: GitDiffCommenting? {
        didSet { sections.forEach { $0.commenting = commenting } }
    }

    override init() {
        super.init()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Spacing.tight
        stack.edgeInsets = NSEdgeInsets(top: Spacing.small, left: Spacing.gutter, bottom: Spacing.section, right: Spacing.gutter)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        scrollView.documentView = document
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.font = Typography.text
        expandAllButton.isBordered = false
        expandAllButton.contentTintColor = .linkColor
        expandAllButton.font = Typography.text
        expandLimitNote.font = Typography.text
        expandLimitNote.textColor = .secondaryLabelColor
        scrollView.setAccessibilityLabel("全部變更")
    }

    /// 讀取中、沒有選取或錯誤時的說明文字。
    func showMessage(_ message: String) {
        sections = []
        messageLabel.stringValue = message
        setRows([messageLabel])
    }

    func show(_ source: GitChangeSource) {
        self.source = source
        sections = source.changes.map { change in
            let section = GitCommitFileSection(change: change)
            section.commenting = commenting
            section.keyViewLoop = keyViewLoop
            section.onToggle = { [weak self] in self?.loadNextDiff() }
            section.onOpenInChanges = { [weak self] change in self?.onOpenChange?(change) }
            return section
        }
        updateExpandAllTitle()
        var rows: [NSView] = [makeHeaderRow()]
        rows += sections.map(\.view)
        if source.changes.isEmpty { rows = [messageLabel]; messageLabel.stringValue = source.emptyMessage }
        setRows(rows)
        scrollView.contentView.scroll(to: .zero)
    }

    /// 切到「全部」模式時呼叫：展開前 `expandAllLimit` 個檔案。
    func expandAll() {
        guard !expandableSections.allSatisfy(\.isExpanded) else { return }
        toggleAll()
    }

    func reloadCommentMarkers() {
        sections.forEach { $0.reloadCommentMarkers() }
    }

    /// `path` 的 diff 已經載入成功時回傳它的列，否則 nil。
    func loadedRows(forPath path: String) -> [GitDiffRow]? {
        sections.first { $0.change.path == path }?.loadedRows
    }

    /// 並排／單欄切換時，已展開的 diff 一起換；之後才展開的會從 UserDefaults 讀到同一個模式。
    func setDiffMode(_ mode: GitDiffView.Mode) {
        sections.forEach { $0.setDiffMode(mode) }
    }

    private func setRows(_ rows: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            stack.addArrangedSubview(row)
            // 檔案列與標題列撐滿寬度，說明文字依內容寬度靠左。
            if row === headerRow || sections.contains(where: { $0.view === row }) {
                row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -Spacing.gutter * 2).isActive = true
            }
        }
    }

    // MARK: - 展開與載入

    /// 檔案很多時只展開前 `expandAllLimit` 個，其餘仍可逐一點開。
    private var expandableSections: ArraySlice<GitCommitFileSection> {
        sections.prefix(Self.expandAllLimit)
    }

    @objc private func toggleAll() {
        let expand = !expandableSections.allSatisfy(\.isExpanded)
        expandableSections.forEach { $0.setExpanded(expand) }
        updateExpandAllTitle()
        loadNextDiff()
    }

    /// 一次只載入一個檔案的 diff，載完再載下一個展開中、還沒載過的檔案。
    private func loadNextDiff() {
        updateExpandAllTitle()
        guard let source, !sections.contains(where: \.isLoading),
              let next = sections.first(where: { $0.isExpanded && !$0.isLoaded })
        else { return }
        next.load(from: source) { [weak self] in
            self?.onDiffLoad?()
            self?.loadNextDiff()
        }
    }

    private func updateExpandAllTitle() {
        expandAllButton.title = !sections.isEmpty && expandableSections.allSatisfy(\.isExpanded) ? "全部收合" : "全部展開"
        expandAllButton.isHidden = sections.isEmpty
        expandLimitNote.isHidden = sections.count <= Self.expandAllLimit
        expandLimitNote.stringValue = "檔案較多，全部展開只展開前 \(Self.expandAllLimit) 個"
    }

    private func makeHeaderRow() -> NSView {
        let row = NSStackView(views: [expandLimitNote, NSView(), expandAllButton])
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        headerRow = row
        return row
    }
}

/// 「全部」模式的一個變更檔案：可點擊的標頭（▸／▾、狀態、圖示、路徑、逐檔檢視）與展開時嵌入的 diff。
@MainActor
final class GitCommitFileSection: NSObject {
    let view = NSStackView()
    var onToggle: (() -> Void)?
    var onOpenInChanges: ((GitFileChange) -> Void)?
    weak var commenting: GitDiffCommenting? {
        didSet { if hasDiffView { diffView.commenting = commenting } }
    }

    weak var keyViewLoop: KeyViewLoop? {
        didSet { if hasDiffView { diffView.keyViewLoopMember.keyViewLoop = keyViewLoop } }
    }

    /// 展開且 diff 已載入有內容才是 Tab 停點；收合、讀取中、載入失敗或沒有內容的區段略過，免得焦點停在沒東西可操作的表格。
    var keyViewMember: (any KeyViewLoopMember)? {
        isExpanded && loadedRows?.isEmpty == false ? diffView.keyViewLoopMember : nil
    }

    private(set) var isExpanded = false
    private(set) var isLoaded = false
    private(set) var isLoading = false
    /// diff 載入成功後的列；還沒載入或載入失敗時為 nil。收合後仍保留。
    private(set) var loadedRows: [GitDiffRow]?

    let change: GitFileChange
    private let disclosure = NSImageView()
    /// 第一次展開時才建立：大型 commit 有幾百個檔案，每個都先建好 diff 檢視器會讓排版卡住。
    private lazy var diffView = makeDiffView()
    private var hasDiffView = false
    private lazy var diffHeight = diffView.heightAnchor.constraint(equalToConstant: 32)
    private let request = LatestRequest()

    init(change: GitFileChange) {
        self.change = change
        super.init()
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = Spacing.tight
        let header = makeHeader()
        view.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        updateDisclosure()
    }

    private func makeDiffView() -> GitDiffView {
        hasDiffView = true
        let diffView = GitDiffView()
        diffView.wantsLayer = true
        diffView.layer?.borderWidth = 1
        diffView.layer?.borderColor = NSColor.separatorColor.cgColor
        diffView.layer?.cornerRadius = 4
        diffView.layer?.masksToBounds = true
        diffView.onContentChange = { [weak self] in self?.updateDiffHeight() }
        diffView.commentChange = change
        diffView.commenting = commenting
        diffView.keyViewLoopMember.keyViewLoop = keyViewLoop
        // Tab 移到捲出可視範圍的區段時，把整個區段捲進來，焦點不會停在看不見的表格。
        diffView.onFocus = { [weak self] in
            guard let self else { return }
            self.view.scrollToVisible(self.view.bounds)
        }
        return diffView
    }

    /// 展開時才把 diff 放進 stack，收合時移除。不用 isHidden：隱藏的 arranged subview 會被 stack 拿出排版，
    /// 但寬度 constraint 還綁著它，在 stack 還沒有大小時（分頁隱藏中換 commit）會讓 constraint 無限重算而卡死。
    func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        if expanded {
            view.addArrangedSubview(diffView)
            diffView.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
            diffHeight.isActive = true
        } else {
            view.removeArrangedSubview(diffView)
            diffView.removeFromSuperview()
        }
        updateDisclosure()
    }

    func load(from source: GitChangeSource, completion: @escaping () -> Void) {
        isLoading = true
        diffView.showMessage("讀取中…")
        let change = change
        request.start({ try await source.diff(of: change) }) { [weak self] result in
            guard let self else { return }
            self.isLoading = false
            self.isLoaded = true
            switch result {
            case .success(let diff):
                self.diffView.show(diff, path: change.path)
                self.loadedRows = self.diffView.rows
            case .failure(let error):
                self.diffView.showMessage(GitStyle.message(for: error))
            }
            completion()
        }
    }

    func reloadCommentMarkers() {
        guard hasDiffView else { return }
        diffView.reloadCommentMarkers()
    }

    /// 只換已經建立的 diff 檢視器；還沒展開過的建立時會從 UserDefaults 讀到同一個模式。
    func setDiffMode(_ mode: GitDiffView.Mode) {
        guard hasDiffView else { return }
        diffView.mode = mode
    }

    private func updateDiffHeight() {
        diffHeight.constant = min(diffView.contentHeight, GitExpandedChangesList.maximumDiffHeight)
    }

    private func updateDisclosure() {
        disclosure.image = NSImage(
            systemSymbolName: isExpanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        view.setAccessibilityLabel("\(change.path)，\(isExpanded ? "已展開" : "已收合")")
    }

    private func makeHeader() -> NSView {
        disclosure.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        disclosure.contentTintColor = .secondaryLabelColor
        let icon = NSImageView(image: gitFileIcon(forPath: change.path, isFolder: false) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let path = NSTextField(labelWithString: change.oldPath.map { "\($0) → \(change.path)" } ?? change.path)
        path.font = Typography.text
        path.lineBreakMode = .byTruncatingMiddle
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let open = NSButton(
            image: NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: "逐檔檢視")!,
            target: self, action: #selector(openInChanges))
        open.isBordered = false
        open.toolTip = "逐檔檢視"
        let header = ClickableStack(views: [disclosure, GitStatusBadge(change.status), icon, path, NSView(), open])
        header.spacing = Spacing.small
        header.setHuggingPriority(.defaultLow, for: .horizontal)
        header.onClick = { [weak self] in
            guard let self else { return }
            self.setExpanded(!self.isExpanded)
            self.onToggle?()
        }
        header.setAccessibilityRole(.button)
        header.setAccessibilityLabel(change.path)
        return header
    }

    @objc private func openInChanges() {
        onOpenInChanges?(change)
    }
}

/// 點擊整列就觸發的 stack（檔名列用）。
@MainActor
private final class ClickableStack: NSStackView {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// 由上往下排版的捲動內容。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
