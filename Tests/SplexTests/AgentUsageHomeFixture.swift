import Foundation
@testable import Splex

struct AgentUsageHomeFixture {
    /// 指向未建立的暫存路徑，共用於不需要用量或狀態資料的測試。
    private static let emptyHome = AgentUsageHomeFixture(
        home: FileManager.default.temporaryDirectory.appending(path: "SplexEmptyUsageHome-\(UUID())")
    )
    private static let cliPath = "/nonexistent/splex"

    static let empty = emptyHome.source
    static var emptyAgentSources: AgentSources { emptyHome.agentSources }

    let home: URL

    var source: AgentUsageSource { AgentUsageSource(home: home, cliPath: Self.cliPath) }
    var agentSources: AgentSources { AgentSources(home: home, cliPath: Self.cliPath) }

    var titlebarRollout: URL { home.appending(path: ".codex/sessions/2026/10/15/rollout-usage.jsonl") }

    func writeTitlebarUsage(now: Date = Date(), fullPlusUsage: Bool = false) throws {
        let snapshot = source.reader.claudeSnapshot
        for url in [snapshot, titlebarRollout] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let (fiveHour, weekly) = fullPlusUsage ? (100, 100) : (42, 18)
        try """
        {"updated_at":\(Int(now.timeIntervalSince1970)),"rate_limits":{"five_hour":{"used_percentage":\(fiveHour)},"seven_day":{"used_percentage":\(weekly)}}}
        """.write(to: snapshot, atomically: true, encoding: .utf8)
        try writeTitlebarCodexUsage(percent: fullPlusUsage ? 100 : 60, fiveHour: fullPlusUsage ? 100 : nil)
    }

    func writeTitlebarCodexUsage(percent: Int, resetsAt: Int? = nil, fiveHour: Int? = nil) throws {
        let reset = resetsAt.map(String.init) ?? "null"
        let weekly = #"{"used_percent":\#(percent),"window_minutes":10080,"resets_at":\#(reset)}"#
        let short = fiveHour.map { #"{"used_percent":\#($0),"window_minutes":300}"# }
        try """
        {"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":\(short ?? weekly),"secondary":\(short == nil ? "null" : weekly)}}}
        """.write(to: titlebarRollout, atomically: true, encoding: .utf8)
    }
}
