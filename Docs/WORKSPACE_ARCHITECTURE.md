# Workspace 架構

本文件說明 Splex 的 Workspace Management System：核心概念、資料模型、狀態管理與持久化。Session 的生命週期另見 [WORKSPACE_LIFECYCLE.md](WORKSPACE_LIFECYCLE.md)。

## 1. 核心概念

**Workspace = Project Context + Terminal Sessions + Development State**

Workspace 是一個獨立、可持續、可恢復的工作情境。它不綁定 Git、Claude Code 或任何 AI 工具，SSH、Docker、看 log 等一般 Shell 工作也能使用。

| 概念 | 回答的問題 | 對應型別 | 識別方式 |
|---|---|---|---|
| Project | 這是哪個專案或目錄？ | `ProjectModel` | `ProjectID` |
| Workspace | 我在哪個工作環境？ | `WorkspaceModel` | `WorkspaceID` |
| Tab | 這個環境裡的哪一組終端機？ | `TerminalTabModel` | `TabID` |
| Pane | 終端機顯示在畫面哪個位置？ | `SplitTree` 的葉節點 | `PaneID` |
| Session | 實際執行中的是哪個程序？ | `SessionMetadata`（資料）／`TerminalSession`（程序） | `SessionID` |
| Terminal Engine | 終端機如何實作？ | `TerminalEngine`（目前為 libghostty） | — |

關係：

```
Splex Application
└── WorkspaceManager（唯一變更入口）
    ├── Project（可選，可被多個 Workspace 參照）
    ├── Workspace A
    │   ├── Tab 1：SplitTree
    │   │   ├── Pane A → Session 1
    │   │   └── Pane B → Session 2
    │   └── Tab 2
    │       └── Pane C → Session 3
    └── Workspace B
        └── Tab 1
            └── Pane D → Session 4
```

**Pane 與 Session 分開的原因**：Pane 是位置，Session 是程序。重新啟動已結束的終端機時，Pane 不變（版面不跳動），Session 換成新的 ID。

**View 與 Session 分開的原因**：終端機 View 只負責顯示與輸入。切換 Workspace 時 View 只是隱藏，程序照常執行；只有明確關閉才會結束程序。

## 2. 模組

| 檔案 | 職責 |
|---|---|
| `Workspace/Identifiers.swift` | 帶型別標記的 UUID（`TypedID<Tag>`），不同種類的 ID 無法混用；可作為 JSON 物件的 key |
| `Workspace/WorkspaceModels.swift` | 可序列化的資料模型：`ProjectModel`、`WorkspaceModel`、`TerminalTabModel`、`SessionMetadata`、`SessionState`、`WorkspaceDocument` |
| `Workspace/SplitTree.swift` | 分割版面的不可變二元樹與排版計算（純函式） |
| `Workspace/WorkspaceManager.swift` | 唯一的變更入口：Workspace / Tab / Pane 操作、Session 狀態轉換、變更通知、觸發存檔 |
| `Workspace/AttentionInbox.swift` | 將所有 Workspace 的任務、檢查結果與 agent 窗格狀態整理成「任務」與「讀不到狀態」兩段 |
| `Workspace/TerminalSessionManager.swift` | 執行中終端機的登錄表（`SessionID` ↔ `TerminalSession`），負責啟動與結束程序 |
| `Workspace/WorkspaceRepository.swift` | JSON 讀寫、原子寫入、損毀檔備份、版本遷移 |
| `Workspace/WorkspaceAutosaver.swift` | 延遲合併存檔（0.5 秒），背景佇列寫檔 |
| `Workspace/GitBranchReader.swift` | 讀 `.git/HEAD` 取得 branch（支援 worktree），在背景執行 |
| `UI/MainWindowController.swift` | 主視窗組裝（Sidebar／內容／Inspector 三欄）、工具列、Focus Mode、所有選單指令與啟用狀態 |
| `UI/AttentionMenu.swift` | 打開鈴鐺選單時組合四段項目，將選取的項目交給主視窗跳轉 |
| `UI/WorkspaceSidebarViewController.swift` | Workspace 清單、右鍵選單、鍵盤操作、Projects／Worktrees 選單（⇧⌘O／⌥⌘O） |
| `UI/WorkspaceContentViewController.swift` | Tab 列（放在標題列的工具列項目）、終端機區域、底部狀態列（作用中終端機、branch、目錄）；沒有獨立標頭，Workspace 名稱只在 Sidebar 選取列 |
| `UI/DesignTokens.swift` | 共用間距（4pt 基準；內容區與 Inspector 左側起點 12pt，Sidebar 依 source list 實測的 16pt 對齊）與字級（區段標題 / 說明 / 內文 / 列名稱 / 數字指標） |
| `UI/InspectorViewController.swift` | 右側 Inspector（預設收起，側欄材質）：AI 工作台，只放 `AgentWorkbenchView`（`UI/AgentWorkbenchView.swift`），目前 Workspace 每個 Claude Code／Codex 窗格一張卡片（`AgentPaneCardView`），點卡片切換到那個窗格 |
| `Workspace/GitWorktree.swift` | 執行並解析 `git worktree list --porcelain` |
| `UI/TerminalAreaView.swift` | 扁平排版所有 Pane 與分隔線，控制可見度 |
| `UI/WorkspaceActions.swift` | 需要確認的操作（關閉、刪除）與對話框，選單、Sidebar、內容區共用 |

