import AppKit

/// 唯讀的 Git 歷史檢視：左邊是依日期分組的 commit 日誌，右邊是審閱區——commit 摘要固定在上方，
/// 下面是「變更」（逐檔或全部）與「檔案樹」分頁。日誌與審閱區之間的分隔線可以左右拖曳；
/// 日誌欄可以整欄收合（⌥⌘B），讓審閱區佔滿寬度，收合狀態記在 UserDefaults。
///
/// 只讀不寫：不 checkout、不 commit。切換分支選單只改變檢視的歷史。每次 `show(directory:)` 都重新讀取，
/// 不做自動輪詢，避免在背景跟 agent 搶 git 資源；要更新就按重新整理（⌘R）。按 Esc 交給 `onClose` 回到終端機。
@MainActor
final class GitHistoryViewController: NSViewController {
    var onClose: (() -> Void)?

    static let pageSize = 500
    /// 點擊 parent 但它還沒載入時，最多再往下載入這麼多筆。
    static let parentSearchLimit = 2_000
    static let defaultLogWidth: CGFloat = 380
    private static let minimumLogWidth: CGFloat = 240
    private static let minimumReviewWidth: CGFloat = 320
    private static let headerHeight: CGFloat = 36
    private static let tabStripHeight: CGFloat = 32
    private static let logCollapsedDefaultsKey = "SplexGitLogCollapsed"

    private let makeRepository: (String) -> GitRepository

    private var repository: GitRepository?
    private var refs: GitRefs?
    /// 目前檢視的 ref，給 `git log` 使用；預設 HEAD。
    private var selectedRef = "HEAD"
    private var hasMoreCommits = false
    private var isLoadingMore = false

