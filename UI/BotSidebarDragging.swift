import AppKit

@MainActor
final class BotSidebarDrag: NSObject, NSDraggingSource {
    static let type = NSPasteboard.PasteboardType("dev.splex.bot-sidebar-item")
    weak var sidebar: BotSidebarView?
    let item: BotSelection
    let topLevel: [BotSelection]
    let blocks: [BotSelection: [BotSidebarRow]]
    var block: [BotSidebarRow] { blocks[item, default: []] }
    let frame: NSRect
    let pasteboardItem = NSPasteboardItem()
    var before: BotSelection?
    var location: NSPoint?
    var scrolling: Timer?
    weak var focusBeforeHiding: NSView?

    init(sidebar: BotSidebarView, item: BotSelection, blocks: [BotSelection: [BotSidebarRow]], frame: NSRect) {
        self.sidebar = sidebar
        self.item = item
        topLevel = sidebar.movableTopLevel
        self.blocks = blocks
        self.frame = frame
        super.init()
        pasteboardItem.setString(item.uuid.uuidString, forType: Self.type)
    }

    isolated deinit { scrolling?.invalidate() }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        operationMask(for: context)
    }

    func operationMask(for context: NSDraggingContext) -> NSDragOperation { context == .withinApplication ? .move : [] }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        sidebar?.finishDrag(self)
    }
}

@MainActor
final class BotSidebarDropGap: NSView {
    private lazy var gapHeight = heightAnchor.constraint(equalToConstant: 0)
    private lazy var gapWidth = widthAnchor.constraint(equalToConstant: 0)

    func size(to size: NSSize) {
        gapHeight.constant = size.height
        gapWidth.constant = size.width
        NSLayoutConstraint.activate([gapHeight, gapWidth])
    }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.hover.setFill()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        path.fill()
        NSColor.separatorColor.setStroke()
        path.stroke()
    }
}

extension BotSidebarView {
    func startDrag(_ item: BotSelection, event: NSEvent) {
        guard let drag = makeDrag(item) else { return }
        let image = NSImage(size: drag.frame.size)
        if let bitmap = rows.bitmapImageRepForCachingDisplay(in: drag.frame) {
            rows.cacheDisplay(in: drag.frame, to: bitmap)
            image.addRepresentation(bitmap)
        }
        let draggingItem = NSDraggingItem(pasteboardWriter: drag.pasteboardItem)
        draggingItem.setDraggingFrame(drag.frame, contents: image)
        if let beginDragSession {
            beginDragSession(drag, draggingItem, event)
        } else {
            rows.beginDraggingSession(with: [draggingItem], event: event, source: drag)
        }
    }

    func makeDrag(_ item: BotSelection) -> BotSidebarDrag? {
        guard drag == nil, movableTopLevel.contains(item) else { return nil }
        (window?.contentView ?? self).layoutSubtreeIfNeeded()
        let blocks = Dictionary(grouping: rows.arrangedSubviews.compactMap { $0 as? BotSidebarRow }) {
            $0.entry.parentSelection ?? $0.entry.selection
        }
        guard let frame = blockFrame(blocks[item, default: []], in: rows) else { return nil }
        let source = BotSidebarDrag(sidebar: self, item: item, blocks: blocks, frame: frame)
        drag = source
        return source
    }

    private func blockFrame(_ block: [BotSidebarRow], in view: NSView) -> NSRect? {
        guard let first = block.first, let last = block.last else { return nil }
        return first.convert(first.bounds, to: view).union(last.convert(last.bounds, to: view))
    }

    private func accepts(_ sender: any NSDraggingInfo) -> Bool {
        guard let drag, (sender.draggingSource as? BotSidebarDrag) === drag,
              sender.draggingSourceOperationMask.contains(.move) else { return false }
        return sender.draggingPasteboard.string(forType: BotSidebarDrag.type) == drag.item.uuid.uuidString
    }

