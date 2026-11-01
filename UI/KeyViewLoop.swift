import AppKit

/// 加入 `KeyViewLoop` 的 View：覆寫 `nextValidKeyView`／`previousValidKeyView`，先問 loop，loop 沒意見時照 AppKit 排的順序。
///
/// 不覆寫 `nextKeyView`／`previousKeyView`：AppKit 排順序時用它們維護雙向指標，回傳 loop 的鄰居會讓它存錯；
/// 覆寫 valid 版本，AppKit 存的指標完全不受影響。
@MainActor
protocol KeyViewLoopMember: NSView {
    var keyViewLoop: KeyViewLoop? { get set }
}

/// 一組 View 的 Tab／⇧Tab 只在其中「在畫面上」的 View 之間依序循環，不在畫面上的略過；
/// 一個都不在畫面上、或目前焦點不是其中之一時，照 AppKit 排的順序走。
///
/// 不直接設定或覆寫 `nextKeyView`，原因有二：視窗第一次顯示時 AppKit 會依位置重算整個視窗的順序、蓋掉設定；
/// 而且元件隱藏時，封閉的 loop 會截斷整個視窗的 Tab 鏈（指進 loop 的 View 再也走不出來）。
@MainActor
final class KeyViewLoop {
    /// 每次按 Tab 時才取：「全部」範圍的成員是各檔案區段的 diff，區段增減後自然換成新的。
    private let members: () -> [any KeyViewLoopMember]
    /// 接在成員後面一起循環的 View（例如審閱畫面的簡報面板），依 Tab 的順序。每次按 Tab 時才取，
    /// 外層重建子 View 後自然換成新的；不在畫面上的略過，不影響成員的循環。
    /// 這些 View 要像成員一樣覆寫 `nextValidKeyView`／`previousValidKeyView` 先問這個 loop，否則走不回成員。
    var trailingViews: () -> [NSView] = { [] }

    /// 成員依 Tab 的順序排列；成員只弱參照這個 loop，由建立者持有。
    /// 成員是動態的，建立者要在成員出現時自己設定它的 `keyViewLoop`。
    init(members: @escaping () -> [any KeyViewLoopMember]) {
        self.members = members
    }

    func next(after view: NSView) -> NSView? {
        neighbor(of: view, offset: 1)
    }

    func previous(before view: NSView) -> NSView? {
        neighbor(of: view, offset: -1)
    }

    /// 跳過此刻不能取得焦點的 View（例如 Full Keyboard Access 關閉時的按鈕）。
    private func neighbor(of view: NSView, offset: Int) -> NSView? {
        let order: [NSView] = (members() + trailingViews()).filter(Self.isOnScreen)
        guard let index = order.firstIndex(where: { $0 === view }) else { return nil }
        for distance in 1...order.count {
            let candidate = order[(index + offset * distance + order.count * distance) % order.count]
            if candidate.canBecomeKeyView { return candidate }
        }
        return nil
    }

    private static func isOnScreen(_ view: NSView) -> Bool {
        view.window != nil && !view.isHiddenOrHasHiddenAncestor
    }
}
