import AppKit

/// File Tree 分頁：左邊是 commit 當下的檔案樹（展開資料夾時才讀那一層），右邊是選取檔案的內容。
@MainActor
final class GitFileTreePane: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let view = NSView()

    /// 檔案樹的節點；`children` 為 nil 表示還沒讀取。
    private final class Node {
        let entry: GitTreeEntry?
        var children: [Node]?
        var isLoading = false

        init(entry: GitTreeEntry?) {
            self.entry = entry
        }
    }

    private let outline = NSOutlineView()
    private let contentPane = GitTextPane(wraps: false)
    private let contentRequest = LatestRequest()
    private var root = Node(entry: nil)
    private var repository: GitRepository?
    private var sha: String?
    /// 每次換 commit 加一，換掉之後才回來的資料夾內容直接丟掉。
    private var generation = 0

    override init() {
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = GitStyle.rowHeight
        // 欄位在 scroll view 還沒有大小時建立，要給初始寬度並只調整最後一欄，否則會停在十幾點寬看不到檔名。
        column.width = 260
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        if #available(macOS 11.0, *) { outline.style = .fullWidth }
        outline.dataSource = self
        outline.delegate = self
        outline.backgroundColor = MainWindowSurface.textPanel
        outline.setAccessibilityLabel("檔案樹")
        let outlineScroll = NSScrollView()
        outlineScroll.documentView = outline
        outlineScroll.backgroundColor = MainWindowSurface.textPanel
        outlineScroll.hasVerticalScroller = true
        outlineScroll.borderType = .noBorder

        contentPane.textView.font = GitStyle.code
        contentPane.textView.setAccessibilityLabel("檔案內容")
        layoutSideBySide(in: view, leading: outlineScroll, trailing: contentPane.scrollView)
    }

    /// 換成另一個 commit 的檔案樹；真正讀取等到分頁顯示時（`loadIfNeeded`）才做。
    func show(sha: String?, repository: GitRepository?) {
        guard sha != self.sha else { return }
        generation += 1
        self.sha = sha
        self.repository = repository
        root = Node(entry: nil)
        contentRequest.cancel()
        outline.reloadData()
        contentPane.showMessage(sha == nil ? "" : "選取檔案以檢視內容。")
    }

    func loadIfNeeded() {
        sizeColumnToFit()
        if root.children == nil { load(root) }
    }

    /// 分頁隱藏時 outline 寬度是 0，欄寬要在顯示後才能算對。
    func sizeColumnToFit() {
        view.layoutSubtreeIfNeeded()
        outline.sizeLastColumnToFit()
    }

    private func load(_ node: Node) {
        guard let repository, let sha, !node.isLoading else { return }
        node.isLoading = true
        let directory = node.entry?.path ?? ""
        let generation = generation
        Task { @MainActor [weak self] in
            let result: Result<[GitTreeEntry], Error>
            do {
                result = .success(try await repository.tree(sha: sha, directory: directory))
            } catch {
                result = .failure(error)
            }
            guard let self, self.generation == generation else { return }
            node.isLoading = false
            switch result {
            case .success(let entries):
                node.children = entries.map { Node(entry: $0) }
            case .failure(let error):
                node.children = []
                self.contentPane.showMessage(GitStyle.message(for: error))
            }
            self.outline.reloadItem(node === self.root ? nil : node, reloadChildren: true)
            self.outline.sizeLastColumnToFit()
        }
    }

    // MARK: - NSOutlineViewDataSource / NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        node(item).children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        node(item).children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        node(item).entry?.kind == .directory
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node, node.children == nil else { return }
        load(node)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let entry = node(item).entry else { return nil }
        let symbol = switch entry.kind {
        case .directory: "folder"
        case .file: "doc"
        case .submodule: "shippingbox"
        }
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = entry.kind == .directory ? TechAccent.color : .secondaryLabelColor
        let name = NSTextField(labelWithString: entry.kind == .submodule ? "\(entry.name)（submodule）" : entry.name)
        name.font = Typography.text
        name.lineBreakMode = .byTruncatingMiddle
        let stack = NSStackView(views: [icon, name])
        stack.spacing = Spacing.tight
        let cell = NSTableCellView()
        cell.textField = name
        cell.imageView = icon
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
        guard let node = outline.item(atRow: outline.selectedRow) as? Node, let entry = node.entry,
              entry.kind == .file, let repository, let sha
        else { return }
        contentPane.showMessage("讀取中…")
        contentRequest.start({ try await repository.fileContent(sha: sha, path: entry.path) }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.text(let text)):
                self.contentPane.show(NSAttributedString(string: text, attributes: [
                    .font: GitStyle.code, .foregroundColor: NSColor.labelColor,
                ]))
            case .success(.binary):
                self.contentPane.showMessage("二進位檔案，不顯示內容。")
            case .success(.tooLarge(let bytes)):
                let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                self.contentPane.showMessage("檔案過大（\(size)），不顯示內容。")
            case .failure(let error):
                self.contentPane.showMessage(GitStyle.message(for: error))
            }
        }
    }

    private func node(_ item: Any?) -> Node {
        (item as? Node) ?? root
    }
}
