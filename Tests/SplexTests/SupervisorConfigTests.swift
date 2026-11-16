import XCTest
@testable import Splex

final class SupervisorConfigTests: XCTestCase {
    private func makeConfig() -> SupervisorConfig {
        SupervisorDefaults.config(gitLabProject: "group/app", author: "alice", checkCommands: ["make test"])
    }

    // MARK: - 預設值

    func testDefaultsMatchSpec() {
        let config = makeConfig()
        XCTAssertEqual(config.schemaVersion, 1)
        XCTAssertEqual(config.gitLabProject, "group/app")
        XCTAssertEqual(config.allowedAuthors, ["alice"])
        XCTAssertEqual(config.labelFilter, "")
        XCTAssertEqual(config.pollMinutes, 5)
        XCTAssertEqual(config.maxConcurrent, 2)
        XCTAssertEqual(config.checkRetries, 2)
        XCTAssertEqual(config.labels, SupervisorLabels(needsInfo: "needs-info", queued: "queued", review: "review", blocked: "blocked"))
        XCTAssertEqual(config.supervisorAllow, SupervisorDefaults.supervisorAllow)
        XCTAssertEqual(config.workerAllow, SupervisorDefaults.workerAllow(checkCommands: ["make test"]))
    }

    func testDefaultConfigCarriesRepositoryAndHost() {
        let config = SupervisorDefaults.config(
            gitLabProject: "group/app", author: "alice", checkCommands: [],
            gitLabBaseURL: "https://gitlab.example.com", repositoryRoot: "/work/app")
        XCTAssertEqual(config.gitLabBaseURL, "https://gitlab.example.com")
        XCTAssertEqual(config.repositoryRoot, "/work/app")
    }

    func testMissingAuthorGivesEmptyWhitelist() {
        XCTAssertEqual(SupervisorDefaults.config(gitLabProject: "g/a", author: nil, checkCommands: []).allowedAuthors, [])
        XCTAssertEqual(SupervisorDefaults.config(gitLabProject: "g/a", author: "  ", checkCommands: []).allowedAuthors, [])
    }

    func testDefaultConfigIsValid() {
        XCTAssertEqual(makeConfig().validated(), .success(makeConfig()))
    }

    func testSupervisorAllowList() {
        XCTAssertEqual(SupervisorDefaults.supervisorAllow, [
            "Bash(glab:*)", "Bash(splex task:*)", "Read",
            "Edit(needs/**)", "Write(needs/**)", "Edit(state.json)", "Write(state.json)",
        ])
    }

    func testWorkerAllowIncludesCheckCommandsAndNoPush() {
        let allow = SupervisorDefaults.workerAllow(checkCommands: [" make test ", "", "  ", "npm run lint", "make test"])
        XCTAssertEqual(allow, [
            "Read", "Edit", "Write",
            "Bash(git status:*)", "Bash(git diff:*)", "Bash(git add:*)", "Bash(git commit:*)",
            "Bash(make test)", "Bash(npm run lint)",
        ])
        XCTAssertFalse(allow.contains { $0.contains("git push") })
    }

    // MARK: - 驗證

    func testNormalizesAuthorsAndAllowLists() throws {
        var config = makeConfig()
        config.allowedAuthors = [" alice \n\nalice"]
        config.supervisorAllow = ["Read", " Read ", "", "Bash(glab:*)\nBash(glab:*)"]
        config.workerAllow = ["Edit\n\n Write "]
        let cleaned = try config.validated().get()
        XCTAssertEqual(cleaned.allowedAuthors, ["alice"])
        XCTAssertEqual(cleaned.supervisorAllow, ["Read", "Bash(glab:*)"])
        XCTAssertEqual(cleaned.workerAllow, ["Edit", "Write"])
    }

    func testTrimsLabelsAndFilter() throws {
        var config = makeConfig()
        config.labelFilter = "  bot \n"
        config.labels.queued = " 排隊 "
        let cleaned = try config.validated().get()
        XCTAssertEqual(cleaned.labelFilter, "bot")
        XCTAssertEqual(cleaned.labels.queued, "排隊")
    }

    func testNoAuthors() {
        var config = makeConfig()
        config.allowedAuthors = [" \n "]
        XCTAssertEqual(config.validated(), .failure(.noAuthors))
    }