    private let branchPopup = NSPopUpButton()
    private let pathLabel = Typography.dataLabel()
    private lazy var refreshButton = NSButton(
        image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "重新整理")!,
        target: self, action: #selector(refresh))
    private lazy var closeButton = NSButton(title: "", target: self, action: #selector(close))
    private lazy var logToggleButton = NSButton(
        image: NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "收合日誌欄")!,
        target: self, action: #selector(toggleLogCollapsed))
    private let commitList = GitCommitListView()
    private let listMessage = NSTextField(labelWithString: "")
    private let summary = GitCommitSummaryView()
    private let detailTabs = GitTabBar(titles: ["變更", "檔案樹"])
    private let detailContainer = NSView()
    private let changes = GitChangesPane()
    private let fileTree = GitFileTreePane()
    /// 日誌欄與審閱區之間可拖曳的分隔線；日誌欄寬度由 `logWidthConstraint` 控制。
    private let divider = GitDividerView()
    private var logWidthConstraint: NSLayoutConstraint?
    /// 收合時啟用：日誌欄寬度為 0（required，蓋過其他寬度 constraint）。
    private var logCollapsedConstraint: NSLayoutConstraint?
    private var dividerWidthConstraint: NSLayoutConstraint?
    private(set) var isLogCollapsed = UserDefaults.standard.bool(forKey: GitHistoryViewController.logCollapsedDefaultsKey)
    private let content = NSView()
    private let emptyStateLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var emptyStateButton = NSButton(title: "回到終端機", target: self, action: #selector(close))

    private var detailPanes: [NSView] { [changes.view, fileTree.view] }

    private let refsRequest = LatestRequest()
    private let logRequest = LatestRequest()
    private let detailRequest = LatestRequest()

    init(makeRepository: @escaping (String) -> GitRepository = { GitCLIRepository(directory: $0) }) {
        self.makeRepository = makeRepository
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GitHistoryViewController 不支援從 Interface Builder 建立")
    }

    override func loadView() {
        let header = makeHeader()

        listMessage.textColor = .secondaryLabelColor
        listMessage.alignment = .center
        listMessage.translatesAutoresizingMaskIntoConstraints = false
        commitList.scrollView.addSubview(listMessage)

        divider.onDrag = { [weak self] deltaX in self?.moveDivider(by: deltaX) }
        let review = makeReviewArea()

        // 大區塊都用明確的 constraint 排版：NSStackView 的對齊不會把內容拉滿，巢狀分割時會被壓成一小條。
        let headerSeparator = Self.separator()
        for subview in [header, headerSeparator, commitList.scrollView, divider, review] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(subview)
        }
        // 寬度相關的優先權都低於視窗維持大小的 500，Git 畫面不會把主視窗撐大（曾經多撐出 16pt）。
        // 視窗太窄時日誌欄先讓位（490），審閱區的最小寬度（495）優先保留。
        let logWidth = commitList.scrollView.widthAnchor.constraint(equalToConstant: Self.defaultLogWidth)
        logWidth.priority = .windowSizeStayPut - 10
        logWidthConstraint = logWidth
        logCollapsedConstraint = commitList.scrollView.widthAnchor.constraint(equalToConstant: 0)
        let dividerWidth = divider.widthAnchor.constraint(equalToConstant: GitDividerView.thickness)
        dividerWidthConstraint = dividerWidth
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            headerSeparator.topAnchor.constraint(equalTo: header.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            commitList.scrollView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            commitList.scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            commitList.scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            commitList.scrollView.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumLogWidth)
                .withPriority(.windowSizeStayPut - 5),
            logWidth,
            divider.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: commitList.scrollView.trailingAnchor),
            dividerWidth,
            review.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            review.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            review.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            review.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            review.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumReviewWidth)
                .withPriority(.windowSizeStayPut - 5),
        ])

        emptyStateLabel.alignment = .center
        emptyStateLabel.textColor = .secondaryLabelColor
        emptyStateButton.bezelStyle = .rounded
        let emptyState = NSStackView(views: [emptyStateLabel, emptyStateButton])
        emptyState.orientation = .vertical
        emptyState.spacing = Spacing.small
        emptyState.isHidden = true

        let container = OpaqueBackgroundView()
        for subview in [content, emptyState] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            emptyState.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            emptyState.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -Spacing.section * 2),
            listMessage.centerXAnchor.constraint(equalTo: commitList.scrollView.centerXAnchor),
            listMessage.centerYAnchor.constraint(equalTo: commitList.scrollView.centerYAnchor),
        ])
        view = container

        commitList.onSelect = { [weak self] commit in self?.loadDetail(of: commit) }
        commitList.onNeedsMore = { [weak self] in self?.loadMoreCommits() }
        summary.onSelectParent = { [weak self] sha in self?.jump(toCommit: sha) }
        applyLogCollapsed()
    }

    // MARK: - 收合日誌欄

    @objc func toggleLogCollapsed() {
        isLogCollapsed.toggle()
        UserDefaults.standard.set(isLogCollapsed, forKey: Self.logCollapsedDefaultsKey)
        applyLogCollapsed()
        if !isLogCollapsed { focusCommitList() }
    }

    /// 收合時日誌欄與分隔線寬度歸零並隱藏；展開時回到收合前的寬度（寬度 constraint 一直保留著）。
    private func applyLogCollapsed() {
        // 傳統捲軸（系統「顯示捲軸」為自動又接著滑鼠、或設成永遠）會在 clip view 右側保留捲軸寬度，
        // 這條 autoresizing constraint 是 required，日誌欄寬度壓不到 0（曾留下 17pt 空白）；收合時先拿掉捲軸。
        commitList.scrollView.hasVerticalScroller = !isLogCollapsed
        logCollapsedConstraint?.isActive = isLogCollapsed
        dividerWidthConstraint?.constant = isLogCollapsed ? 0 : GitDividerView.thickness
        commitList.scrollView.isHidden = isLogCollapsed
        divider.isHidden = isLogCollapsed
        logToggleButton.state = isLogCollapsed ? .off : .on
        let title = isLogCollapsed ? "展開日誌欄（⌥⌘B）" : "收合日誌欄（⌥⌘B）"
        logToggleButton.toolTip = title
        logToggleButton.setAccessibilityLabel(title)
    }

    /// 審閱區：commit 摘要、分頁列（左邊「變更／檔案樹」，右邊是變更分頁的範圍與 diff 模式切換）、分頁內容。
    private func makeReviewArea() -> NSView {
        detailTabs.onSelect = { [weak self] index in self?.selectDetailTab(index) }
        detailTabs.setAccessibilityLabel("Commit 詳情分頁")
        // 兩個分頁都貼滿容器，切換時只改 isHidden；不用 NSTabView，它的 autoresizing 會和外層的排版衝突。
        for (index, pane) in detailPanes.enumerated() {
            pane.translatesAutoresizingMaskIntoConstraints = false
            pane.isHidden = index != 0
            detailContainer.addSubview(pane)
            NSLayoutConstraint.activate([
                pane.topAnchor.constraint(equalTo: detailContainer.topAnchor),
                pane.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
                pane.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
            ])
        }

        let review = NSView()
        let summarySeparator = Self.separator()
        let tabSeparator = Self.separator()
        let accessory = changes.accessoryView
        for subview in [summary.view, summarySeparator, detailTabs, accessory, tabSeparator, detailContainer] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            review.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            summary.view.topAnchor.constraint(equalTo: review.topAnchor),
            summary.view.leadingAnchor.constraint(equalTo: review.leadingAnchor),
            summary.view.trailingAnchor.constraint(equalTo: review.trailingAnchor),
            summarySeparator.topAnchor.constraint(equalTo: summary.view.bottomAnchor),
            summarySeparator.leadingAnchor.constraint(equalTo: review.leadingAnchor),
            summarySeparator.trailingAnchor.constraint(equalTo: review.trailingAnchor),
            detailTabs.leadingAnchor.constraint(equalTo: review.leadingAnchor, constant: Spacing.small),
            detailTabs.centerYAnchor.constraint(equalTo: summarySeparator.bottomAnchor, constant: Self.tabStripHeight / 2),
            accessory.trailingAnchor.constraint(equalTo: review.trailingAnchor, constant: -Spacing.gutter),
            accessory.centerYAnchor.constraint(equalTo: detailTabs.centerYAnchor),
            accessory.leadingAnchor.constraint(greaterThanOrEqualTo: detailTabs.trailingAnchor, constant: Spacing.small),
            tabSeparator.topAnchor.constraint(equalTo: summarySeparator.bottomAnchor, constant: Self.tabStripHeight),
            tabSeparator.leadingAnchor.constraint(equalTo: review.leadingAnchor),
            tabSeparator.trailingAnchor.constraint(equalTo: review.trailingAnchor),
            detailContainer.topAnchor.constraint(equalTo: tabSeparator.bottomAnchor),
            detailContainer.leadingAnchor.constraint(equalTo: review.leadingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: review.trailingAnchor),
            detailContainer.bottomAnchor.constraint(equalTo: review.bottomAnchor),
        ])
        return review
    }

    /// 拖曳分隔線調整日誌欄寬度，限制在兩邊的最小寬度之間。
    private func moveDivider(by deltaX: CGFloat) {
        guard let logWidthConstraint else { return }
        let total = content.bounds.width - GitDividerView.thickness
        guard total > Self.minimumLogWidth + Self.minimumReviewWidth else { return }
        logWidthConstraint.constant = min(max(commitList.scrollView.frame.width + deltaX, Self.minimumLogWidth),
                                          total - Self.minimumReviewWidth)
    }

    /// 進入 Git 模式或切換到另一個 Workspace 時呼叫：重新讀取 repo、回到 HEAD 的歷史。
    func show(directory: String) {
        _ = view  // loadViewIfNeeded() 需要 macOS 14。
        repository = makeRepository(directory)
        selectedRef = "HEAD"
        refs = nil
        pathLabel.stringValue = (directory as NSString).abbreviatingWithTildeInPath
        pathLabel.toolTip = directory
        reload(keepingSelection: nil)
    }

    /// 離開 Git 模式時取消所有進行中的查詢。
    func cancelRequests() {
        refsRequest.cancel()
        logRequest.cancel()
        detailRequest.cancel()
        isLoadingMore = false
    }

    /// 讓 commit 清單取得鍵盤焦點，進入 Git 模式後可以直接用上下鍵瀏覽。
    func focusCommitList() {
        guard !isLogCollapsed else { return }
        view.window?.makeFirstResponder(commitList.table)
    }

    // MARK: - 讀取

    @objc private func refresh() {
        reload(keepingSelection: commitList.selectedCommit?.sha)
    }

    private func reload(keepingSelection sha: String?) {
        guard let repository else { return }
        cancelRequests()
        showContent()
        setListMessage("讀取中…")
        refsRequest.start({ try await repository.refs() }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let refs):
                self.refs = refs
                // 重新整理時保留原本檢視的分支；分支已被刪除就回到 HEAD。
                if self.selectedRef != "HEAD", !refs.branches.contains(where: { $0.refName == self.selectedRef }) {
                    self.selectedRef = "HEAD"
                }
                self.pathLabel.stringValue = (refs.topLevel as NSString).abbreviatingWithTildeInPath
                self.reloadBranchPopup()
                self.loadCommits(keepingSelection: sha)
            case .failure(let error):
                self.showEmptyState(GitStyle.message(for: error))
            }
        }
    }

    private func loadCommits(keepingSelection sha: String?) {
        guard let repository else { return }
        if selectedRef == "HEAD", case .unborn = refs?.head {
            commitList.setCommits([])
            showDetailMessage("")
            setListMessage("這個分支還沒有 commit。")
            return
        }
        let ref = selectedRef
        hasMoreCommits = false
        logRequest.start({ try await repository.log(ref: ref, skip: 0, limit: Self.pageSize) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let commits):
                self.hasMoreCommits = commits.count == Self.pageSize
                self.commitList.setCommits(commits)
                self.setListMessage(commits.isEmpty ? "這個分支還沒有 commit。" : nil)
                if let sha, self.commitList.select(sha: sha) { return }
                if commits.isEmpty {
                    self.showDetailMessage("")
                } else {
                    self.commitList.select(sha: commits[0].sha)
                }
            case .failure(let error):
                self.commitList.setCommits([])
                self.setListMessage(GitStyle.message(for: error))
                self.showDetailMessage("")
            }
        }
    }

    /// 分頁載入：捲到接近底部時呼叫；`completion` 回傳是否成功載入新的一批。
    private func loadMoreCommits(completion: ((Bool) -> Void)? = nil) {
        guard let repository, hasMoreCommits, !isLoadingMore else {
            completion?(false)
            return
        }
        isLoadingMore = true
        let ref = selectedRef
        let skip = commitList.commits.count
        logRequest.start({ try await repository.log(ref: ref, skip: skip, limit: Self.pageSize) }) { [weak self] result in
            guard let self else { return }
            self.isLoadingMore = false
            switch result {
            case .success(let commits):
                self.hasMoreCommits = commits.count == Self.pageSize
                self.commitList.appendCommits(commits)
                completion?(!commits.isEmpty)
            case .failure:
                self.hasMoreCommits = false
                completion?(false)
            }
        }
    }

    /// 點擊 parent：已載入就直接選取；還沒載入就繼續往下載，最多 `parentSearchLimit` 筆。
    private func jump(toCommit sha: String, searched: Int = 0) {
        if commitList.select(sha: sha) {
            focusCommitList()
            return
        }
        guard searched < Self.parentSearchLimit else {
            NSSound.beep()
            return
        }
        loadMoreCommits { [weak self] loaded in
            guard loaded else {
                NSSound.beep()
                return
            }
            self?.jump(toCommit: sha, searched: searched + Self.pageSize)
        }
    }

    private func loadDetail(of commit: GitCommit?) {
        guard let repository, let commit else {
            detailRequest.cancel()
            showDetailMessage("")
            return
        }
        summary.showMessage("讀取中…")
        changes.showMessage("讀取中…")
        detailTabs.setCount(nil, at: 0)
        fileTree.show(sha: commit.sha, repository: repository)
        if detailTabs.selectedIndex == 1 { fileTree.loadIfNeeded() }
        detailRequest.start({ try await repository.commitDetail(sha: commit.sha) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let detail):
                self.summary.show(detail)
                self.changes.show(GitCommitChanges(detail: detail, repository: repository))
                self.detailTabs.setCount(detail.changes.count, at: 0)
            case .failure(let error):
                let message = GitStyle.message(for: error)
                self.summary.showMessage(message)
                self.changes.showMessage(message)
            }
        }
    }

    // MARK: - 標頭與分支選單

    private func makeHeader() -> NSView {
        branchPopup.target = self
        branchPopup.action = #selector(branchChanged)
        branchPopup.font = Typography.text
        branchPopup.setAccessibilityLabel("檢視的分支")
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        refreshButton.bezelStyle = .texturedRounded
        refreshButton.isBordered = false
        refreshButton.keyEquivalent = "r"
        refreshButton.keyEquivalentModifierMask = .command
        refreshButton.toolTip = "重新整理（⌘R）"
        refreshButton.contentTintColor = .secondaryLabelColor
        let closeTitle = NSMutableAttributedString(string: "回到終端機  ", attributes: [
            .font: Typography.text, .foregroundColor: NSColor.secondaryLabelColor,
        ])
        closeTitle.append(NSAttributedString(string: "esc", attributes: [
            .font: Typography.data, .foregroundColor: NSColor.tertiaryLabelColor,
        ]))
        closeButton.attributedTitle = closeTitle
        closeButton.isBordered = false
        closeButton.toolTip = "回到終端機（Esc）"
        closeButton.setAccessibilityLabel("回到終端機")
        logToggleButton.isBordered = false
        logToggleButton.contentTintColor = .secondaryLabelColor
        logToggleButton.keyEquivalent = "b"
        logToggleButton.keyEquivalentModifierMask = [.command, .option]
        let title = Typography.sectionHeader("GIT 歷史")
        let header = NSStackView(views: [
            logToggleButton, title, branchPopup, GitInlineSeparator(), pathLabel, NSView(), refreshButton, closeButton,
        ])
        header.spacing = Spacing.gutter
        header.setCustomSpacing(Spacing.small, after: title)
        header.setClippingResistancePriority(.defaultLow, for: .horizontal)
        header.setCustomSpacing(Spacing.small, after: logToggleButton)
        header.edgeInsets = NSEdgeInsets(top: 0, left: Spacing.gutter, bottom: 0, right: Spacing.gutter)
        // NSStackView 預設的 hugging 比視窗維持大小的優先權高；左右貼齊畫面時會把整個視窗縮成標頭內容的寬度。
        header.setHuggingPriority(.defaultLow, for: .horizontal)
        return header
    }

    /// HEAD 在最上面（顯示目前分支或 detached 的 SHA），接著是本機分支、遠端分支。只切換檢視，不會 checkout。
    private func reloadBranchPopup() {
        let menu = NSMenu()
        let headTitle: String = switch refs?.head {
        case .branch(let name): "HEAD（\(name)）"
        case .unborn(let name): "HEAD（\(name)，尚無 commit）"
        case .detached(let sha): "HEAD（detached, \(sha.prefix(7))）"
        case nil: "HEAD"
        }
        menu.addItem(popupItem(headTitle, ref: "HEAD"))
        let branches = refs?.branches ?? []
        for (title, kind) in [("本機分支", GitBranch.Kind.local), ("遠端分支", .remote)] {
            let group = branches.filter { $0.kind == kind }
            guard !group.isEmpty else { continue }
            menu.addItem(.separator())
            let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for branch in group {
                let item = popupItem(branch.name, ref: branch.refName)
                item.indentationLevel = 1
                menu.addItem(item)
            }
        }
        branchPopup.menu = menu
        branchPopup.autoenablesItems = false
        let selected = menu.items.first { $0.representedObject as? String == selectedRef }
        branchPopup.select(selected)
    }

    private func popupItem(_ title: String, ref: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = ref
        return item
    }

    @objc private func branchChanged() {
        guard let ref = branchPopup.selectedItem?.representedObject as? String, ref != selectedRef else { return }
        selectedRef = ref
        commitList.setCommits([])
        setListMessage("讀取中…")
        loadCommits(keepingSelection: nil)
    }

    // MARK: - 分頁

    /// 0：變更，1：檔案樹。範圍與 diff 模式切換只屬於變更分頁。
    private func selectDetailTab(_ index: Int) {
        detailTabs.select(index, notify: false)
        for (paneIndex, pane) in detailPanes.enumerated() {
            pane.isHidden = paneIndex != index
        }
        changes.accessoryView.isHidden = index != 0
        if index == 0 { changes.sizeColumnToFit() }
        if index == 1 { fileTree.loadIfNeeded() }
    }

    // MARK: - 狀態

    private func showDetailMessage(_ message: String) {
        summary.showMessage(message)
        changes.showMessage(message)
        detailTabs.setCount(nil, at: 0)
        fileTree.show(sha: nil, repository: nil)
    }

    private func setListMessage(_ message: String?) {
        listMessage.stringValue = message ?? ""
        listMessage.isHidden = message == nil
    }

    /// 不是 repo、找不到 git 等整頁都無法顯示的情況。
    private func showEmptyState(_ message: String) {
        content.isHidden = true
        emptyStateLabel.stringValue = message
        emptyStateLabel.superview?.isHidden = false
    }

    private func showContent() {
        content.isHidden = false
        emptyStateLabel.superview?.isHidden = true
    }

    @objc private func close() {
        onClose?()
    }

    /// Esc 回到終端機。分支選單展開時 Esc 由選單自己處理，不會走到這裡。
    override func cancelOperation(_ sender: Any?) {
        onClose?()
    }

    /// 左右貼齊的分隔線；hugging 要調低，理由同標頭。
    private static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return box
    }
}

/// 蓋在終端機上面，需要不透明的背景；用系統視窗背景色，跟著淺色／深色外觀變化。
private final class OpaqueBackgroundView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
