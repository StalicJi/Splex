import AppKit

/// 把終端機拖到 Sidebar 的 Workspace 上：窗格標題列與 Tab 是拖曳來源，Sidebar 是放開的目標。
///
/// 剪貼簿裡放的是編碼後的 `TerminalTransfer`；只在 Splex 內部有效，拖到其他 App 不會有動作。
extension TerminalTransfer {
    static let pasteboardType = NSPasteboard.PasteboardType("dev.splex.terminal-transfer")
    /// 按住後移動超過這個距離才算拖曳，手抖不會把點一下變成拖曳。
    static let dragThreshold: CGFloat = 4

    /// 從剪貼簿讀回；不是終端機拖曳時為 nil。
    init?(pasteboard: NSPasteboard) {
        guard let data = pasteboard.data(forType: Self.pasteboardType),
              let transfer = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = transfer
    }

    var pasteboardItem: NSPasteboardItem {
        let item = NSPasteboardItem()
        if let data = try? JSONEncoder().encode(self) {
            item.setData(data, forType: Self.pasteboardType)
        }
        return item
    }

    /// 從 `view` 開始拖曳，拖曳圖是 `view` 目前的樣子。
    @MainActor
    func beginDragging(from view: NSView, event: NSEvent, source: NSDraggingSource) {
        let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
        item.setDraggingFrame(view.bounds, contents: view.snapshotImage())
        view.beginDraggingSession(with: [item], event: event, source: source)
    }

    /// 拖曳來源的允許動作：只在 App 內搬移。
    static func sourceOperationMask(for context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    /// 按下到目前的位置是否已經移動到算是拖曳。
    static func isDrag(from start: NSPoint, to current: NSPoint) -> Bool {
        hypot(current.x - start.x, current.y - start.y) >= dragThreshold
    }
}

/// 終端機區域與 Tab 列放開終端機時交給誰處理；目前顯示的 Workspace 由實作端決定。
@MainActor
protocol TerminalDropHandling: AnyObject {
    /// 拖曳經過時詢問，決定要不要顯示預覽、接受放開。
    func canDrop(_ transfer: TerminalTransfer, at destination: TerminalDropDestination) -> Bool
    /// 放開時搬移；成功時回傳 true。
    func drop(_ transfer: TerminalTransfer, at destination: TerminalDropDestination) -> Bool
}

private extension NSView {
    func snapshotImage() -> NSImage {
        let image = NSImage(size: bounds.size)
        guard let representation = bitmapImageRepForCachingDisplay(in: bounds) else { return image }
        cacheDisplay(in: bounds, to: representation)
        image.addRepresentation(representation)
        return image
    }
}
