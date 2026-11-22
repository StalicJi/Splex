import AppKit

extension NSToolbar {
    /// 工具列項目，群組（例如右側四顆按鈕）展開成各自的子項目，順序照畫面由左到右。
    var flattenedItems: [NSToolbarItem] {
        items.flatMap { ($0 as? NSToolbarItemGroup).map(\.subitems) ?? [$0] }
    }
}
