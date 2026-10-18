import Foundation

/// Workspace 設定（`workspaces.json`）的讀寫；行為見 `VersionedJSONFile`。
typealias WorkspaceRepository = VersionedJSONFile<WorkspaceDocument>
typealias WorkspaceLoadResult = DocumentLoadResult<WorkspaceDocument>

extension WorkspaceDocument: VersionedDocument {}

extension VersionedJSONFile where Document == WorkspaceDocument {
    /// `~/Library/Application Support/<bundle id>/workspaces.json`
    static func defaultFileURL() throws -> URL {
        try defaultFileURL(named: "workspaces.json")
    }
}
