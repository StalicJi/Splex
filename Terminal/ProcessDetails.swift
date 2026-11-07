import Darwin
import Foundation

/// 讀取其他程序的啟動時間、目前目錄，以及結束它會不會波及別的程序。大多只能讀同一個使用者的程序。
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

    /// 結束這個 PTY 會不會連帶結束別的程序：前景程序有子程序，或同一個 tty 上有前景程序和它的祖先（login、外層 Shell）
    /// 以外的程序。巢狀 Shell（`bash`、`poetry shell`、`nix develop`）時，外層 Shell 的背景工作不是前景的子程序，
    /// 但 PTY 關閉時外層會收到 SIGHUP 並轉給它，所以要看整個 tty。查不出來時當成有，理由同 `hasChildProcesses`。
    static func hasOtherProcessesOnTerminal(foreground pid: pid_t) -> Bool {
        guard !hasChildProcesses(pid: pid), let device = terminalDevice(of: pid),
              let onTerminal = processes(onTerminal: device) else { return true }
        let allowed = ancestry(of: pid)
        return !onTerminal.isSubset(of: allowed)
    }

    /// 控制終端機的裝置號碼；沒有控制終端機（`NODEV`）或讀不到時為 nil。
    /// `PROC_PIDTBSDINFO` 只讀得到同一個使用者的程序，`sudo -s` 進去的 root Shell 會讀不到，當成查不出來。
    private static func terminalDevice(of pid: pid_t) -> UInt32? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let noDevice = UInt32.max
        return info.e_tdev == noDevice ? nil : info.e_tdev
    }

    /// 回傳 nil 表示沒列完整：緩衝區被填滿時，可能有新開的程序沒列到。
    private static func processes(onTerminal device: UInt32) -> Set<pid_t>? {
        let type = UInt32(PROC_TTY_ONLY)
        // 不給緩衝區時回傳的是全部程序所需的位元組數，當上限用；多留一些給兩次呼叫之間新開的程序。
        let estimate = proc_listpids(type, device, nil, 0)
        guard estimate > 0 else { return nil }
        let capacity = Int(estimate) / MemoryLayout<pid_t>.stride + 32
        var pids = [pid_t](repeating: 0, count: capacity)
        let bytes = pids.withUnsafeMutableBytes { proc_listpids(type, device, $0.baseAddress, Int32($0.count)) }
        let count = Int(bytes) / MemoryLayout<pid_t>.stride
        guard bytes > 0, count < capacity else { return nil }
        return Set(pids.prefix(count).filter { $0 > 0 })
    }

    /// 程序本身加上一路往上的父程序。父程序用 short info 讀：`login` 是 root，`PROC_PIDTBSDINFO` 讀它會 EPERM，
    /// short info 不限使用者。中途讀不到就停，沒列進來的 tty 程序會被當成別的程序，結果偏向不重用。
    private static func ancestry(of pid: pid_t) -> Set<pid_t> {
        var chain: Set<pid_t> = [pid]
        var current = pid
        while current > 1, let parent = parentID(of: current), chain.insert(parent).inserted {
            current = parent
        }
        return chain
    }

    private static func parentID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(bitPattern: info.pbsi_ppid)
    }
}