    func updateDrop(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let drag, accepts(sender), positionGap(at: sender.draggingLocation, for: drag) else {
            leaveDrop()
            return []
        }
        drag.location = sender.draggingLocation
        if drag.scrolling == nil {
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrollDuringDrag() }
            }
            drag.scrolling = timer
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
        }
        return .move
    }

    private func positionGap(at location: NSPoint, for drag: BotSidebarDrag) -> Bool {
        let clip = scroll.contentView
        guard let document = scroll.documentView, clip.bounds.contains(clip.convert(location, from: nil)) else { return false }
        let point = document.convert(location, from: nil)
        if drag.blocks.contains(where: { $0.key.isDiscussion && blockFrame($0.value, in: document)?.contains(point) == true }) {
            return false
        }
        if dropGap.superview != nil, dropGap.convert(dropGap.bounds, to: document).contains(point) { return true }

        // 以可見整組的中線判斷，展開的成員共用同一個落點。
        let before = drag.topLevel.first { item in
            guard item != drag.item, let frame = blockFrame(drag.blocks[item, default: []], in: document) else { return false }
            return point.y < frame.midY
        }
        if dropGap.superview == nil || drag.before != before {
            if dropGap.superview == nil, let responder = window?.firstResponder as? NSView,
               drag.block.contains(where: { responder.isDescendant(of: $0) }) {
                drag.focusBeforeHiding = responder
            }
            dropGap.removeFromSuperview()
            drag.before = before
            drag.block.forEach { $0.isHidden = true }
            let index = before.flatMap { drag.blocks[$0]?.first }.flatMap { rows.arrangedSubviews.firstIndex(of: $0) }
            rows.insertArrangedSubview(dropGap, at: index ?? rows.arrangedSubviews.count)
            dropGap.size(to: drag.frame.size)
            (window?.contentView ?? self).layoutSubtreeIfNeeded()
        }
        return true
    }

    private func scrollDuringDrag() {
        guard let drag, let location = drag.location else { return }
        let clip = scroll.contentView
        let y = clip.convert(location, from: nil).y
        let edge: CGFloat = 20
        let delta = max(0, y - clip.bounds.maxY + edge) - max(0, clip.bounds.minY + edge - y)
        guard delta != 0 else { return }
        let next = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: delta / 3)).origin
        guard next != clip.bounds.origin else { return }
        clip.scroll(to: next)
        scroll.reflectScrolledClipView(clip)
        _ = positionGap(at: location, for: drag)
    }

    func leaveDrop() {
        guard let drag else { return }
        clearDrop(drag)
        restoreFocus(drag)
    }

    private func clearDrop(_ drag: BotSidebarDrag) {
        if let window, window.firstResponder !== window { drag.focusBeforeHiding = nil }
        drag.scrolling?.invalidate()
        drag.scrolling = nil
        drag.location = nil
        dropGap.removeFromSuperview()
        drag.block.forEach { $0.isHidden = false }
    }

    private func restoreFocus(_ drag: BotSidebarDrag) {
        defer { drag.focusBeforeHiding = nil }
        // 列被隱藏時 AppKit 把焦點交回視窗。已有其他回應者時保留使用者的焦點。
        guard let window, window.firstResponder === window, window.attachedSheet == nil,
              let responder = drag.focusBeforeHiding, responder.window === window,
              !responder.isHiddenOrHasHiddenAncestor else { return }
        window.makeFirstResponder(responder)
    }

    func completeDrop(_ sender: any NSDraggingInfo) -> Bool {
        guard let drag, accepts(sender), positionGap(at: sender.draggingLocation, for: drag) else { return false }
        let others = drag.topLevel.filter { $0 != drag.item }
        let originalNext = drag.topLevel.drop(while: { $0 != drag.item }).dropFirst().first
        let candidates = drag.before.map { anchor in Array(others.drop(while: { $0 != anchor })) } ?? []
        clearDrop(drag)
        self.drag = nil
        let accepted = drag.before == originalNext || onMove?(drag.item, candidates) == true
        applyDeferredEntries()
        restoreFocus(drag)
        return accepted
    }

    func finishDrag(_ drag: BotSidebarDrag) {
        guard self.drag === drag else { return }
        clearDrop(drag)
        self.drag = nil
        applyDeferredEntries()
        restoreFocus(drag)
    }
}
