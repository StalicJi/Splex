import AppKit

/// 包住 `GhosttySurfaceView` 的容器，是放進版面的終端機 View。
///
/// libghostty 會把 surface 設成 layer-hosting View（先設 `layer` 再設 `wantsLayer`），
/// 這種 View 的子 View 不會顯示，所以要和終端機疊在一起的 UI 改放在這個容器裡。
/// 容器本身不接受鍵盤焦點，焦點一律交給 surface。
@MainActor
final class GhosttyTerminalContainerView: NSView {
    let surfaceView: GhosttySurfaceView

    override var acceptsFirstResponder: Bool { false }
    override var isFlipped: Bool { false }

    init(surfaceView: GhosttySurfaceView) {
        self.surfaceView = surfaceView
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
}
