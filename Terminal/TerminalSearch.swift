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

    /// 往上找（navigate_search:next）：已經在最舊一筆就不能再往上。
    var canGoOlder: Bool {
        if total == 0 { return false }
        guard let total, let selected else { return true }
        return selected < total - 1
    }

    /// 往下找（navigate_search:previous）：已經在最新一筆就不能再往下。
    var canGoNewer: Bool {
        if total == 0 { return false }
        guard let selected else { return true }
        return selected > 0
    }

    static func normalizedNeedle(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    /// 1–2 個字的搜尋結果太多，延遲送出避免每打一字就全量搜尋；空字串（清除）與 3 個字以上立刻送。
    static func sendDelay(for needle: String) -> TimeInterval {
        (1...2).contains(needle.count) ? 0.3 : 0
    }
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

/// 單一 Pane 的捲動緩衝搜尋狀態機：把使用者操作與 libghostty 回呼轉成 binding action 字串。
@MainActor
final class TerminalSearchController {
    weak var presenter: TerminalSearchPresenting?
    private(set) var state: TerminalSearchState?

    private let perform: (String) -> Void
    private let pasteboard: NSPasteboard
    private let scheduler: TerminalSearchScheduling
    private var cancelPendingSend: (() -> Void)?
    private var isStopped = false

    init(
        perform: @escaping (String) -> Void,
        pasteboard: NSPasteboard = .find,
        scheduler: TerminalSearchScheduling = MainQueueSearchScheduler()
    ) {
        self.perform = perform
        self.pasteboard = pasteboard
        self.scheduler = scheduler
    }

    // MARK: libghostty 回呼

    func begin(needle: String?) {
        guard !isStopped else { return }
        let requested = needle.map(Self.nonEmptyNormalized) ?? nil
        if state == nil {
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

    func refreshFromPasteboard() {
        guard !isStopped, let current = state, let fromPasteboard = pasteboardNeedle(),
              fromPasteboard != current.needle else { return }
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
        pasteboard.string(forType: .string).flatMap(Self.nonEmptyNormalized)
    }

    private func writePasteboard(_ needle: String) {
        pasteboard.clearContents()
        pasteboard.setString(needle, forType: .string)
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
