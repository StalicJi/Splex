import AppKit

/// 無框的圖示按鈕：外框就是約束給的大小，落在整數點上。窗格標題列與主視窗標題列右側共用。
///
/// NSButton 預設的 alignment 內距跟著符號「未套用字級」的原始尺寸算，帶 0.5pt 的零頭，
/// 每顆按鈕的實際外框與位置都不同（20.5×18、20×25…）。Retina 上半點剛好是一個像素看不出來；
/// 1x 外接螢幕上半點落在像素中間，每顆圖示被糊開、偏移的量不同，看起來比例跑掉。
final class PixelAlignedIconButton: NSButton {
    /// 設定後，左鍵按下直接交給它處理（例如當場彈出選單），不走按鈕一般的點擊追蹤與 action。
    var onMouseDown: ((NSEvent) -> Void)?

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func mouseDown(with event: NSEvent) {
        guard let onMouseDown, isEnabled else { return super.mouseDown(with: event) }
        onMouseDown(event)
    }
}
