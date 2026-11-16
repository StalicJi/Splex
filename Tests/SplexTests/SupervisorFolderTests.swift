import XCTest
@testable import Splex

final class SupervisorFolderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeConfig(repositoryRoot: String = "/work/app") -> SupervisorConfig {
        SupervisorConfig(
            gitLabProject: "group/app", repositoryRoot: repositoryRoot,
            allowedAuthors: ["alice"], supervisorAllow: ["Bash(glab *)", "Read"], workerAllow: ["Bash(git *)"])
    }

    private func read(_ folder: SupervisorFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    func testChooseAppendsSuffixWhenTaken() {
        let taken: Set<String> = ["repo", "repo-2"]
        let folder = SupervisorFolder.choose(in: root, repositoryName: "repo") { taken.contains($0.lastPathComponent) }
        XCTAssertEqual(folder.url.lastPathComponent, "repo-3")
        let free = SupervisorFolder.choose(in: root, repositoryName: "other") { _ in false }
        XCTAssertEqual(free.url.lastPathComponent, "other")
    }

    func testWriteCreatesAllFiles() throws {
        let folder = SupervisorFolder(url: root.appendingPathComponent("repo"))
        XCTAssertFalse(folder.isPresent)
        try folder.write(config: makeConfig(), rules: "# 規則")
        XCTAssertTrue(folder.isPresent)
        let fm = FileManager.default
        for path in ["CLAUDE.md", "RULES.md", "supervisor.json", ".claude/settings.json", "worker-settings.json", "state.json", "needs"] {
            XCTAssertTrue(fm.fileExists(atPath: folder.url.appendingPathComponent(path).path), path)
        }
        XCTAssertEqual(try read(folder, "RULES.md"), "# 規則")
        XCTAssertEqual(try read(folder, "state.json"), "{\"schemaVersion\":1}")
        XCTAssertEqual(folder.workerSettingsPath, folder.url.appendingPathComponent("worker-settings.json").path)
    }

    func testWriteKeepsExistingNeedsAndState() throws {
        let folder = SupervisorFolder(url: root.appendingPathComponent("repo"))
        try folder.write(config: makeConfig(), rules: "a")
        let needFile = folder.url.appendingPathComponent("needs/1.json")
        try "keep".write(to: needFile, atomically: true, encoding: .utf8)
        try "{\"schemaVersion\":1,\"x\":2}".write(
            to: folder.url.appendingPathComponent("state.json"), atomically: true, encoding: .utf8)
        try folder.write(config: makeConfig(), rules: "b")
        XCTAssertEqual(try String(contentsOf: needFile, encoding: .utf8), "keep")
        XCTAssertEqual(try read(folder, "state.json"), "{\"schemaVersion\":1,\"x\":2}")
        XCTAssertEqual(try read(folder, "RULES.md"), "b")
    }

    private func allowList(_ json: String) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        let permissions = object?["permissions"] as? [String: Any]
        return permissions?["allow"] as? [String] ?? []
    }

    func testSettingsJsonHasAllowList() throws {
        let folder = SupervisorFolder(url: root.appendingPathComponent("repo"))
        try folder.write(config: makeConfig(), rules: "")
        XCTAssertEqual(try allowList(read(folder, ".claude/settings.json")), ["Bash(glab *)", "Read"])
        let worker = try read(folder, "worker-settings.json")
        XCTAssertEqual(try allowList(worker), ["Bash(git *)"])
        XCTAssertFalse(worker.contains("additionalDirectories"))
    }

    private func denyList(_ json: String) throws -> [String]? {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return (object?["permissions"] as? [String: Any])?["deny"] as? [String]
    }

    /// deny 是固定的安全底線（表單看不到、改不了）：主管不能合併／核准 MR、改 repo／release／變數／登入、push；
    /// 工作 agent 不能 push、不能用 glab。允許清單怎麼改都蓋不過 deny。
    func testSettingsJsonHasFixedDenyLists() throws {
        let folder = SupervisorFolder(url: root.appendingPathComponent("repo"))
        var config = makeConfig()
        config.supervisorAllow = ["Bash(glab:*)", "Bash(git push:*)"]
        config.workerAllow = ["Bash(glab:*)"]
        try folder.write(config: config, rules: "")
        XCTAssertEqual(try denyList(read(folder, ".claude/settings.json")), [
            "Bash(glab mr merge:*)", "Bash(glab mr approve:*)", "Bash(glab repo:*)", "Bash(glab release:*)",
            "Bash(glab variable:*)", "Bash(glab auth:*)", "Bash(git push:*)",
        ])
        XCTAssertEqual(try denyList(read(folder, "worker-settings.json")), ["Bash(git push:*)", "Bash(glab:*)"])
        XCTAssertEqual(SupervisorDefaults.supervisorDeny, try denyList(read(folder, ".claude/settings.json")))
        XCTAssertEqual(SupervisorDefaults.workerDeny, try denyList(read(folder, "worker-settings.json")))
    }

    func testSettingsJsonIncludesRepositoryAsAdditionalDirectory() throws {
        let folder = SupervisorFolder(url: root.appendingPathComponent("repo"))
        try folder.write(config: makeConfig(repositoryRoot: "/work/app"), rules: "")
        let object = try JSONSerialization.jsonObject(
            with: Data(read(folder, ".claude/settings.json").utf8)) as? [String: Any]
        let permissions = object?["permissions"] as? [String: Any]
        XCTAssertEqual(permissions?["additionalDirectories"] as? [String], ["/work/app"])

        try folder.write(config: makeConfig(repositoryRoot: ""), rules: "")
        XCTAssertFalse(try read(folder, ".claude/settings.json").contains("additionalDirectories"))
    }

    func testReadConfigRoundTrips() throws {
        let folder = SupervisorFolder(url: root.appendingPathComponent("repo"))
        let config = makeConfig()
        try folder.write(config: config, rules: "規則內容")
        XCTAssertEqual(try folder.readConfig(), config)
        XCTAssertEqual(try folder.readRules(), "規則內容")
    }

    func testReadThrowsWhenFilesMissing() {
        let folder = SupervisorFolder(url: root.appendingPathComponent("none"))
        XCTAssertThrowsError(try folder.readConfig())
        XCTAssertThrowsError(try folder.readRules())
    }

    func testSupervisorAllowChangedDetectsOnlyThatList() {
        let folder = SupervisorFolder(url: root)
        let old = makeConfig()
        var other = old
        other.workerAllow = ["x"]
        other.pollMinutes = 9
        XCTAssertFalse(folder.supervisorAllowChanged(from: old, to: other))
        var changed = old
        changed.supervisorAllow.append("Edit")
        XCTAssertTrue(folder.supervisorAllowChanged(from: old, to: changed))
        var moved = old
        moved.repositoryRoot = "/elsewhere"
        XCTAssertTrue(folder.supervisorAllowChanged(from: old, to: moved))
    }

    func testClaudeMdIsFixedText() throws {
        let folder = SupervisorFolder(url: root.appendingPathComponent("repo"))
        try folder.write(config: makeConfig(), rules: "")
        let text = try read(folder, "CLAUDE.md")
        XCTAssertTrue(text.hasPrefix("# Splex 主管\n"))
        XCTAssertTrue(text.contains("先用 Read 重新讀 `RULES.md`（工作規則）與 `supervisor.json`（設定值），以最新內容為準。"))
        XCTAssertTrue(text.contains("不要修改 `CLAUDE.md`、`RULES.md`、`supervisor.json` 與 `.claude/`；這些由 Splex 的「編輯主管」維護。"))
        try folder.write(config: makeConfig(), rules: "不同")
        XCTAssertEqual(try read(folder, "CLAUDE.md"), text)
    }
}
