import AppKit

/// 包住 `GhosttySurfaceView` 的容器，是放進版面的終端機 View。
///
/// libghostty 會把 surface 設成 layer-hosting View（先設 `layer` 再設 `wantsLayer`），
/// 這種 View 的子 View 不會顯示，所以要和終端機疊在一起的 UI（搜尋列）改放在這個容器裡。
/// 容器本身不接受鍵盤焦點，焦點一律交給 surface 或搜尋框。
///
/// surface 與搜尋列的 `nextResponder` 都是容器，所以搜尋指令放在容器上：
/// 焦點在終端機或搜尋框時，選單的搜尋指令都會沿 responder chain 送到這裡。
@MainActor
final class GhosttyTerminalContainerView: NSView, TerminalSearchPresenting, NSUserInterfaceValidations {
    let surfaceView: GhosttySurfaceView
    /// 第一次 showSearch 時建立，之後隱藏／顯示重用。
    private(set) var searchBar: TerminalSearchBar?

    private let search: TerminalSearchController

    override var acceptsFirstResponder: Bool { false }
    override var isFlipped: Bool { false }

    init(surfaceView: GhosttySurfaceView, search: TerminalSearchController) {
        self.surfaceView = surfaceView
        self.search = search
        super.init(frame: surfaceView.frame)
        wantsLayer = true
        surfaceView.frame = bounds
        surfaceView.autoresizingMask = [.width, .height]
        addSubview(surfaceView)
        search.presenter = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GhosttyTerminalContainerView 不支援從 Interface Builder 建立")
    }

    // MARK: - 版面

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        surfaceView.frame = bounds
        guard let searchBar else { return }
        // 窗格比搜尋列窄時縮成「窗格寬度減左右內距」，只縮輸入框，計數與按鈕不縮。
        let width = max(0, min(TerminalSearchBar.preferredWidth, bounds.width - 2 * Spacing.gutter))
        let height = searchBar.fittingSize.height
        searchBar.frame = NSRect(
            x: bounds.maxX - Spacing.gutter - width,
            y: bounds.maxY - Spacing.gutter - height,
            width: width,
            height: height)
    }

    // MARK: - TerminalSearchPresenting

    func showSearch(_ state: TerminalSearchState) {
        let bar = searchBar ?? makeSearchBar()
        bar.update(with: state)
        if bar.isHidden {
            bar.isHidden = false
            needsLayout = true
        }
    }

    func focusSearchField() {
        searchBar?.focusField()
    }

    func hideSearch() {
        guard let searchBar, !searchBar.isHidden else { return }
        // 焦點原本在搜尋列裡才還給終端機；在別處（例如 Sidebar）就不搶。
        if isFocusInside(searchBar) {
            window?.makeFirstResponder(surfaceView)
        }
        searchBar.isHidden = true
    }

    // MARK: - 搜尋指令（編輯 > 尋找）

    @objc func startSearch(_ sender: Any?) {
        surfaceView.performBindingAction("start_search")
    }

    @objc func findNext(_ sender: Any?) {
        search.next()
    }

    @objc func findPrevious(_ sender: Any?) {
        search.previous()
    }

    @objc func searchSelection(_ sender: Any?) {
        surfaceView.performBindingAction("search_selection")
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(startSearch(_:)):
            return surfaceView.hasSurface
        case #selector(findNext(_:)):
            return search.state?.canGoOlder == true
        case #selector(findPrevious(_:)):
            return search.state?.canGoNewer == true
        case #selector(searchSelection(_:)):
            return surfaceView.hasSelection
        default:
            return item.action.map(responds(to:)) ?? false
        }
    }

    // MARK: - 私有輔助

    private func makeSearchBar() -> TerminalSearchBar {
        let bar = TerminalSearchBar(controller: search)
        bar.onRequestTerminalFocus = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.surfaceView)
        }
        // 輸入框取得焦點視同這個窗格取得焦點，沿用 surface 的通知讓上層切換作用中窗格、清除「需要注意」。
        bar.onFieldFocus = { [weak self] in self?.surfaceView.onBecomeFirstResponder?() }
        addSubview(bar, positioned: .above, relativeTo: surfaceView)
        searchBar = bar
        needsLayout = true
        return bar
    }

    /// 編輯中的 first responder 是 field editor，它是輸入框的子 View，所以用 isDescendant 判斷。
    private func isFocusInside(_ view: NSView) -> Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }
}