相依方向：`App → UI → Workspace → Terminal（協定）← Terminal/Ghostty`。Workspace 層不 import GhosttyKit，UI 層也只透過 `TerminalSession` 協定取得 View。

## 3. 資料模型

```swift
struct WorkspaceDocument: Codable {        // 持久化的根
    var schemaVersion: Int                 // 目前為 1
    var projects: [ProjectModel]
    var workspaces: [WorkspaceModel]       // 陣列順序即 Sidebar 順序（⌘1~9）
    var selectedWorkspaceID: WorkspaceID?
}

struct WorkspaceModel: Codable {
    let id: WorkspaceID
    var name: String
    var projectID: ProjectID?              // 可選，不強制綁定 Project
    var workingDirectory: String
    var settings: WorkspaceSettings        // defaultCommand、environment
    var tabs: [TerminalTabModel]
    var selectedTabID: TabID?
    var sessions: [SessionID: SessionMetadata]
    let createdAt: Date
    var updatedAt: Date
}

struct TerminalTabModel: Codable {
    let id: TabID
    var layout: SplitTree                  // 分割版面（含比例）
    var activePaneID: PaneID
    var paneSessions: [PaneID: SessionID]
}

struct SessionMetadata: Codable {
    let id: SessionID
    let workspaceID: WorkspaceID
    var configuration: TerminalSessionConfiguration   // 啟動時的目錄、指令、環境變數
    var lastWorkingDirectory: String?      // Shell 回報的最後目錄（OSC 7）
    var lastTitle: String?
    var state: SessionState                // 見 WORKSPACE_LIFECYCLE.md
    var failureReason: String?
    let createdAt: Date
    var lastActivityAt: Date
}
```

**不保存**：`NSView`、libghostty 指標、程序 handle 等任何執行期狀態。

**環境變數的優先順序**（後者覆蓋前者）：Project → Workspace settings → Session configuration。

**編輯設定**：設定畫面（`UI/WorkspaceSettingsSheet.swift`）只處理 `WorkspaceSettingsDraft`，由 `WorkspaceManager.settingsDraft(for:)` 產生、`applySettings(_:to:)` 一次套用，畫面不直接修改模型。規則：

- 只影響之後啟動的終端機；執行中的程序不中斷。
- 名稱空白時保留原名；預設指令空白表示登入 Shell；工作目錄必須存在。
- 已關聯 Project 的 Workspace 改工作目錄時維持原本的 Project（Workspace 可以指向 Project 的子目錄）；新關聯時沿用同目錄的既有 Project。解除關聯不刪除 Project。
- 環境變數以 `EnvironmentText` 解析多行 `KEY=VALUE`；名稱不合法、缺少 `=`、重複定義時拒絕儲存並顯示行號。存檔後註解與空行不保留。

## 4. 狀態管理

- `WorkspaceManager` 持有 `WorkspaceDocument`（值型別），所有變更都經過它的方法，修改後呼叫 `commit`：
  1. 排程自動存檔；
  2. 透過 `onChange` 發出 `WorkspaceChange.list`（清單、名稱、選取）或 `.content(WorkspaceID)`（Tab、Pane、Session）。
- `MainWindowController` 訂閱 `onChange`，重繪 Sidebar 與內容區。UI 不直接修改模型。
- 終端機事件（標題、目錄、焦點、程序結束、libghostty 的 Tab / Split 快捷鍵）由 `WorkspaceManager` 以 `TerminalSessionDelegate` 接收。
- 所有模型與 UI 都在 `@MainActor`。只有寫檔與讀 Git branch 在背景執行。
- 最低支援 macOS 13，因此不使用 `@Observable`，改用單一 `onChange` 回呼。

## 5. 持久化策略

