import Darwin
import Foundation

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

extension ProcessArguments {
    private static let interactiveShells: Set<String> = [
        "zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "elvish", "xonsh", "pwsh",
    ]

    /// 下一個參數是選項的值，不是腳本。其他帶值的寫法（`-lo vi`、fish 的 `-C`）會被當成在跑腳本：
    /// 認不出來時寧可顯示 RUN、多開一個區塊，也不能把執行中的腳本當成提示字元結束掉。
    private static let optionsTakingValue: Set<String> = ["--rcfile", "--init-file", "-o", "+o"]
    /// bash 的 `-O`、`+O` 帶 shopt 名稱；zsh 的 `-O` 是不帶值的單字母選項（`zsh -O x.sh` 會執行腳本）。
    private static let bashOptionsTakingValue: Set<String> = ["-O", "+O"]

    /// 前景程序是互動式 Shell 本身，也就是停在提示字元、沒有在跑指令。
    /// 程式名稱是常見 Shell（登入 Shell 的 argv[0] 開頭有 `-`，例如 `-zsh`、`-/bin/zsh`）；
    /// 帶 `-c` 是用 Shell 執行一段指令，帶腳本路徑是在跑腳本（`#!/bin/bash` 的腳本 argv 就是這樣），都不算。
    /// Splex 接回 claude 對話時用的是合併寫法 `-lic`，也要認得。
    static func isInteractiveShell(_ arguments: [String]) -> Bool {
        guard let program = arguments.first else { return false }
        let name = (program as NSString).lastPathComponent
        let shellName = name.hasPrefix("-") ? String(name.dropFirst()) : name
        return interactiveShells.contains(shellName) && !runsCommandOrScript(arguments.dropFirst(), shell: shellName)
    }

    private static func runsCommandOrScript(_ arguments: ArraySlice<String>, shell: String) -> Bool {
        let takingValue = shell == "bash" ? optionsTakingValue.union(bashOptionsTakingValue) : optionsTakingValue
        var remaining = arguments.makeIterator()
        while let argument = remaining.next() {
            // `-`、`--` 之後不再是選項，有東西就是腳本。
            if argument == "-" || argument == "--" { return remaining.next() != nil }
            if takingValue.contains(argument) {
                _ = remaining.next()
            } else if isCommandFlag(argument) || !(argument.hasPrefix("-") || argument.hasPrefix("+")) {
                return true
            }
        }
        return false
    }

    private static func isCommandFlag(_ argument: String) -> Bool {
        argument.hasPrefix("-") && !argument.hasPrefix("--") && argument.contains("c")
    }
}
