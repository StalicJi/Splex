import AppKit

/// 多行文字欄（NSTextView）預設把 Tab 當成插入 tab 字元，鍵盤使用者就離不開欄位。
/// 表單裡的短清單欄位改成和單行欄位一樣：Tab／Shift-Tab 移到下一個／上一個欄位（要插入 tab 仍可按 Option-Tab）。
@MainActor
enum TabKeyNavigation {
    /// 給 `NSTextViewDelegate.textView(_:doCommandBy:)` 用；處理了 Tab／Shift-Tab 回 true，其他指令回 false。
    static func moveFocus(from textView: NSTextView, for command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertTab(_:)): textView.window?.selectNextKeyView(nil)
        case #selector(NSResponder.insertBacktab(_:)): textView.window?.selectPreviousKeyView(nil)
        default: return false
        }
        return true
    }
}