| 項目 | 做法 |
|---|---|
| 位置 | `~/Library/Application Support/<bundle id>/workspaces.json`（Debug 版為 `dev.splex.Splex.debug`） |
| 格式 | JSON，`prettyPrinted` + `sortedKeys`，日期 ISO 8601 |
| 寫入時機 | 每次變更後延遲 0.5 秒合併寫入；結束 App 時同步寫入最新狀態 |
| 原子寫入 | `Data.write(options: .atomic)`：先寫暫存檔再替換，寫到一半當機不會留下殘缺檔案 |
| 讀取失敗 | 解碼失敗或版本過新時，原檔改名為 `workspaces.unreadable-<時間>.json` 保留，App 以空白設定啟動並顯示提示，不會崩潰 |
| 版本遷移 | 先讀 `schemaVersion`；比目前新則拒絕覆蓋（備份後改用空白設定）；比目前舊則經 `WorkspaceRepository.migrate` 逐步轉換（目前只有第 1 版） |
| 目錄不存在 | 存檔時自動建立；無法建立時本次執行不存檔並提示使用者 |

## 6. UI

- **Sidebar**：清單順序固定（不因狀態重排，⌘ 數字才不會跑掉）；每列顯示名稱、目錄、執行中數量、⌘1~9 提示。方向鍵切換，Return 把焦點交回終端機。右鍵選單：重新命名、關閉（結束終端機）、刪除。
- **標頭**：名稱、目前終端機目錄、Git branch、執行中數量、Project 名稱；有已結束的終端機時顯示「重新啟動已結束的終端機」。
- **Tab 列**：放在標題列（工具列項目），一律顯示；Focus Mode 下只有一個 Tab 時隱藏，Git 歷史或審閱畫面開著時也隱藏。
- **終端機區域**：所有終端機 View 都是同一個容器的直接子 View（扁平排版）。切換 Workspace / Tab 只切換 `isHidden` 與 frame，不會把 View 移到別的父 View，因此焦點與輸入法狀態不會遺失。不可見的終端機設定 `isVisible = false`（libghostty occlusion），暫停繪製以節省資源。
- 多個 Pane 時，作用中的 Pane 以強調色外框標示；分隔線可拖曳調整比例。

## 7. 快捷鍵

| 功能 | 快捷鍵 | 與 Ghostty 預設的關係 |
|---|---|---|
| 新增 Workspace | ⌘N | 覆蓋 `new_window`（Splex 只有單一主視窗） |
| 切換到 Workspace 1~9 | ⌘1~⌘9 | 覆蓋 `goto_tab`（Tab 改用 ⌘⇧[ / ⌘⇧]） |
| 上一個 / 下一個 Workspace | ⌃⌘[ / ⌃⌘] | macOS 上無衝突 |
| 重新命名 Workspace | ⌘⇧R | 無衝突 |
| Workspace 設定 | ⌘I | Ghostty 預設未使用 |
| 關閉 Workspace（結束其中的終端機） | ⌘⇧W | 覆蓋 `close_window`，語意相近 |
| 新增 / 關閉 Tab | ⌘T / ⌥⌘W | 與 Ghostty 相同 |
| 上一個 / 下一個 Tab | ⌘⇧[ / ⌘⇧] | 與 Ghostty 相同 |
| 切換到 Tab 1~9 | ⌃1~⌃9 | Ghostty 預設未使用；在送進終端機之前攔截 |
| 向右 / 向下分割 | ⌘D / ⌘⇧D | 與 Ghostty 相同 |
| 上一個 / 下一個窗格 | ⌘[ / ⌘] | 與 Ghostty 相同 |
| 選擇上 / 下 / 左 / 右方窗格 | ⌘⌥ + 方向鍵 | 與 Ghostty `goto_split` 相同 |
| 移動分隔線 10 點 | ⌘⌃ + 方向鍵 | 與 Ghostty `resize_split` 相同 |
| 平均分配窗格大小 | ⌘⌃= | 與 Ghostty `equalize_splits` 相同 |
| 放大窗格 / 還原 | ⌘⇧↩ | 與 Ghostty `toggle_split_zoom` 相同 |
| 關閉窗格 | ⌘W | 與 Ghostty `close_surface` 相同 |
| 跳到上一個 / 下一個提示列 | ⌘↑ / ⌘↓ | 由 Ghostty 預設的 `jump_to_prompt` 快捷鍵處理 |
| 顯示或隱藏 Sidebar | ⌘B | 與 VS Code、Xcode 等編輯器相同 |
| 顯示或隱藏 Inspector | ⌃⌘I | 與 Sidebar 一致；Ghostty 的 Terminal Inspector 尚未支援 |
| Focus Mode | ⌥⌘F | Ghostty 預設未使用；避開系統全螢幕 ⌃⌘F |
| 從 Project / Worktree 開啟 | ⇧⌘O / ⌥⌘O | Ghostty 預設未使用 |
| 移到 Workspace 清單 | ⇧⌘L | Ghostty 預設未使用；刻意避開 ⌘0（Ghostty 的 reset_font_size） |

