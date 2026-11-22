import AppKit

/// 標題列右側的圖示按鈕，相鄰兩顆的中心相距 `pitch`。
///
/// 系統的圖示工具列項目一顆固定佔 36pt，四顆排在一起太鬆（使用者 2026-11-22 決定收緊到 28pt），
/// 所以改用自己的按鈕當 view，放進同一個 `NSToolbarItemGroup`（單獨的項目仍會被撐到 36pt）。
/// 群組在每個 view 之間固定再留 `systemGap`，按鈕寬度是兩者相減。對外仍是一般的 `NSToolbarItem`：`image`、`isEnabled`、
/// `toolTip`、`label`、`action` 照舊設定；按下時以 item 本身當 sender 送出 action，
/// 呼叫端判斷「從工具列點的」（`sender is NSToolbarItem`）的邏輯不用改。
final class CompactToolbarItem: NSToolbarItem {
    static let pitch: CGFloat = 28
    /// 群組在相鄰 view 之間自己加的間隔（macOS 26 實測）。
    private static let systemGap: CGFloat = 8
    static let buttonWidth = pitch - systemGap

    // 一般 NSButton 的外框會跟著符號原始尺寸多出 0.5pt 零頭（鈴鐺變 28.5），改用對齊像素的按鈕。
    private let button = PixelAlignedIconButton()

    override init(itemIdentifier: NSToolbarItem.Identifier) {
        super.init(itemIdentifier: itemIdentifier)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = #selector(buttonPressed(_:))
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Self.buttonWidth),
            button.heightAnchor.constraint(equalToConstant: Self.pitch),
        ])
        view = button
        // 不加邊框，macOS 26 才不會替它畫膠囊形的 glass 背景。
        isBordered = false
    }

    override var image: NSImage? {
        get { button.image }
        set { button.image = newValue }
    }

    override var isEnabled: Bool {
        didSet { button.isEnabled = isEnabled }
    }

    override var toolTip: String? {
        didSet { button.toolTip = toolTip }
    }

    override var label: String {
        didSet { button.setAccessibilityLabel(label) }
    }

    // 有 view 的工具列項目會把 action／target 轉設到 view 上，按鈕就直接把 action 送給 window controller，
    // sender 變成按鈕。這裡自己保存，不讓它轉設，按鈕一律經 `buttonPressed` 以 item 當 sender 送出。
    private var storedAction: Selector?
    private weak var storedTarget: AnyObject?

    override var action: Selector? {
        get { storedAction }
        set { storedAction = newValue }
    }

    override var target: AnyObject? {
        get { storedTarget }
        set { storedTarget = newValue }
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        guard let action else { return }
        if let target {
            NSApp.sendAction(action, to: target, from: self)
        } else if let responder = button.window?.firstResponder ?? button.window {
            // target 為 nil 時沿按鈕所在視窗的 responder chain 找人接（視窗之後是 window controller）；
            // 不用 NSApp.sendAction，它找的是 key window，視窗不是 key 時會送錯對象。
            responder.tryToPerform(action, with: self)
        }
    }
}
