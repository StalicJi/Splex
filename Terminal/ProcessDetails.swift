import Darwin
import Foundation

/// 讀取其他程序的啟動時間與目前目錄。只能讀同一個使用者的程序。
enum ProcessDetails {
    /// 讀不到（程序已結束、權限不足或 pid 無效）時回傳 nil。
    static func startDate(pid: pid_t) -> Date? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        guard start.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }

    static func workingDirectory(pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// 查不出來時當成有：這個結果決定能不能結束 Shell，寧可多開一個區塊，也不結束可能還在跑的工作。
    /// 系統呼叫失敗時 `proc_listchildpids` 回 0 而不是 -1，要另外看 errno。不存在的 pid 回 0、errno 也是 0，算沒有。
    /// `listChildren` 只有測試會換掉，真的系統呼叫很難讓它失敗。
    static func hasChildProcesses(
        pid: pid_t, listChildren: (pid_t, UnsafeMutableRawPointer?, Int32) -> Int32 = proc_listchildpids
    ) -> Bool {
        guard pid > 0 else { return true }
        var firstChild: pid_t = 0
        errno = 0
        let count = listChildren(pid, &firstChild, Int32(MemoryLayout<pid_t>.size))
        return count != 0 || errno != 0
    }
}
