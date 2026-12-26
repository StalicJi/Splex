import AppKit

/// 主視窗可在建立時指定對比模式。未指定時，各元件讀取系統設定。
@MainActor
final class ChromeWindow: NSWindow {
    var contrastOverride: Bool?
}

/// 全高度側欄在安全區內使用 panel 色，延伸到標題列下的部分使用 titlebar 色。
@MainActor
final class ChromePanelView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.titlebar.setFill()
        dirtyRect.intersection(bounds).fill()
        Chrome.panel.setFill()
        NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width,
               height: bounds.height - safeAreaInsets.top).intersection(dirtyRect).fill()
    }
}

@MainActor
final class ChromeSplitView: NSSplitView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        redrawChromeWhenContrastChanges()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ChromeSplitView 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.titlebar.setFill()
        dirtyRect.intersection(bounds).fill()
        super.draw(dirtyRect)
    }

    override func drawDivider(in rect: NSRect) {
        Chrome.hairline(increasesContrast: chromeIncreasesContrast).setFill()
        rect.fill()
    }
}

@MainActor
final class ChromeStatusBar: NSStackView {
    override func draw(_ dirtyRect: NSRect) {
        Chrome.statusBar.setFill()
        dirtyRect.intersection(bounds).fill()
        super.draw(dirtyRect)
    }
}

@MainActor
final class ChromeRuleView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        redrawChromeWhenContrastChanges()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ChromeRuleView 不支援從 Interface Builder 建立")
    }

    override func draw(_ dirtyRect: NSRect) {
        Chrome.hairline(increasesContrast: chromeIncreasesContrast).setFill()
        dirtyRect.intersection(bounds).fill()
    }
}

extension NSView {
    var chromeIncreasesContrast: Bool {
        (window as? ChromeWindow)?.contrastOverride ?? Chrome.increasesContrast
    }

    func redrawChromeWhenContrastChanges() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(chromeContrastDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @objc private func chromeContrastDidChange() {
        needsDisplay = true
    }
}
