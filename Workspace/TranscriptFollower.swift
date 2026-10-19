import Foundation

/// 逐次讀取持續變長的 JSONL 檔，只回傳上次之後新增的完整行。
///
/// Claude Code 的對話紀錄一直往後加，長的有好幾 MB；每 2 秒整份重讀太浪費，所以記住讀到哪裡。
struct TranscriptFollower: Sendable {
    let url: URL
    private var offset: UInt64 = 0
    /// 上次讀到檔尾時還沒有換行的半行，等寫完再一起回傳。
    private var partialLine = Data()

    init(url: URL) {
        self.url = url
    }

    /// 檔案變短（被重寫）時從頭讀；最後一行沒有換行時留到下次。讀不到時回傳空陣列。
    mutating func newLines() -> [Data] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        if size < offset {
            offset = 0
            partialLine = Data()
        }
        guard size > offset, (try? handle.seek(toOffset: offset)) != nil,
              let appended = try? handle.readToEnd() else { return [] }
        offset += UInt64(appended.count)

        var buffer = partialLine + appended
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<newline]
            if !line.isEmpty { lines.append(Data(line)) }
            buffer = buffer[buffer.index(after: newline)...]
        }
        partialLine = Data(buffer)
        return lines
    }
}

extension Date {
    /// AI CLI 對話紀錄的時間：Claude Code 與 Codex 都寫帶毫秒的 ISO 8601；沒有小數秒的也接受。
    init?(transcriptTimestamp text: String) {
        guard let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text)) else { return nil }
        self = date
    }
}
