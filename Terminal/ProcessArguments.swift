import Darwin

/// 讀取其他程序的啟動參數（argv）。只能讀同一個使用者的程序。
enum ProcessArguments {
    /// 讀不到（程序已結束、權限不足或 pid 無效）時回傳 nil。
    static func read(pid: pid_t) -> [String]? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parse(buffer.prefix(size))
    }

    /// KERN_PROCARGS2 的格式：argc（Int32）、執行檔路徑、補齊用的 NUL，接著是 argc 個以 NUL 結尾的參數，
    /// 之後是環境變數（不讀）。
    private static func parse(_ bytes: ArraySlice<UInt8>) -> [String]? {
        let argc = bytes.prefix(MemoryLayout<Int32>.size).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0 else { return nil }
        var index = bytes.startIndex + MemoryLayout<Int32>.size
        // 跳過執行檔路徑與後面的 NUL。
        while index < bytes.endIndex, bytes[index] != 0 { index += 1 }
        while index < bytes.endIndex, bytes[index] == 0 { index += 1 }

        var arguments: [String] = []
        while arguments.count < argc, index < bytes.endIndex {
            let end = bytes[index...].firstIndex(of: 0) ?? bytes.endIndex
            arguments.append(String(decoding: bytes[index..<end], as: UTF8.self))
            index = end + 1
        }
        return arguments.count == argc ? arguments : nil
    }
}
