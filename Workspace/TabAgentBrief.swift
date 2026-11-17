import Foundation

/// Tab agent 的簡報：在描述後面附上一段說明，讓 agent 知道自己的處境。
enum TabAgentBrief {
    static func launchPrompt(description: String, name: String) -> String {
        description + "\n\n" + "（Splex）你是 Tab agent「\(name)」，由同一個目錄裡的另一個 agent 開啟；這個目錄可能同時有其他 agent 在改檔案。描述另有指示時以描述為準。"
    }
}
