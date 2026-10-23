import AppKit

/// 搜尋列顯示的狀態。total／selected 為 nil 代表 libghostty 還沒回報（C 介面的 -1）。
struct TerminalSearchState: Equatable {
    var needle: String
    var total: Int?
    /// 0 是最新（最下面）一筆。
    var selected: Int?

    init(needle: String, total: Int? = nil, selected: Int? = nil) {
        self.needle = needle
        self.total = total
        self.selected = selected
    }

    var counterText: String {
        guard let total else { return "" }
        if total == 0 { return "無結果" }
        guard let selected else { return "-/\(total)" }
        return "\(selected + 1)/\(total)"
    }

    /// 往上找（navigate_search:next）。libghostty 的導覽頭尾循環，所以只有確定沒有結果時才停用。
    var canGoOlder: Bool { total != 0 }

    /// 往下找（navigate_search:previous）。與往上找相同，頭尾循環。
    var canGoNewer: Bool { total != 0 }

    static func normalizedNeedle(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    /// 1–2 個字的搜尋結果太多，延遲送出避免每打一字就全量搜尋；空字串（清除）與 3 個字以上立刻送。
    static func sendDelay(for needle: String) -> TimeInterval {
        (1...2).contains(needle.count) ? 0.3 : 0
    }
}

/// 標題列搜尋列目前服務的窗格。整個視窗只有一條搜尋列，跟著作用中窗格換綁定。
@MainActor
struct TerminalSearchTarget {
    let controller: TerminalSearchController
    /// 結束搜尋或按 Esc 時把焦點還給它。
    let terminalFocusView: NSView
    /// 搜尋列不在終端機的 responder chain 上；焦點在搜尋框時，選單的搜尋指令轉給它處理。
    let commandResponder: NSResponder
    /// 輸入框取得焦點，視同這個窗格取得焦點。
    let onFieldFocus: () -> Void
}

@MainActor
protocol TerminalSearchPresenting: AnyObject {
    /// 顯示或更新搜尋列。
    func showSearch(_ state: TerminalSearchState)
    /// 輸入框取得焦點並全選。
    func focusSearchField()
    func hideSearch()
}

@MainActor
protocol TerminalSearchScheduling {
    /// 回傳的 closure 取消這次排程。
    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void
}

struct MainQueueSearchScheduler: TerminalSearchScheduling {
    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void {
        let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }
}

extension NSPasteboard {
    /// 系統的「尋找剪貼簿」，與其他 App 共用搜尋字。
    static var find: NSPasteboard { NSPasteboard(name: .find) }
}

/// 所有窗格共用的尋找剪貼簿，分得出內容是 Splex 自己寫的還是別的 App 改的。
///
/// 每個窗格各自搜尋（分割窗格互不影響），但都會把搜尋字寫進同一個尋找剪貼簿；
/// 切回 Splex 時若照剪貼簿內容換字，最後寫入的窗格會蓋掉其他窗格的字。
/// 所以記下 Splex 最後一次寫入後的 changeCount：changeCount 沒變代表內容是 Splex 自己寫的，
/// 只有別的 App 之後又改過（例如 Safari 的 ⌘E），才算外部改動。
@MainActor
final class TerminalFindPasteboard {
    static let shared = TerminalFindPasteboard(pasteboard: .find)

    private let pasteboard: NSPasteboard
    private var changeCountAfterLastWrite: Int?

    init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
    }

    var string: String? { pasteboard.string(forType: .string) }

    func write(_ string: String) {
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
        changeCountAfterLastWrite = pasteboard.changeCount
    }

    /// 目前內容來自別的 App 時回傳它的 changeCount（每次改動各不相同）；內容是 Splex 自己最後寫的則為 nil。
    var externalChangeCount: Int? {
        let current = pasteboard.changeCount
        return current == changeCountAfterLastWrite ? nil : current
    }
}

/// 單一 Pane 的捲動緩衝搜尋狀態機：把使用者操作與 libghostty 回呼轉成 binding action 字串。
@MainActor
final class TerminalSearchController {
    weak var presenter: TerminalSearchPresenting?
    private(set) var state: TerminalSearchState?

    private let perform: (String) -> Void
    private let findPasteboard: TerminalFindPasteboard
    private let scheduler: TerminalSearchScheduling
    private var cancelPendingSend: (() -> Void)?
    private var isStopped = false
    /// 這個窗格已經看過（讀過或套用過）的外部改動。
    private var seenExternalChangeCount: Int?

