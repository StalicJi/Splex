import AppKit

/// 一個 Pane 要顯示的內容。
enum PaneContent {
    /// 執行中的終端機。
    case live(SessionID, TerminalSession)
    /// Session 尚未啟動或已結束，顯示提示與「重新啟動」按鈕。
    case stopped(SessionMetadata?)
}

/// 顯示目前 Tab 的所有 Pane 與分隔線。
///
/// 所有終端機 View 都是這個容器的直接子 View（扁平排版）：切換 Workspace 或 Tab 時只切換顯示與否、
/// 調整 frame，不會把 View 移到別的父 View。這樣 Shell 不受影響，焦點與輸入法狀態也不會遺失。
/// 不在畫面上的終端機會設定 `isVisible = false`，讓引擎暫停繪製。
@MainActor
final class TerminalAreaView: NSView {
    static let dividerThickness: CGFloat = 1

    var onDividerDrag: ((SplitTree.Path, Double) -> Void)?
    var onRestartPane: ((PaneID) -> Void)?

    private var hostedSessions: [SessionID: TerminalSession] = [:]
    private var placeholders: [PaneID: SessionPlaceholderView] = [:]
    private var dividerViews: [SplitDividerView] = []
    private var unfocusedOverlays: [PaneID: UnfocusedPaneOverlayView] = [:]
    private let activePaneBorder = PaneBorderView()
    private var displayed: (layout: SplitTree, panes: [PaneID: PaneContent], activePane: PaneID)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TerminalAreaView 不支援從 Interface Builder 建立")
    }

    /// 顯示指定的版面；layout 為 nil 表示目前沒有 Tab。
    /// `isLive` 用來找出已結束的終端機，把它們的 View 移除。
    func display(
        layout: SplitTree?,
        panes: [PaneID: PaneContent],
        activePane: PaneID?,
        isLive: (SessionID) -> Bool
    ) {
        removeEndedSessions(isLive: isLive)
        if let layout, let activePane {
            displayed = (layout, panes, activePane)
        } else {
            displayed = nil
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// 目前覆蓋變暗顏色的 Pane。
    var dimmedPanes: Set<PaneID> { Set(unfocusedOverlays.keys) }

    /// 目前作用中 Pane 的終端機 View（用來設定鍵盤焦點）。
    var activeTerminalView: NSView? {
        guard let displayed, case .live(_, let session)? = displayed.panes[displayed.activePane] else { return nil }
        return session.view
    }

    override func layout() {
        super.layout()
        let visibleSessions = layoutDisplayedPanes()
        for (sessionID, session) in hostedSessions where !visibleSessions.contains(sessionID) {
            session.view.isHidden = true
            session.isVisible = false
        }
    }

    // MARK: - 私有輔助

    /// 擺放目前 Tab 的 Pane 與分隔線，回傳畫面上可見的 Session。
    private func layoutDisplayedPanes() -> Set<SessionID> {
        dividerViews.forEach { $0.removeFromSuperview() }
        dividerViews.removeAll()
        guard let displayed else {
            placeholders.values.forEach { $0.removeFromSuperview() }
            placeholders.removeAll()
            updateUnfocusedOverlays(frames: [:], panes: [:], activePane: nil)
            activePaneBorder.removeFromSuperview()
            return []
        }

        let layout = displayed.layout.layout(in: bounds, dividerThickness: Self.dividerThickness)
        var visibleSessions = Set<SessionID>()
        var visiblePlaceholders = Set<PaneID>()

        for (pane, frame) in layout.paneFrames {
            switch displayed.panes[pane] ?? .stopped(nil) {
            case .live(let sessionID, let session):
                host(session, as: sessionID)
                session.view.frame = frame
                session.view.isHidden = false
                session.isVisible = true
                visibleSessions.insert(sessionID)
            case .stopped(let metadata):
                let placeholder = placeholders[pane] ?? makePlaceholder(for: pane)
                placeholder.update(metadata: metadata)
                placeholder.frame = frame
                visiblePlaceholders.insert(pane)
            }
        }
        for (pane, placeholder) in placeholders where !visiblePlaceholders.contains(pane) {
            placeholder.removeFromSuperview()
            placeholders.removeValue(forKey: pane)
        }

        for divider in layout.dividers {
            let view = SplitDividerView(divider: divider)
            view.onDrag = { [weak self] path, ratio in self?.onDividerDrag?(path, ratio) }
            addSubview(view)
            dividerViews.append(view)
        }
        updateUnfocusedOverlays(frames: layout.paneFrames, panes: displayed.panes, activePane: displayed.activePane)
        updateActivePaneBorder(frame: layout.paneFrames[displayed.activePane], paneCount: layout.paneFrames.count)
        return visibleSessions
    }

    private func host(_ session: TerminalSession, as sessionID: SessionID) {
        guard hostedSessions[sessionID] == nil else { return }
        hostedSessions[sessionID] = session
        addSubview(session.view)
    }

    private func removeEndedSessions(isLive: (SessionID) -> Bool) {
        for (sessionID, session) in hostedSessions where !isLive(sessionID) {
            session.view.removeFromSuperview()
            hostedSessions.removeValue(forKey: sessionID)
        }
    }

    private func makePlaceholder(for pane: PaneID) -> SessionPlaceholderView {
        let placeholder = SessionPlaceholderView()
        placeholder.onRestart = { [weak self] in self?.onRestartPane?(pane) }
        addSubview(placeholder)
        placeholders[pane] = placeholder
        return placeholder
    }

    /// 有多個 Pane 時，在非作用中的終端機上覆蓋半透明顏色（Ghostty 的 `unfocused-split-opacity`）。
    private func updateUnfocusedOverlays(frames: [PaneID: CGRect], panes: [PaneID: PaneContent], activePane: PaneID?) {
        var shown = Set<PaneID>()
        if frames.count > 1 {
            for (pane, frame) in frames where pane != activePane {
                guard case .live(_, let session)? = panes[pane], let color = session.unfocusedPaneOverlay else {
                    continue
                }
                let overlay = unfocusedOverlays[pane] ?? UnfocusedPaneOverlayView()
                unfocusedOverlays[pane] = overlay
                overlay.layer?.backgroundColor = color.cgColor
                overlay.frame = frame
                addSubview(overlay, positioned: .above, relativeTo: session.view)
                shown.insert(pane)
            }
        }
        for (pane, overlay) in unfocusedOverlays where !shown.contains(pane) {
            overlay.removeFromSuperview()
            unfocusedOverlays.removeValue(forKey: pane)
        }
    }

    /// 有多個 Pane 時，以外框標示作用中的 Pane。
    private func updateActivePaneBorder(frame: CGRect?, paneCount: Int) {
        guard let frame, paneCount > 1 else {
            activePaneBorder.removeFromSuperview()
            return
        }
        activePaneBorder.frame = frame
        addSubview(activePaneBorder, positioned: .above, relativeTo: nil)
    }
}

/// 作用中 Pane 的外框；不攔截滑鼠事件。
private final class PaneBorderView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PaneBorderView 不支援從 Interface Builder 建立")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 非作用中窗格的變暗覆蓋層；不攔截滑鼠事件，點擊仍會讓下方的終端機取得焦點。
private final class UnfocusedPaneOverlayView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("UnfocusedPaneOverlayView 不支援從 Interface Builder 建立")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 可拖曳的分隔線，拖曳時回報新的分割比例。
@MainActor
final class SplitDividerView: NSView {
    var onDrag: ((SplitTree.Path, Double) -> Void)?
    private let divider: SplitLayout.Divider

    /// 實際可拖曳的範圍比 1pt 的線寬，方便滑鼠抓取。
    private static let grabOutset: CGFloat = 3

    init(divider: SplitLayout.Divider) {
        self.divider = divider
        let grabFrame = divider.axis == .horizontal
            ? divider.frame.insetBy(dx: -Self.grabOutset, dy: 0)
            : divider.frame.insetBy(dx: 0, dy: -Self.grabOutset)
        super.init(frame: grabFrame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SplitDividerView 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        let line = divider.axis == .horizontal
            ? NSRect(x: Self.grabOutset, y: 0, width: divider.frame.width, height: bounds.height)
            : NSRect(x: 0, y: Self.grabOutset, width: bounds.width, height: divider.frame.height)
        line.fill()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: divider.axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let container = superview else { return }
        let location = container.convert(event.locationInWindow, from: nil)
        onDrag?(divider.path, divider.ratio(forDragLocation: location))
    }
}
