import AppKit
import GhosttyKit

/// 剪貼簿中的一種表示格式（MIME + 原始資料）。
struct GhosttyClipboardItem: Equatable {
    static let plainTextMime = "text/plain"

    let mime: String
    let data: Data

    var text: String? { String(data: data, encoding: .utf8) }

    static func plainText(_ string: String) -> GhosttyClipboardItem {
        GhosttyClipboardItem(mime: plainTextMime, data: Data(string.utf8))
    }
}

/// libghostty 剪貼簿 C 結構與 NSPasteboard 之間的轉換。
///
/// 第一階段只支援純文字（text/plain）；圖片等其他 MIME 類型回報為不可用。
enum GhosttyClipboard {
    static func pasteboard(for location: ghostty_clipboard_e) -> NSPasteboard? {
        // macOS 沒有 X11 的 selection / primary 剪貼簿，只對應標準剪貼簿。
        location == GHOSTTY_CLIPBOARD_STANDARD ? .general : nil
    }

    static func items(
        from contents: UnsafePointer<ghostty_clipboard_content_s>?,
        count: Int
    ) -> [GhosttyClipboardItem] {
        guard let contents else { return [] }
        return (0..<count).compactMap { index in
            let content = contents[index]
            guard let mime = content.mime else { return nil }
            let data = content.data.map { Data(bytes: $0, count: content.len) } ?? Data()
            return GhosttyClipboardItem(mime: String(cString: mime), data: data)
        }
    }

    /// 從剪貼簿讀出 libghostty 要求的格式；目前只能提供 text/plain。
    static func readItems(from pasteboard: NSPasteboard, requestedMimes: [String]) -> [GhosttyClipboardItem] {
        guard requestedMimes.contains(GhosttyClipboardItem.plainTextMime),
              let string = pasteboard.string(forType: .string) else { return [] }
        return [.plainText(string)]
    }

    static func availableMimes(in pasteboard: NSPasteboard) -> [String] {
        pasteboard.string(forType: .string) == nil ? [] : [GhosttyClipboardItem.plainTextMime]
    }

    static func write(_ items: [GhosttyClipboardItem], to pasteboard: NSPasteboard) {
        guard let text = items.first(where: { $0.mime == GhosttyClipboardItem.plainTextMime })?.text else {
            return
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// 將讀取結果交回 libghostty。C 字串與資料緩衝區只需在呼叫期間有效。
    static func complete(
        surface: ghostty_surface_t,
        items: [GhosttyClipboardItem],
        availableMimes: [String],
        state: UnsafeMutableRawPointer?,
        confirmed: Bool
    ) {
        var allocations: [UnsafeMutableRawPointer] = []
        defer { allocations.forEach { free($0) } }

        func duplicate(_ string: String) -> UnsafeMutablePointer<CChar>? {
            guard let pointer = strdup(string) else { return nil }
            allocations.append(pointer)
            return pointer
        }

        let contents: [ghostty_clipboard_content_s] = items.compactMap { item in
            guard let mime = duplicate(item.mime),
                  let buffer = malloc(max(item.data.count, 1)) else { return nil }
            allocations.append(buffer)
            item.data.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: item.data.count)
            return ghostty_clipboard_content_s(
                mime: mime,
                data: UnsafePointer(buffer.assumingMemoryBound(to: CChar.self)),
                len: item.data.count)
        }
        let available: [UnsafePointer<CChar>?] = availableMimes.map { duplicate($0).map { UnsafePointer($0) } }

        contents.withUnsafeBufferPointer { contentsBuffer in
            available.withUnsafeBufferPointer { availableBuffer in
                var completion = ghostty_clipboard_complete_s(
                    contents: contentsBuffer.baseAddress,
                    contents_len: contentsBuffer.count,
                    available: availableBuffer.baseAddress,
                    available_len: availableBuffer.count,
                    confirmed: confirmed,
                    remember: false)
                ghostty_surface_complete_clipboard_request(surface, &completion, state)
            }
        }
    }
}
