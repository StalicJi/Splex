import AppKit

/// 包住 `GhosttySurfaceView` 的容器，是放進版面的終端機 View。
///
/// libghostty 會把 surface 設成 layer-hosting View（先設 `layer` 再設 `wantsLayer`），
/// 這種 View 的子 View 不會顯示，所以要和終端機疊在一起的 UI 要放在這個容器裡。
/// 容器本身不接受鍵盤焦點，焦點一律交給 surface。
///
/// surface 的 `nextResponder` 是容器，所以搜尋指令放在容器上：焦點在終端機時，選單的搜尋指令沿 responder chain 送到這裡；
/// 焦點在標題列的搜尋框時，由 `TerminalSearchBar` 轉送過來（見 `TerminalSearchTarget.commandResponder`）。
@MainActor
final class GhosttyTerminalContainerView: NSView, NSUserInterfaceValidations {
    let surfaceView: GhosttySurfaceView

    private let search: TerminalSearchController
    var onOpenLink: ((TerminalLink) -> Void)?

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

    @objc func openContextLink(_ sender: NSMenuItem) {
        guard let link = sender.representedObject as? TerminalLink else { return }
        onOpenLink?(link)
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
}