    func testPollOutOfRange() {
        for minutes in [0, 61] {
            var config = makeConfig()
            config.pollMinutes = minutes
            XCTAssertEqual(config.validated(), .failure(.pollOutOfRange), "\(minutes)")
        }
        for minutes in [1, 60] {
            var config = makeConfig()
            config.pollMinutes = minutes
            XCTAssertNoThrow(try config.validated().get(), "\(minutes)")
        }
    }

    func testConcurrencyOutOfRange() {
        for limit in [0, 6] {
            var config = makeConfig()
            config.maxConcurrent = limit
            XCTAssertEqual(config.validated(), .failure(.concurrencyOutOfRange), "\(limit)")
        }
        for limit in [1, 5] {
            var config = makeConfig()
            config.maxConcurrent = limit
            XCTAssertNoThrow(try config.validated().get(), "\(limit)")
        }
    }

    func testRetriesOutOfRange() {
        for retries in [-1, 6] {
            var config = makeConfig()
            config.checkRetries = retries
            XCTAssertEqual(config.validated(), .failure(.retriesOutOfRange), "\(retries)")
        }
        for retries in [0, 5] {
            var config = makeConfig()
            config.checkRetries = retries
            XCTAssertNoThrow(try config.validated().get(), "\(retries)")
        }
    }

    func testEmptyLabel() {
        var config = makeConfig()
        config.labels.review = "  "
        XCTAssertEqual(config.validated(), .failure(.emptyLabel))
    }

    func testDuplicateLabels() {
        var config = makeConfig()
        config.labels.blocked = " queued "
        XCTAssertEqual(config.validated(), .failure(.duplicateLabels))
    }

    // MARK: - supervisor.json

    func testConfigRoundTrips() throws {
        let config = makeConfig()
        XCTAssertEqual(try JSONDecoder().decode(SupervisorConfig.self, from: JSONEncoder().encode(config)), config)
    }

