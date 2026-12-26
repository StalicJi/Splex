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
}
