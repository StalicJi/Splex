import Foundation

/// 任務紀錄（`tasks.json`）的讀寫，與 `workspaces.json` 放在同一個資料夾；行為見 `VersionedJSONFile`。
typealias TaskRepository = VersionedJSONFile<TaskDocument>
typealias TaskLoadResult = DocumentLoadResult<TaskDocument>

extension VersionedJSONFile where Document == TaskDocument {
    /// `~/Library/Application Support/<bundle id>/tasks.json`
    static func defaultFileURL() throws -> URL {
        try defaultFileURL(named: "tasks.json")
    }
}
