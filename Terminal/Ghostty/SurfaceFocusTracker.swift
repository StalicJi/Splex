/// 決定 surface 是否有焦點所需的狀態。
struct SurfaceFocusInputs: Equatable {
    var isFirstResponder: Bool
    var isWindowKey: Bool
    var isAppActive: Bool

    var isFocused: Bool { isFirstResponder && isWindowKey && isAppActive }
}

/// 記住上次交給 libghostty 的焦點，只在改變時回報。
///
/// 只看 first responder 不夠：切到別的 App 時 first responder 不變，libghostty 就不會送出 \e[O，
/// 開了 focus reporting（\e[?1004h）的程式會以為使用者還在看。
struct SurfaceFocusTracker {
    /// libghostty 新建的 surface 預設就有焦點（Surface.zig 的 `focused = true`），初始值要一致：
    /// 否則在背景建立的 Pane 不會被告知失去焦點，第一次點進去時 libghostty 認為狀態沒變，不送 \e[I。
    private var isFocused = true

    /// 回傳新的焦點狀態；沒有改變時回傳 nil。
    mutating func update(_ inputs: SurfaceFocusInputs) -> Bool? {
        guard inputs.isFocused != isFocused else { return nil }
        isFocused = inputs.isFocused
        return isFocused
    }
}
