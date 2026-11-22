import AppKit

/// 無框的圖示按鈕：外框就是約束給的大小，符號畫在對齊像素的正中央。窗格標題列與主視窗標題列右側共用。
///
/// NSButton 預設的 alignment 內距跟著符號「未套用字級」的原始尺寸算，帶 0.5pt 的零頭，
/// 每顆按鈕的實際外框與位置都不同（20.5×18、20×25…）。Retina 上半點剛好是一個像素看不出來；
/// 1x 外接螢幕上半點落在像素中間，每顆圖示被糊開、偏移的量不同，看起來比例跑掉。
final class PixelAlignedIconButton: NSButton {
    override class var cellClass: AnyClass? {
        get { PixelAlignedImageCell.self }
        set {}
    }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    /// `size` 的符號在 `bounds` 正中央、對齊 `scale` 倍螢幕像素的位置；不縮放符號。
    static func imageRect(for size: NSSize, in bounds: NSRect, scale: CGFloat) -> NSRect {
        func aligned(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        return NSRect(
            x: aligned(bounds.midX - size.width / 2), y: aligned(bounds.midY - size.height / 2),
            width: size.width, height: size.height)
    }

    private final class PixelAlignedImageCell: NSButtonCell {
        override func drawImage(_ image: NSImage, withFrame frame: NSRect, in controlView: NSView) {
            // 以實際繪製目標的像素倍率為準（視窗換到另一個螢幕時跟著變），拿不到才用視窗的。
            let deviceScale = NSGraphicsContext.current.map { abs($0.cgContext.userSpaceToDeviceSpaceTransform.a) }
            let scale = deviceScale.flatMap { $0 > 0 ? $0 : nil } ?? controlView.window?.backingScaleFactor ?? 2
            let rect = PixelAlignedIconButton.imageRect(for: image.size, in: controlView.bounds, scale: scale)
            super.drawImage(image, withFrame: rect, in: controlView)
        }
    }
}
