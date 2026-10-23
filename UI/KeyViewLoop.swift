import AppKit

/// 加入 `KeyViewLoop` 的 View：覆寫 `nextKeyView`／`previousKeyView`，先問 loop，loop 沒意見時照 AppKit 排的順序。
@MainActor
protocol KeyViewLoopMember: NSView {
    var keyViewLoop: KeyViewLoop? { get set }
}

/// 一組 View 都在畫面上時，Tab／⇧Tab 只在它們之間依序循環；有任何一個不在畫面上時照 AppKit 排的順序走。
///
/// 不直接設定 `nextKeyView`，原因有二：視窗第一次顯示時 AppKit 會依位置重算整個視窗的順序、蓋掉設定；
/// 而且元件隱藏時，封閉的 loop 會截斷整個視窗的 Tab 鏈（指進 loop 的 View 再也走不出來）。
@MainActor
final class KeyViewLoop {
    private let members: [any KeyViewLoopMember]

    /// 成員依 Tab 的順序排列；成員只弱參照這個 loop，由建立者持有。
    init(_ members: [any KeyViewLoopMember]) {
        self.members = members
        for member in members { member.keyViewLoop = self }
    }

    func next(after view: NSView) -> NSView? {
        neighbor(of: view, offset: 1)
    }

    func previous(before view: NSView) -> NSView? {
        neighbor(of: view, offset: -1)
    }

    private func neighbor(of view: NSView, offset: Int) -> NSView? {
        guard isOnScreen, let index = members.firstIndex(where: { $0 === view }) else { return nil }
        return members[(index + offset + members.count) % members.count]
    }

    private var isOnScreen: Bool {
        members.allSatisfy { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
    }
}
