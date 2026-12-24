import AppKit

@MainActor
final class QuickJumpPanel: NSPanel, NSWindowDelegate {
    private let resultsView: QuickJumpView
    private let onClose: (QuickJumpTarget?) -> Void
    private var outsideClickMonitor: Any?
    private var isDismissing = false

    init(catalog: QuickJumpCatalog, onClose: @escaping (QuickJumpTarget?) -> Void) {
        resultsView = QuickJumpView(catalog: catalog)
        self.onClose = onClose
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        contentView = resultsView
        title = "快速跳轉"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        delegate = self
        resultsView.onChoose = { [weak self] in self?.dismiss(with: $0) }
        resultsView.onCancel = { [weak self] in self?.dismiss() }
    }

    override var canBecomeKey: Bool { true }

    func present(over parent: NSWindow) {
        appearance = parent.effectiveAppearance
        recenter(in: parent)
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(resultsView.searchField)

        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let windowNumber = event.windowNumber
            let consumed = MainActor.assumeIsolated {
                self?.dismissIfOutside(windowNumber: windowNumber) == true
            }
            return consumed ? nil : event
        }
    }

    func recenter(in parent: NSWindow) {
        guard let content = parent.contentView else { return }
        let rect = parent.convertToScreen(content.convert(content.bounds, to: nil))
        let size = NSSize(width: min(480, rect.width - 2 * Spacing.section),
                          height: min(384, rect.height - 2 * Spacing.section))
        setFrame(NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                        width: size.width, height: size.height).integral, display: true)
    }

    /// 吃掉落在原視窗的第一下點擊，避免關閉面板時同時點到別的窗格或送出終端機滑鼠事件。
    func dismissIfOutside(windowNumber: Int) -> Bool {
        guard windowNumber != self.windowNumber else { return false }
        let clickedParent = windowNumber == parent?.windowNumber
        dismiss()
        return clickedParent
    }

    func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }

    override func cancelOperation(_ sender: Any?) {
        dismiss()
    }

    func dismiss(with target: QuickJumpTarget? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        let parentWindow = parent
        let returnsKeyWindow = isKeyWindow && parentWindow?.isVisible == true
        parentWindow?.removeChildWindow(self)
        orderOut(nil)
        if returnsKeyWindow { parentWindow?.makeKey() }
        onClose(target)
    }

    isolated deinit {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
    }
}
