import AppKit

/// 唯讀的 Git 歷史檢視（類似 Fork）：上半部是分支的 commit 清單，下半部是選取 commit 的 Commit／Changes／File Tree 分頁。
///
/// 只讀不寫：不 checkout、不 commit。切換分支選單只改變檢視的歷史。每次 `show(directory:)` 都重新讀取，
/// 不做自動輪詢，避免在背景跟 agent 搶 git 資源；要更新就按重新整理（⌘R）。按 Esc 交給 `onClose` 回到終端機。
@MainActor
final class GitHistoryViewController: NSViewController {
    var onClose: (() -> Void)?

    static let pageSize = 500
    /// 點擊 parent 但它還沒載入時，最多再往下載入這麼多筆。
    static let parentSearchLimit = 2_000
    private static let minimumListHeight: CGFloat = 80
    private static let minimumDetailHeight: CGFloat = 160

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
    private let commitList = GitCommitListView()
    private let listMessage = NSTextField(labelWithString: "")
    private let detailTabs = NSSegmentedControl(
        labels: ["Commit", "Changes", "File Tree"], trackingMode: .selectOne, target: nil, action: nil)
    private let detailContainer = NSView()
    private let commitDetail = GitCommitDetailPane()
    private let changes = GitChangesPane()
    private let fileTree = GitFileTreePane()
    /// 清單與詳情之間可拖曳的分隔線；清單高度由 `listHeight` 控制。
    private let divider = GitDividerView()
    /// 從清單頂端到畫面底部的範圍，清單高度以它的比例計算。
    private let splitArea = NSLayoutGuide()
    private var listHeight: NSLayoutConstraint?
    private let content = NSView()
    private let emptyStateLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var emptyStateButton = NSButton(title: "回到終端機", target: self, action: #selector(close))

    private var detailPanes: [NSView] { [commitDetail.view, changes.view, fileTree.view] }

    private let refsRequest = LatestRequest()
    private let logRequest = LatestRequest()
    private let detailRequest = LatestRequest()
    /// 清單佔可用高度的比例；拖曳分隔線時更新，視窗縮放時照比例調整。
    private var listFraction: CGFloat = 0.4 {
        didSet { updateListHeightConstraint() }
    }
    /// 分割區塊的下半部（分頁列＋詳情）。
    private let detailPane = NSView()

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

        detailTabs.target = self
        detailTabs.action = #selector(detailTabChanged)
        detailTabs.selectedSegment = 0
        detailTabs.segmentStyle = .automatic
        detailTabs.setAccessibilityLabel("Commit 詳情分頁")
        // 三個分頁都貼滿容器，切換時只改 isHidden；不用 NSTabView，它的 autoresizing 會和巢狀分割的排版衝突。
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
        // 大區塊都用明確的 constraint 排版：NSStackView 的對齊不會把 NSSplitView 拉滿，巢狀分割時會被壓成一小條。
        let detail = detailPane
        let tabSeparator = Self.separator()
        for subview in [detailTabs, tabSeparator, detailContainer] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            detail.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            detailTabs.topAnchor.constraint(equalTo: detail.topAnchor, constant: Spacing.small),
            detailTabs.leadingAnchor.constraint(equalTo: detail.leadingAnchor, constant: Spacing.gutter),
            tabSeparator.topAnchor.constraint(equalTo: detailTabs.bottomAnchor, constant: Spacing.small),
            tabSeparator.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
            tabSeparator.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
            detailContainer.topAnchor.constraint(equalTo: tabSeparator.bottomAnchor),
            detailContainer.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
            detailContainer.bottomAnchor.constraint(equalTo: detail.bottomAnchor),
        ])

        divider.onDrag = { [weak self] deltaY in self?.moveDivider(by: deltaY) }

        let headerSeparator = Self.separator()
        for subview in [header, headerSeparator, commitList.scrollView, divider, detail] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            headerSeparator.topAnchor.constraint(equalTo: header.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            commitList.scrollView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            commitList.scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            commitList.scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            commitList.scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumListHeight),
            divider.topAnchor.constraint(equalTo: commitList.scrollView.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: GitDividerView.thickness),
            detail.topAnchor.constraint(equalTo: divider.bottomAnchor),
            detail.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            detail.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            detail.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumDetailHeight)
                .withPriority(.defaultHigh + 10),
        ])
        content.addLayoutGuide(splitArea)
        NSLayoutConstraint.activate([
            splitArea.topAnchor.constraint(equalTo: commitList.scrollView.topAnchor),
            splitArea.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        updateListHeightConstraint()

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
        commitDetail.onSelectParent = { [weak self] sha in self?.jump(toCommit: sha) }
        commitDetail.onSelectChange = { [weak self] change in
            guard let self else { return }
            self.selectDetailTab(1)
            self.changes.select(change)
        }
    }

    /// 清單高度 = 可用高度 × 比例。用 750 的優先權，視窗太矮時讓位給兩邊的最小高度。
    private func updateListHeightConstraint() {
        listHeight?.isActive = false
        let constraint = commitList.scrollView.heightAnchor.constraint(
            equalTo: splitArea.heightAnchor, multiplier: listFraction)
        constraint.priority = .defaultHigh
        constraint.isActive = true
        listHeight = constraint
    }

    private func moveDivider(by deltaY: CGFloat) {
        let total = splitArea.frame.height
        guard total > Self.minimumListHeight + Self.minimumDetailHeight else { return }
        let target = min(max(commitList.scrollView.frame.height + deltaY, Self.minimumListHeight),
                         total - Self.minimumDetailHeight)
        listFraction = target / total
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
        commitDetail.showMessage("讀取中…")
        changes.showMessage("讀取中…")
        fileTree.show(sha: commit.sha, repository: repository)
        if detailTabs.selectedSegment == 2 { fileTree.loadIfNeeded() }
        detailRequest.start({ try await repository.commitDetail(sha: commit.sha) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let detail):
                self.commitDetail.show(detail, repository: repository)
                self.changes.show(detail, repository: repository)
            case .failure(let error):
                let message = GitStyle.message(for: error)
                self.commitDetail.showMessage(message)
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
        let title = Typography.sectionHeader("GIT 歷史")
        let header = NSStackView(views: [title, branchPopup, pathLabel, NSView(), refreshButton])
        header.spacing = Spacing.small
        header.edgeInsets = NSEdgeInsets(top: Spacing.tight, left: Spacing.gutter, bottom: Spacing.tight, right: Spacing.gutter)
        header.heightAnchor.constraint(equalToConstant: 32).isActive = true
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

    @objc private func detailTabChanged() {
        selectDetailTab(detailTabs.selectedSegment)
    }

    private func selectDetailTab(_ index: Int) {
        detailTabs.selectedSegment = index
        for (paneIndex, pane) in detailPanes.enumerated() {
            pane.isHidden = paneIndex != index
        }
        if index == 1 { changes.sizeColumnToFit() }
        if index == 2 { fileTree.loadIfNeeded() }
    }

    // MARK: - 狀態

    private func showDetailMessage(_ message: String) {
        commitDetail.showMessage(message)
        changes.showMessage(message)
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