    /// 主管 claude 依 `RULES.md` 讀 `supervisor.json`：規則引用的 key 必須真的出現在 JSON 裡。
    func testRulesReferToRealConfigKeys() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(makeConfig())) as? [String: Any])
        let labels = try XCTUnwrap(object["labels"] as? [String: Any])
        let keys = ["gitLabProject", "gitLabBaseURL", "repositoryRoot", "allowedAuthors", "labelFilter", "maxConcurrent", "checkRetries"]
        for key in keys {
            XCTAssertNotNil(object[key], key)
            XCTAssertTrue(SupervisorDefaults.rules.contains("`\(key)`"), key)
        }
        for key in ["needsInfo", "queued", "review", "blocked"] {
            XCTAssertNotNil(labels[key], key)
            XCTAssertTrue(SupervisorDefaults.rules.contains("labels.\(key)"), key)
        }
    }

    func testOlderConfigWithoutOptionalFieldsDecodesWithDefaults() throws {
        let json = #"""
            {"gitLabProject":"g/a","allowedAuthors":["alice"],"supervisorAllow":["Read"],"workerAllow":["Edit"]}
            """#
        let config = try JSONDecoder().decode(SupervisorConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config, SupervisorConfig(gitLabProject: "g/a", allowedAuthors: ["alice"], supervisorAllow: ["Read"], workerAllow: ["Edit"]))
    }

    /// 使用者手改壞一個欄位時，其他欄位照讀；壞掉的欄位用預設值。
    func testWrongTypedFieldFallsBackWithoutLosingOthers() throws {
        let json = #"""
            {"gitLabProject":"g/a","allowedAuthors":"alice","pollMinutes":"often","maxConcurrent":3,
             "labels":{"queued":3,"review":"rv"},"labelFilter":"bot","supervisorAllow":["Read"],"workerAllow":["Edit"]}
            """#
        let config = try JSONDecoder().decode(SupervisorConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.gitLabProject, "g/a")
        XCTAssertEqual(config.allowedAuthors, [])
        XCTAssertEqual(config.pollMinutes, 5)
        XCTAssertEqual(config.maxConcurrent, 3)
        XCTAssertEqual(config.labelFilter, "bot")
        XCTAssertEqual(config.labels, SupervisorLabels(needsInfo: "needs-info", queued: "queued", review: "rv", blocked: "blocked"))
        XCTAssertEqual(config.supervisorAllow, ["Read"])
        XCTAssertEqual(config.workerAllow, ["Edit"])
    }

    func testMissingFieldsUseDefaults() throws {
        let config = try JSONDecoder().decode(SupervisorConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(config.gitLabProject, "")
        XCTAssertEqual(config.allowedAuthors, [])
        XCTAssertEqual(config.labels, SupervisorLabels())
        XCTAssertEqual(config.supervisorAllow, SupervisorDefaults.supervisorAllow)
        XCTAssertEqual(config.workerAllow, SupervisorDefaults.workerAllow(checkCommands: []))
    }

    /// 手改成範圍外的數字時夾回合法範圍，Splex 才不會照 100 個並行上限放行。
    func testHandEditedNumbersAreClampedWhenRead() throws {
        func decode(poll: Int, concurrent: Int, retries: Int) throws -> SupervisorConfig {
            let json = #"{"pollMinutes":\#(poll),"maxConcurrent":\#(concurrent),"checkRetries":\#(retries)}"#
            return try JSONDecoder().decode(SupervisorConfig.self, from: Data(json.utf8))
        }
        let high = try decode(poll: 999, concurrent: 100, retries: 9)
        XCTAssertEqual([high.pollMinutes, high.maxConcurrent, high.checkRetries], [60, 5, 5])
        let low = try decode(poll: 0, concurrent: -2, retries: -1)
        XCTAssertEqual([low.pollMinutes, low.maxConcurrent, low.checkRetries], [1, 1, 0])
    }

    // MARK: - 規則

    func testRulesMentionsEveryRequiredSection() {
        let rules = SupervisorDefaults.rules
        let required = [
            "## 每輪流程", "## 收新東西", "## 分類", "## 防重複", "## 派工", "## 驗收與送出", "## 收尾", "## 第一次執行",
            "supervisor.json", "state.json", "reply-to:", "<!-- splex-supervisor reply-to:<留言id> -->",
            "glab api", "updated_after", "splex task new", "--repo", "splex task status", "splex task send",
            "splex task submit", "splex task close", "glab mr create", "--source-branch", "glab label create",
            "limit_reached", "busy", "checks_not_passed", "not_merged",
        ]
        for text in required {
            XCTAssertTrue(rules.contains(text), text)
        }
    }

    /// 中斷後重跑不能重複派工、任務被丟棄後名額要回來、每次 blocked 的留言標記都不同。
    func testRulesSurviveInterruptions() throws {
        let rules = SupervisorDefaults.rules
        let dispatch = try section("## 派工", in: rules)
        XCTAssertTrue(dispatch.contains("splex task list --json"))
        XCTAssertTrue(dispatch.contains("不要再開新任務"))
        // 補登只收養自己這個主管 Workspace 開的、對應到還在排隊的需求單
        XCTAssertTrue(dispatch.contains("`openedBy.workspaceName` 等於「主管 · <`repositoryRoot` 的最後一段路徑名>」"))
        XCTAssertTrue(dispatch.contains("該需求單 `status` 是 `queued` 且沒有 `taskId`"))
        XCTAssertFalse(dispatch.contains("`openedBy` 不是空的"))

        XCTAssertTrue(rules.contains("blockedCount: 0"))
        XCTAssertTrue(rules.contains("reply-to:blocked-<需求id>-<blockedCount>"))
        XCTAssertFalse(rules.contains("-<retries>`"), "blocked 標記不能用會歸零的 retries")

        XCTAssertTrue(rules.contains("**任務不見了（`not_found`）：**"))
        let delivery = try section("## 驗收與送出", in: rules)
        let closing = try section("## 收尾", in: rules)
        XCTAssertTrue(delivery.contains("| `not_found` | 「任務不見了」"), "投遞")
        XCTAssertTrue(delivery.contains("回 `not_found`（不論需求是 `working` 或 `blocked`）→「任務不見了」"), "巡視")
        XCTAssertTrue(closing.contains("| `not_found` | 「任務不見了」"), "收尾")

        // 寫回 blocked 後、留言前中斷：下一輪巡視要補留言與 label，沒有 taskId 的 blocked 也算
        XCTAssertTrue(delivery.contains("需求是 `blocked`（有沒有 `taskId` 都要）→ 補 blocked 通知"))
        XCTAssertTrue(delivery.contains("找不到帶目前 `reply-to:blocked-<需求id>-<blockedCount>` 標記的留言"))
        XCTAssertTrue(delivery.contains("並補加 `labels.blocked`"))
        let resend = try XCTUnwrap(delivery.range(of: "補 blocked 通知"))
        let submitOnly = try XCTUnwrap(delivery.range(of: "需求已是 `blocked` 時只再看兩件事"))
        XCTAssertLessThan(resend.lowerBound, submitOnly.lowerBound)
    }

    /// blocked 需求的任務其實已送出（上一輪 submit 成功後中斷）：接著開 MR，不能再 submit（會 wrong_state 一直重試）。
    func testBlockedRequirementAwaitingMergeContinuesFromOpeningMergeRequest() throws {
        let delivery = try section("## 驗收與送出", in: SupervisorDefaults.rules)
        let blockedStep = try XCTUnwrap(delivery.range(of: "需求已是 `blocked` 時只再看兩件事"))
        let rest = delivery[blockedStep.upperBound...]
        let stepEnd = try XCTUnwrap(rest.range(of: "需求是 `working` 時")).lowerBound
        let step = rest[..<stepEnd]
        XCTAssertTrue(step.contains("`state` 是 `awaitingMerge`"), String(step))
        XCTAssertTrue(step.contains("從「送出」第 3 步接著做"), String(step))
        XCTAssertTrue(step.contains("不要再 submit"), String(step))
    }

    /// close 成功但 Splex 清理未完成時回 warning，主管要轉告使用者。
    func testClosingRowMentionsWarning() throws {
        let closing = try section("## 收尾", in: SupervisorDefaults.rules)
        let success = try XCTUnwrap(closing.split(separator: "\n").first { $0.hasPrefix("| 成功 |") })
        XCTAssertTrue(success.contains("`result.warning`"), String(success))
        XCTAssertTrue(success.contains("在輸出提醒使用者"), String(success))
    }

    /// 從某個二級標題取到下一個二級標題之前的內容。
    private func section(_ heading: String, in rules: String) throws -> Substring {
        let start = try XCTUnwrap(rules.range(of: heading), heading)
        let rest = rules[start.upperBound...]
        let end = rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex
        return rest[..<end]
    }

    /// 每輪流程 6 步依 spec 第 3 節順序，第 4 步先投遞待送訊息。
    func testRoundStepsAreInSpecOrder() throws {
        let rules = SupervisorDefaults.rules
        let steps = ["1. 讀狀態", "2. 收新東西", "3. 分類並處理", "4. 巡視工作任務", "5. 派工", "6. 收尾"]
        let positions = try steps.map { step in try XCTUnwrap(rules.range(of: step), step).lowerBound }
        XCTAssertEqual(positions, positions.sorted())
        let stepFour = try XCTUnwrap(rules.range(of: "4. 巡視工作任務"))
        let stepFive = try XCTUnwrap(rules.range(of: "5. 派工"))
        XCTAssertTrue(rules[stepFour.upperBound..<stepFive.lowerBound].contains("待送訊息"))
    }

    // MARK: - ProjectModel 綁定

    private func projectJSON(mutating change: (inout [String: Any]) -> Void) throws -> Data {
        let binding = SupervisorBinding(directory: "/Users/me/SplexSupervisors/app", workspaceID: WorkspaceID())
        let project = ProjectModel(id: ProjectID(), name: "app", rootDirectory: "/work/app", supervisor: binding)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as? [String: Any])
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testProjectSupervisorBindingIsOptional() throws {
        let old = try projectJSON { $0.removeValue(forKey: "supervisor") }
        XCTAssertNil(try JSONDecoder().decode(ProjectModel.self, from: old).supervisor)

        let broken = try projectJSON { $0["supervisor"] = "壞掉" }
        let decoded = try JSONDecoder().decode(ProjectModel.self, from: broken)
        XCTAssertNil(decoded.supervisor)
        XCTAssertEqual(decoded.name, "app")
    }

    func testProjectSupervisorBindingRoundTrips() throws {
        let workspaceID = WorkspaceID()
        let binding = SupervisorBinding(directory: "/s/app", workspaceID: workspaceID, isPaused: true)
        let project = ProjectModel(id: ProjectID(), name: "app", rootDirectory: "/work/app", supervisor: binding)
        let decoded = try JSONDecoder().decode(ProjectModel.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(decoded.supervisor, binding)
    }

    func testBindingWithoutWorkspaceOrPauseFlagDecodes() throws {
        let binding = try JSONDecoder().decode(SupervisorBinding.self, from: Data(#"{"directory":"/s/app"}"#.utf8))
        XCTAssertEqual(binding, SupervisorBinding(directory: "/s/app", workspaceID: nil, isPaused: false))
    }
}