選單的 ⌘ 組合鍵優先於 Ghostty 設定檔；選單沒有綁定的組合鍵（例如 ⌘K 清除畫面）仍由 libghostty 處理。使用者在 Ghostty 設定檔自訂的 `new_tab`、`new_split`、`goto_split`（含上下左右）、`resize_split`、`equalize_splits`、`toggle_split_zoom`、`close_tab` keybind 會轉送到 `WorkspaceManager` 執行。

版面操作的規則：

- 依方向選擇窗格以畫面位置判斷，到邊緣不循環；同距離的候選中選邊緣最對齊的一個。
- 調整大小移動的是包含作用中窗格、且方向相符的最近一層分隔線，比例限制在 0.1~0.9。
- 放大狀態存在 `TerminalTabModel.zoomedPaneID`（會保存）；切換到其他窗格、在放大中分割、或關閉被放大的窗格時自動還原。
- 非作用中窗格依 Ghostty 設定 `unfocused-split-opacity`（預設 0.7）與 `unfocused-split-fill`（預設背景色）覆蓋半透明顏色。

## 8. 未來整合：Mission Control（目前不實作）

```
Workspace（我在哪個工作環境？）
└── Missions（我正在完成什麼任務？）
    └── Mission：AI Agent、Git Worktree、Terminal Sessions、Task State
```

為此預留的設計：

- Session 以穩定的 `SessionID` 識別，且與 Pane 分離。Mission 未來可以參照一組 `SessionID`，不需要知道它們顯示在哪個 Pane。
- AI Agent 只是 Session 中執行的工作負載。`SessionMetadata.configuration.command` 已能指定啟動指令（例如 `claude`），不需要特殊型別。
- `WorkspaceModel` 是 `Codable` 且有 `schemaVersion`。新增 `missions` 欄位時，透過遷移步驟補上預設值即可。
- Workspace 核心不依賴 Mission：Mission 應作為獨立模組讀取 `WorkspaceManager` 的資料，而不是讓 `WorkspaceModel` 依賴 Mission 型別。

## 9. 部門

`DepartmentCenter` 是部門資料的變更入口，所有操作都在 `@MainActor` 上執行。部門記錄名稱、職責、`WorkspaceID`、agent 種類、可選的 `PaneID`、分頁來源及建立時間。一個 Workspace 最多有一個部門，全體最多八個。窗格重啟時會換 `SessionID`，部門仍以原來的 `PaneID` 識別。

一段對話固定由兩個部門參與，記錄主題、狀態、部門訊息次數與上限。刪除部門或其 Workspace 時，相關的未結束對話會結束，參與部門的名稱和往來紀錄會保留。已結束的對話保留最近結束的 50 段。往來紀錄依加入順序收錄訊息與系統紀錄，每個收件部門各有一份送達狀態。中心會優先安排使用者的訊息，每個收件部門同時最多有一則送出中。傳給使用者的訊息則列在「等你決定」。

單段暫停與全部暫停分開保存。按全部繼續後，單段暫停仍要個別繼續。每累計十則部門訊息就暫停對話，使用者繼續時再增加十則額度。取下一則訊息時也會檢查參與部門的 5 小時用量，達 80% 就暫停。使用者在重置前按繼續時，該時段的用量會略過到重置時間為止。若按繼續時重置時間已到，會略過重置時間相同的讀數，直到讀到不同的重置時間。這項設定在重新開啟 Splex 後仍會保留。

`Department.markNumber` 與 `DepartmentParticipant.markNumber` 分別儲存部門與對話參與部門的窗格印記編號。新部門取 1 到 8 中最小的未使用編號，建立對話時將編號與名稱一併存入參與部門資料。移除部門後可以重用編號，舊對話仍從自己的參與部門資料讀取印記。

兩處欄位都可省略，存檔版本維持 1。載入時先保留各合法編號第一次出現的部門，再依存檔順序將尚未使用的編號補給缺少、重複或超出範圍的部門。再按部門 ID 補齊對話中缺少或超出範圍的編號。已移除的參與部門保留合法的原編號，沒有合法編號時留空。補值後隨存檔保存。

`departments.json` 位於 `~/Library/Application Support/<bundle id>/`，與 `tasks.json` 同資料夾。每次變更會透過 `VersionedJSONFile` 原子寫入。解碼時會略過無法讀取的個別部門、對話和往來紀錄。若有對話因部門資料無法讀取而缺少參與部門，會保留紀錄並結束該段對話。整份檔案無法讀取時，會備份成 `departments.unreadable-<時間>.json` 並從空白資料開始。

重新開啟 Splex 時，「送出中」的訊息會改成「沒有確認收到」。進行中的對話只要仍有等待送出、保留中或沒有確認收到的訊息，就會以「重新開啟 Splex」為原因暫停。使用者可對沒有確認收到的訊息選擇重送或視為已送達，並另行繼續已暫停的對話。