    init(
        perform: @escaping (String) -> Void,
        findPasteboard: TerminalFindPasteboard = .shared,
        scheduler: TerminalSearchScheduling = MainQueueSearchScheduler()
    ) {
        self.perform = perform
        self.findPasteboard = findPasteboard
        self.scheduler = scheduler
    }

    // MARK: libghostty 回呼

    func begin(needle: String?) {
        guard !isStopped else { return }
        let requested = needle.map(Self.nonEmptyNormalized) ?? nil
        if state == nil {
            // 開始搜尋時剪貼簿的內容已經讀進來（或馬上被帶來的字取代），之後切回 Splex 不算新的外部改動。
            seenExternalChangeCount = findPasteboard.externalChangeCount
            let initial = requested ?? pasteboardNeedle() ?? ""
            state = TerminalSearchState(needle: initial)
            if requested != nil { writePasteboard(initial) }
            if !initial.isEmpty { perform("search:\(initial)") }
        } else if let requested {
            replaceNeedleImmediately(requested)
            writePasteboard(requested)
        }
        if let state { presenter?.showSearch(state) }
        presenter?.focusSearchField()
    }

    func end() {
        guard !isStopped else { return }
        cancelPending()
        state = nil
        presenter?.hideSearch()
    }

    func update(total: Int) {
        guard !isStopped, state != nil else { return }
        state?.total = total < 0 ? nil : total
        showCurrentState()
    }

    func update(selected: Int) {
        guard !isStopped, state != nil else { return }
        state?.selected = selected < 0 ? nil : selected
        showCurrentState()
    }

    // MARK: 使用者操作

    func needleDidChange(_ raw: String) {
        guard !isStopped, let current = state else { return }
        let needle = TerminalSearchState.normalizedNeedle(raw)
        guard needle != current.needle else { return }
        state?.needle = needle
        cancelPending()
        let delay = TerminalSearchState.sendDelay(for: needle)
        if delay == 0 {
            sendSearch(needle)
        } else {
            cancelPendingSend = scheduler.schedule(after: delay) { [weak self] in
                self?.cancelPendingSend = nil
                self?.sendSearch(needle)
            }
        }
        showCurrentState()
    }

    func next() { navigate("navigate_search:next") }

    func previous() { navigate("navigate_search:previous") }

    /// 只送出 end_search；搜尋列等 END_SEARCH 回呼的 end() 才隱藏。
    func requestEnd() {
        guard !isStopped else { return }
        perform("end_search")
    }

    /// 切回 Splex 時呼叫：只套用別的 App 改過、而且這個窗格還沒套用過的尋找剪貼簿內容。
    /// 外部改動會套用到每個搜尋中的窗格（和 upstream 一致）；Splex 自己的寫入不換字，
    /// 已套用過的同一次改動也不再套用，否則之後打的字（含延遲中的 1–2 個字）會被舊內容蓋掉。
    func refreshFromPasteboard() {
        guard !isStopped, let current = state,
              let externalChange = findPasteboard.externalChangeCount,
              externalChange != seenExternalChangeCount else { return }
        seenExternalChangeCount = externalChange
        guard let fromPasteboard = pasteboardNeedle(), fromPasteboard != current.needle else { return }
        replaceNeedleImmediately(fromPasteboard)
        showCurrentState()
    }

    // MARK: 生命週期

    func stop() {
        cancelPending()
        isStopped = true
        state = nil
    }

    // MARK: 內部

    private static func nonEmptyNormalized(_ raw: String) -> String? {
        let normalized = TerminalSearchState.normalizedNeedle(raw)
        return normalized.isEmpty ? nil : normalized
    }

    private func pasteboardNeedle() -> String? {
        findPasteboard.string.flatMap(Self.nonEmptyNormalized)
    }

    private func writePasteboard(_ needle: String) {
        findPasteboard.write(needle)
    }

    /// 換字後立刻送出，不套延遲，也取消先前排程中的搜尋。
    private func replaceNeedleImmediately(_ needle: String) {
        cancelPending()
        state?.needle = needle
        perform("search:\(needle)")
    }

    private func sendSearch(_ needle: String) {
        perform("search:\(needle)")
        writePasteboard(needle)
    }

    /// 延遲中的搜尋先立刻送出，避免導覽時沒有搜尋可導。
    private func navigate(_ action: String) {
        guard !isStopped, let current = state else { return }
        if cancelPendingSend != nil {
            cancelPending()
            sendSearch(current.needle)
        }
        perform(action)
    }

    private func cancelPending() {
        cancelPendingSend?()
        cancelPendingSend = nil
    }

    private func showCurrentState() {
        if let state { presenter?.showSearch(state) }
    }
}
