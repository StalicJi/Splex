import AppKit

/// 把 `TaskCheckStatus` 轉成「符號＋短句＋tooltip」；任務列、Sidebar、合併 sheet 與狀態說明面板共用（spec 8.2）。
struct TaskCheckSummary: Equatable {
    enum Category: CaseIterable {
        case running, passed, failed, incomplete

        var symbolName: String {
            switch self {
            case .running: "hourglass"
            case .passed: "checkmark.circle"
            case .failed: "xmark.circle.fill"
            case .incomplete: "minus.circle"
            }
        }

        /// 顏色沿用終端機狀態的色盤：通過＝RUN 的綠、失敗＝FAIL 的紅，其餘與 EXIT 一樣是灰。
        fileprivate var tone: SessionStatus {
            switch self {
            case .passed: .running
            case .failed: .failed
            case .running, .incomplete: .exited
            }
        }
    }

    let category: Category
    let symbolName: String
    let text: String
    let tooltip: String
    let isStale: Bool

    /// Sidebar 只顯示進行中、通過、失敗；過期與未完成的結果不上 Sidebar。
    var showsInSidebar: Bool {
        guard !isStale else { return false }
        return category != .incomplete
    }

    private static let maxNameLength = 12

    static func make(
        _ status: TaskCheckStatus, taskNamed: (TaskID) -> String?, autoRun: Bool, now: Date
    ) -> TaskCheckSummary? {
        let steps = status.steps
        switch status.phase {
        case .none, .neverRun:
            return nil
        case .queued:
            let blockerName = status.queuedBehind.flatMap(taskNamed)
            let tooltip = blockerName.map { "同一個 repository 正在檢查 \($0)" } ?? "即將開始檢查"
            return summary(.running, text: "檢查排隊", tooltip: tooltip)
        case let .running(step, total):
            let name = steps.indices.contains(step) ? steps[step].name : ""
            let elapsed = status.startedAt.map { clock(now.timeIntervalSince($0)) } ?? "0:00"
            return summary(
                .running, text: "檢查中 \(step + 1)/\(total)",
                tooltip: "正在執行 \(name)（\(step + 1)/\(total)）· \(elapsed)")
        case .passed:
            let names = steps.map(\.name).joined(separator: "、")
            var total = "0:00"
            if let startedAt = status.startedAt, let finishedAt = status.finishedAt {
                total = clock(finishedAt.timeIntervalSince(startedAt))
            }
            let finishedTime = status.finishedAt.map { "· \(hourMinute($0))" } ?? ""
            return summary(
                .passed, text: "檢查通過", tooltip: "\(names) 都通過（共 \(total)）\(finishedTime)",
                status: status)
        case let .failed(step):
            let failedStep = steps.indices.contains(step) ? steps[step] : nil
            let fullName = failedStep?.name ?? ""
            let shortName = truncatedMiddle(fullName)
            var detail = "第 \(step + 1)/\(steps.count) 項"
            switch failedStep?.state {
            case let .failed(exitCode)?: detail += "，結束碼 \(exitCode)"
            case .timedOut?: detail = "逾時（\(timeoutMinutes(of: failedStep)) 分鐘）"
            default: break
            }
            // 短句裡的名稱被截斷時，完整名稱放在 tooltip。
            let tooltip = shortName == fullName ? detail : "\(fullName)：\(detail)"
            return summary(.failed, text: "\(shortName)失敗", tooltip: tooltip, status: status)
        case let .couldNotStart(reason):
            return summary(.failed, text: "檢查無法開始", tooltip: "無法開始：\(reason)")
        case .incomplete:
            let rerun = autoRun ? "下次回答完成會重跑" : "從 任務 › 執行檢查 重跑"
            return summary(.incomplete, text: "檢查未完成", tooltip: "檢查未完成（已停止或 App 結束時中斷）；\(rerun)")
        }
    }

    /// 過期只套在通過與失敗：檢查之後內容又變了，結果不一定還成立，所以改灰並加後綴。
    private static func summary(
        _ category: Category, text: String, tooltip: String, status: TaskCheckStatus? = nil
    ) -> TaskCheckSummary {
        let isStale = status?.isStale ?? false
        let staleNote = status?.finishedAt.map { "\(hourMinute($0)) 之後又有變更" } ?? "檢查之後又有變更"
        return TaskCheckSummary(
            category: category, symbolName: category.symbolName,
            text: isStale ? "\(text)（過期）" : text,
            tooltip: isStale ? "\(tooltip)\n\(staleNote)" : tooltip,
            isStale: isStale)
    }

    private static func truncatedMiddle(_ name: String) -> String {
        guard name.count > maxNameLength else { return name }
        let headLength = maxNameLength / 2
        let tailLength = maxNameLength - headLength - 1
        return "\(name.prefix(headLength))…\(name.suffix(tailLength))"
    }

    /// 逾時的步驟耗時約等於設定的逾時秒數，換回分鐘顯示。
    private static func timeoutMinutes(of step: TaskCheckStep?) -> Int {
        max(1, Int(((step?.duration ?? 0) / 60).rounded()))
    }

    private static func clock(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private static func hourMinute(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

@MainActor
extension TaskCheckSummary {
    var color: NSColor { Self.color(for: category, isStale: isStale) }

    func symbolImage() -> NSImage {
        Self.symbolImage(for: category)
    }

    static func color(for category: Category, isStale: Bool) -> NSColor {
        let tone: SessionStatus = isStale ? .exited : category.tone
        return StatusColors.resolve(
            tone, palette: StatusBadge.palette, appearance: NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing(),
            isPlate: false
        ).foreground
    }

    static func symbolImage(for category: Category) -> NSImage {
        let image = NSImage(systemSymbolName: category.symbolName, accessibilityDescription: nil) ?? NSImage()
        return image.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)) ?? image
    }
}
