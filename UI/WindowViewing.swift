import AppKit

/// 使用者是否正在看著 Splex 的主視窗：決定終端機的提示要不要記成「需要注意」、要不要送系統通知。
///
/// 只看 `NSApp.isActive` 不夠：按 ⌘M 縮小視窗後 App 通常仍在前景，使用者卻已經看不到終端機。
/// 所以還要求視窗沒有縮小、確實有一部分在畫面上（沒被其他視窗完全蓋住、不在別的桌面）。
@MainActor
enum WindowViewing {
    static func isUserViewing(_ window: NSWindow?, appIsActive: Bool = NSApp.isActive) -> Bool {
        guard appIsActive, let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }
}
