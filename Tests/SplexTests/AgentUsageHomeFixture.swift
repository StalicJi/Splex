import Foundation
@testable import Splex

struct AgentUsageHomeFixture {
    /// 指向未建立的暫存路徑，共用於不需要用量資料的視窗測試。
    static let empty = AgentUsageHomeFixture(
        home: FileManager.default.temporaryDirectory.appending(path: "SplexEmptyUsageHome-\(UUID())")
    ).source

    let home: URL

    var source: AgentUsageSource { AgentUsageSource(home: home, cliPath: "/nonexistent/splex") }
}
