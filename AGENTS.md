# Splex 專案規範

Splex 是以 Swift、AppKit 和 libghostty 打造的 macOS 原生終端機，支援 Workspace、Git worktree 與 Claude Code、Codex 等 agent 的管理。

## 目錄地圖

| 路徑 | 職責 |
| --- | --- |
| `App/` | App 進入點、生命週期與相依性組裝。 |
| `UI/` | 主視窗、選單、Sidebar、Tab 列、Inspector 與窗格版面。 |
| `Workspace/` | Workspace、Tab 與窗格模型、工作階段管理及持久化。 |
| `Terminal/` | 終端機引擎與工作階段的協定，及 `Terminal/Ghostty/` 的 libghostty 實作。 |
| `Control/` | `splex` 指令的 App 端，負責 Unix socket、請求處理與 agent 協調。 |
| `Shared/` | App 與 CLI 共用的控制協定、指令解析及 socket 用戶端。 |
| `Tests/SplexTests/` | 單元測試、整合測試與測試輔助程式。 |

## 新 worktree 準備

1. 確認目前位於任務 worktree。用 `git worktree list` 找出主工作樹並確認它的 `Vendor/` 已備妥建置產物。主工作樹的首次建置流程見 [README.md](README.md) 的「快速開始」。
2. 在任務 worktree 的 `Vendor/` 中，將 `GhosttyKit.xcframework`、`GhosttyResources`、`.ghosttykit-build-key` 分別以 symlink 指向主工作樹 `Vendor/` 下的同名路徑。這三項是 Git 忽略的建置產物。已有正確的連結就直接使用。
3. 保持 `Vendor/ghostty` 為空目錄。它是 Git submodule，改成 symlink 會讓 `git status` 報錯。任務 worktree 共用 Ghostty 產物，請勿在此執行 `./Scripts/dev.sh setup` 初始化 submodule 或重建產物。
4. 用 `ls -ld Vendor/GhosttyKit.xcframework Vendor/GhosttyResources Vendor/.ghosttykit-build-key` 核對連結目標，再用 `git status --short` 確認沒有 Vendor 變更。

## 建置與測試

從任務 worktree 根目錄執行。每次呼叫 `xcodebuild` 都指定 `DEVELOPER_DIR`，並用 `-derivedDataPath` 將 DerivedData 放在 worktree 外。範例的 `dd-my-task` 請換成派工單指定的目錄，或使用該 worktree 專用的名稱。

```bash
SPLEX_DERIVED_DATA=/private/tmp/splex-dispatch/dd-my-task

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild build -project Splex.xcodeproj -scheme Splex \
  -derivedDataPath "$SPLEX_DERIVED_DATA"

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild test -project Splex.xcodeproj -scheme Splex \
  -derivedDataPath "$SPLEX_DERIVED_DATA" \
  -only-testing:SplexTests/StatusConsistencyTests
```

要跑整個測試套件，移除 `-only-testing:…`，並移除前一行結尾的反斜線。README 所列的 `./Scripts/dev.sh build` 和 `./Scripts/dev.sh test` 會把 DerivedData 放在 repo 內，任務 worktree 請使用上方指令。

## 開發規則與操作限制

- 專案採用 Swift 6 嚴格並行檢查。UI 與 libghostty API 呼叫放在 `@MainActor`。
- Xcode 使用 `fileSystemSynchronized` 群組，在既有同步目錄中新增 Swift 檔不用修改 `Splex.xcodeproj`。
- 測試不可讀寫使用者的 `~/.claude` 或 `~/.codex`。將暫存家目錄注入受測物件，可參考 [CodexHomeFixture](Tests/SplexTests/CodexHomeFixture.swift)。測試中不要用 `setenv` 修改程序環境。
- 禁止啟動或安裝 Splex App，包括執行 `./Scripts/dev.sh run`、`./Scripts/dev.sh install`。不要結束任何 Splex 或 agent 程序，也不要用 `splex` 對使用者的 App 送出控制指令。由 Splex 開啟的部門可以用 `splex dept list`、`send`、`log`。
- 新增的程式註解與文件使用繁體中文（台灣用語），修改既有檔案時沿用原本語言。
- 主線分支是 `main`。Commit 格式為 `Type(Scope): 英文主旨`，內文寫明改動原因。`remote.origin.pushurl` 已封鎖推送，agent 只做本機 commit。

## 先讀的文件

- [README.md](README.md) 有功能、系統需求與開發流程。
- [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md) 說明模組分層與 Ghostty、控制通道的整合。
- [Docs/WORKSPACE_ARCHITECTURE.md](Docs/WORKSPACE_ARCHITECTURE.md) 說明 Workspace 資料模型、狀態管理與持久化。
- 變更 UI 前，先讀 [DESIGN.md](DESIGN.md) 的視覺與互動規則。
