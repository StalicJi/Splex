import AppKit

/// 無框的圖示按鈕：外框就是約束給的大小，落在整數點上。窗格標題列與主視窗標題列右側共用。
///
/// NSButton 預設的 alignment 內距跟著符號「未套用字級」的原始尺寸算，帶 0.5pt 的零頭，
/// 每顆按鈕的實際外框與位置都不同（20.5×18、20×25…）。Retina 上半點剛好是一個像素看不出來；
/// 1x 外接螢幕上半點落在像素中間，每顆圖示被糊開、偏移的量不同，看起來比例跑掉。
///
/// 不要換成自訂的 NSButtonCell（2026-11-22 試過，為了讓符號對齊像素）：macOS 26 會改走手勢辨識的點擊追蹤，
/// action 在這次點擊還沒處理完時就送出，action 裡彈出的選單把同一下點擊當成點在選單外面，一開就關。
final class PixelAlignedIconButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
}
