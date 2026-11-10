# 長指令完成提示設計

> 狀態：設計已由使用者逐段確認（2026-11-10～11，brainstorming）；2026-11-11 經對抗檢視修訂，使用者拍板 D1～D7 全部採納守方建議（第 12 節）。尚未實作。比較頁保留在 `.superpowers/brainstorm/27893-1794326527/content/`（`command-tracking.html`、`rules-and-text.html`）。

## 1. 目的

Splex 已經會在 AI agent 等你時標示「需要注意」（WAIT），但一般指令還不會：在背景窗格跑 `xcodebuild test`、`./Scripts/dev.sh install` 這類要跑幾分鐘的指令時，只能一直切回去看跑完了沒有。

libghostty 在 shell integration 回報指令結束時會發出 `GHOSTTY_ACTION_COMMAND_FINISHED`（結束碼與耗時），Splex 目前沒有接。這份設計把它接進既有的「需要注意」流程，讓「哪個在等我」從 AI agent 延伸到一般指令。

成功的樣子：

- 在背景窗格跑 `xcodebuild test` 後切到別的 Workspace；跑完時 Sidebar 那一列變成 WAIT（成功）或 FAIL（失敗），第二行說明是哪個指令、結束碼與耗時（同一個 Workspace 沒有其他 WAIT 時；有的話列上仍是 WAIT，第二行照樣顯示這筆，見第 4.4 節）；`⇧⌘U` 跳得過去；App 在背景時跳 macOS 通知。
- 跑不到門檻（預設 10 秒）的指令完全不打擾。
- 在背景跑的 `claude -p`、`codex exec` 等批次 AI 工作跑完也會提示；互動式 `ssh` 結束不重複提示（SSH 清單已經顯示未連線）。

## 2. 範圍

**包含**

- 接收 `GHOSTTY_ACTION_COMMAND_FINISHED`，轉成「需要注意」：成功 WAIT、失敗 FAIL。
- 執行中定期記錄每個窗格的前景指令，用來排除互動式 `ssh`、顯示指令名稱。
- 設定視窗的開關與門檻秒數。
- 說明面板、設定說明、相關文案與文件更新。

**不包含**

- 任務窗格、「重開 App 接回對話」的 AI 窗格、Workspace「預設指令」窗格，以及 `exec zsh` 之後的 shell（沒有 shell integration，見第 11 節）。修正啟動方式另立一項。
- `ssh`、`docker exec` 等前景程式裡面的 shell 送出的指令事件（例如遠端主機有 shell integration 時，遠端每個指令結束的事件）。
- 背景工作（`&`）跑完。
- 偵測 shell integration 是否啟用、沒啟用時警告。
- 讀取 Ghostty 自己的 `notify-on-command-finish`、`notify-on-command-finish-action`、`notify-on-command-finish-after`：以 Splex 設定視窗為準。
- 正在看的窗格跑完時的提示音或其他回饋。
- 把畫面上看得到、但不是作用中的分割窗格當成正在看（它們算背景，和響鈴一致）。
- 新的狀態顏色或狀態字（沿用 WAIT、FAIL）。
- 修改 libghostty。

## 3. 已拍板的決定

| # | 決定 | 原因 |
|---|---|---|
| 1 | 執行中每 2 秒左右記錄前景程序的 argv，事件到了取「這個指令執行期間」記到的最後一筆判斷（比較頁方案 1） | 用的是 Splex 其他地方同一套 argv 判斷，alias 也認得；不用改 libghostty。用終端機標題會被程式與遠端 shell 改寫，改 libghostty 要長期維護修補 |
| 2 | 所有跑超過門檻的指令都提示，只排除**互動式** `ssh`（`SSHCommand.detect` 認得出的）；AI CLI 不排除（D1、D2） | 互動式 AI CLI 幾乎都是使用者在窗格裡 `/exit` 結束，當下正在看，本來就不會提示；排除只會擋掉在背景跑的 `claude -p`、`codex exec`，而它們跑完後沒有其他提示。互動式 `ssh` 斷線時 SSH 清單已顯示未連線；非互動 `ssh host make test`、`ssh -N` 隧道不在清單上，提示有用 |
| 3 | 「背景窗格」沿用既有定義：不是正在看的窗格（`viewedSessionID`）；App 不在前景時全部都算（D3） | 和響鈴、通知一致；同畫面不要有兩套規則，點一下就清 |
| 4 | 成功 WAIT、失敗 FAIL | 沿用既有狀態與顏色，DESIGN.md 的 The One Plate Rule 不受影響 |
| 5 | 看到就清，在窗格裡輸入也清 | 和響鈴一致；不是「輪到你」的回答完成 |
| 6 | 系統通知沿用既有開關 | 不另外增加開關 |
| 7 | 設定視窗新增開關與秒數：預設開啟、10 秒；5–3600 秒；欄位旁的箭頭每次加減 1（D5） | 10 秒避開 `git pull` 這類稍慢但不在意的指令；下限 5 秒大於取樣間隔（2–2.5 秒）加上餘裕，低於取樣間隔時名稱與排除會失準；5 秒也是 Ghostty `notify-on-command-finish-after` 的預設值 |
| 8 | 文字格式「指令失敗（結束碼 65，45 秒）：xcodebuild -scheme Splex test」（比較頁第 1 題 C） | Sidebar 最窄時第二行約 150pt、最多 2 行，結果與耗時放前面才不會被截掉；系統通知沒有狀態字，開頭要寫成功或失敗 |
| 9 | 結束碼 130（SIGINT）、143（SIGTERM）、145（SIGSTOP）、146（SIGTSTP，Ctrl+Z）不提示；其他非 0 是 FAIL（第 2 題 A、D7） | 按 Ctrl+C 後馬上切走、在別的窗格 `kill` 掉、暫停的，都是使用者自己停的，而且暫停不是結束；137（被強制結束）仍是失敗 |
| 10 | 一行有多個指令時顯示最後記到的（第 3 題 A） | `make build && make test` 不論哪一步失敗都指到失敗的那個；`;`、`||` 不保證，見第 11 節 |
| 11 | 跑超過門檻卻沒記到指令時，照樣提示、不寫名稱（第 4 題 A） | 會被排除的只有互動式 `ssh`，它跑超過門檻（≥ 5 秒）幾乎一定會被記到（只有 App Nap 拉長取樣間隔時可能漏掉）；沒記到的通常是 `sudo …` 或以 subshell 開頭的管線 |
| 12 | 前述三種窗格與 `exec zsh` 之後不會提示，寫進已知限制 | 修正要改任務啟動、接回對話與預設指令，超出範圍 |
| 13 | 不偵測 shell integration，設定說明寫明需要它 | 預設設定會自動載入 |
| 14 | 列上的狀態取彙總（WAIT 高於 FAIL），第二行顯示最新一筆提示，兩者可能不同級（D4） | 沿用既有行為（子代理失敗配響鈴也一樣）；第二行顯示最新那一筆資訊價值最高 |
| 15 | 不讀 Ghostty 的 `notify-on-command-finish*`，文件寫明（D6） | 它的開關預設是 `never`，照著讀等於功能預設關閉 |

## 4. 行為規則

### 4.1 什麼時候提示

收到某個窗格的 `COMMAND_FINISHED` 時，依序判斷：

0. **事件來源：** 當下讀一次前景程序的 argv。讀得到、而且不是互動式 shell（`ProcessArguments.isInteractiveShell`）時，事件是前景程式裡面的 shell 送的（本機 shell 的 precmd 只在它自己是前景時才會執行），**丟掉，不提示，也不動這個窗格的紀錄**。讀不到時當成本機 shell 送的，繼續判斷。
1. 取出並清掉這個窗格的紀錄（之後不論有沒有提示）。
2. 設定開啟。
3. 耗時 ≥ 門檻秒數（耗時來自 libghostty，用 awake 時鐘計時，`Vendor/ghostty/src/Surface.zig:1175`；電腦睡眠的時間不算）。
4. 結束碼不是 130、143、145、146。
5. 紀錄只採用這個指令執行期間的取樣：取樣時間 ≥ 事件時間 − 耗時 − 0.5 秒，否則當成沒記到（避免沿用前一個指令的舊紀錄，例如遠端 shell 用掉了 libghostty 的計時，`ssh` 結束時沒發事件）。
6. 記到的指令不是互動式 `ssh`（`SSHCommand.detect(arguments:)` 不是 nil）。沒記到時這條算成立。
7. 不是正在看的窗格（`viewedSessionID`；被 Git 歷史或審閱蓋住時不算正在看，沿用既有規則）。這條在 `WorkspaceManager` 判斷，其餘在 tracker。

### 4.2 結束碼與狀態

| 結束碼 | 結果 | 狀態 |
|---|---|---|
| 0 | 完成 | WAIT |
| 130、143、145、146 | 使用者自己停的，不提示 | — |
| 其他非 0（1、2、65、137…） | 失敗 | FAIL |
| 沒有結束碼（nil） | 完成 | WAIT |

這個 commit 的 libghostty 在 OSC 133;D 沒帶結束碼時當成 0、超出 0–255 時當成 1（`Vendor/ghostty/src/termio/stream_handler.zig:1493-1494`），`ghostty.h` 註解說的 -1 實際上不會出現。`CommandResult` 仍把 -1 轉成 nil 當防禦，nil 和 0 同樣處理。

### 4.3 記錄前景指令

- `WorkspaceManager.refreshStatuses()` 每一輪對每個開著的窗格讀一次 `foregroundArguments`（前景程序的原始 argv，讀不到時 nil），交給 tracker，tracker 同時記下取樣時間（`ProcessInfo.systemUptime`，和 libghostty 的 awake 時鐘一樣不含睡眠）。
- tracker 收到 nil 或互動式 shell 的 argv 時保留上一筆，不覆蓋。所以一行多個指令時，留下的是最後一個被讀到的非 shell 指令。
- 間隔約 2–2.5 秒（`Workspace/AgentMonitor.swift:16`、`:67`）；有 AI 窗格時要等非同步讀取完成才會呼叫 `refreshStatuses()`（`AgentMonitor.swift:192`）；App Nap 時可能更久。前景 argv 每次都重新讀，不能用 pid 快取（exec 換程式時 pid 不變）。
- 跑不到一次取樣的指令沒有名稱；最後一次取樣之後才換上的指令可能顯示成前一個（例如 `make test` 跑不到 2 秒就失敗時顯示 `make build`）。接受這個誤差。

### 4.4 顯示文字

Sidebar 第二行（`UI/WorkspaceSidebarViewController.swift:563`）、「需要注意」選單（`UI/AttentionMenu.swift:72`）與系統通知內文（`UI/AttentionNotifier.swift:121`）共用 `AttentionReason.summary`：

| 情況 | 文字 |
|---|---|
| 失敗 | `指令失敗（結束碼 65，45 秒）：xcodebuild -scheme Splex test` |
| 完成 | `指令完成（3 分 2 秒）：./Scripts/dev.sh install` |
| 沒記到指令 | `指令完成（25 秒）`、`指令失敗（結束碼 1，25 秒）` |

- 耗時格式沿用 `AgentPaneSummary.elapsed` 的規則（抽成 `ElapsedText`）：未滿 1 分鐘「N 秒」，未滿 1 小時「N 分 M 秒」，其餘「N 小時 M 分」；秒數無條件捨去。
- 指令文字整理（輸入是記到的原始 argv）：
  1. 去掉空字串元素（npm 改寫程序標題後讀到的是 `["npm run wait", "", "", ""]`）。
  2. 第一個元素是直譯器、而且後面還有元素、下一個不是以 `-` 開頭時，去掉第一個元素；重複到不符合為止。直譯器由 `ProcessArguments.isInterpreter(_:)` 判斷：既有的互動式 shell 清單（`Terminal/ProcessArguments.swift:38-40`），加上 `env`、`node`、`bun`、`deno`、`python`（含 `python3`、`python3.12` 這類版本後綴與 macOS CLT 的 `Python`）、`ruby`、`perl`；比對檔名、不分大小寫。例如 `/bin/bash ./Scripts/dev.sh install` 變成 `./Scripts/dev.sh install`；`.../Python.app/Contents/MacOS/Python nap.py` 變成 `nap.py`；`python3 -m pytest` 不變。
  3. 整理後第一個元素是絕對路徑時只留檔名，例如 `/Applications/Xcode.app/.../usr/bin/xcodebuild -scheme Splex test` 變成 `xcodebuild -scheme Splex test`；相對路徑照原樣。
  4. 用空白串起來；換行、tab、ESC 等空白與控制字元一律換成空白，連續空白合併成一個，去掉頭尾空白（`bash -c "$(curl …)"` 的參數是整份多行腳本）。
  5. 超過 80 個字元時截斷，結尾加「…」（「需要注意」選單不換行，太長會把選單撐寬）。
- Sidebar 的截斷與換行照既有規則（需要注意列 74pt、第二行最多 2 行、截斷最後一行）。
- 列上的狀態是 Workspace 所有窗格的彙總（`SessionStatus.summary`，WAIT 高於 FAIL），第二行是這個 Workspace 最新的一筆提示（`WorkspaceManager.swift:1021-1026`），兩者可能不同級：例如 claude 回答完成（WAIT，輸入前一直留著）的同時另一個窗格指令失敗，列上是 WAIT 色塊、第二行是「指令失敗……」。這是既有行為，照舊。

### 4.5 清除與取代

- 看到（成為正在看的窗格）或在窗格裡輸入就清掉：`AttentionReason.clearsWhenSeen` 回傳 true，走既有的 `reconcileAttention()` 與 `terminalSessionDidReceiveUserInput`。
- 同一個窗格只留最新一筆（`AttentionQueue.raise`）：新的長指令提示取代同窗格的響鈴或前一個長指令提示，反之亦然。zsh integration 的 `_ghostty_precmd` 排在 precmd 最後（`Vendor/ghostty/src/shell-integration/zsh/ghostty-integration:192`），使用者 precmd 發出的響鈴會比指令結束事件先到，所以結果是長指令提示取代響鈴。
- 系統通知照 `raiseAttention` 既有規則：內容不同才發；前後兩筆只要有一筆是 agent 類、而且相隔不到 5 秒就合併、不再發系統通知（`WorkspaceManager.swift:1249-1252`），例如 claude 回答完成後馬上 `/exit`。長指令提示本身不是 agent 類。系統通知的 identifier 是窗格的 `SessionID`，同一個窗格連續兩則時通知中心只留最新一則。
- 窗格關閉、Shell `exit`、Workspace 關閉時，`reconcileAttention()` 呼叫 `tracker.retain { sessions.isLive($0) }` 清掉紀錄（和 `lastVisitedAt` 同一處，`WorkspaceManager.swift:1309`）；之後才到的事件在 `location(of:)` 就找不到窗格，直接丟掉。

## 5. 設定

設定視窗（Splex › 設定…）在「狀態列用量」與「系統通知」之間新增一組：

```
    長指令：  [✓] 長指令結束時提示    跑超過 [ 10 ]⇅ 秒
              背景窗格的指令跑超過設定秒數、結束時標成需要注意：成功 WAIT、失敗 FAIL。
              不含互動式 ssh；需要 shell integration；不讀 Ghostty 的 notify-on-command-finish 設定。
```

- 勾選框標題是完整句「長指令結束時提示」；同一列後段是「跑超過」、秒數欄位、`NSStepper`、「秒」。秒數欄位與箭頭的 accessibilityLabel 是「提示門檻（秒）」。Tab 鍵順序：勾選框 → 秒數欄位。說明文字沿用其他組的寫法（`Typography.text`、`secondaryLabelColor`、寬度上限 300）。
- 秒數是整數 5–3600（範圍常數放在 `CommandFinishRule`）；箭頭每次加減 1，按了立刻寫入並更新欄位。
- 秒數欄位是一般 `NSTextField`，不掛 `NumberFormatter`，比照 `UI/ProjectChecksSheet.swift:93-105` 用 `Int()` 解析：按 Enter、離開欄位、關閉設定視窗（關閉前先 `makeFirstResponder(nil)` 結束編輯）時寫入；不是整數或超出範圍時退回上一個有效值，不寫入。
- 取消勾選時秒數欄位與箭頭停用。
- 改了立刻生效：`WorkspaceManager` 在每個事件到達時才讀設定，下一個結束的指令就套用。
- 關閉時，已經出現的長指令提示不收回，照樣看到就清；之後不再提示。指令紀錄照常記錄，中途打開也能正確判斷正在跑的指令。
- 和「系統通知」各自獨立：關掉系統通知時長指令仍在 Sidebar 標示，只是不跳 macOS 通知。
- 「系統通知」的說明文字補上「長指令結束」：「終端機需要注意時（例如 Claude Code 等你授權或回覆、回答完成、子代理失敗、長指令結束、響鈴）跳出 macOS 通知，點通知切到那個終端機。」
- 儲存在 UserDefaults：`SplexCommandFinishNotices`（Bool，預設 true）、`SplexCommandFinishMinimumSeconds`（Int，預設 10；讀到範圍外的值時夾回範圍內）。讀寫集中在 UI 層的 `CommandFinishPreferences`，和 `NotificationPreferences` 同一層；Workspace 層不碰 UserDefaults。

## 6. 邊界情況

| 情況 | 行為 |
|---|---|
| 正在看的窗格 | 不提示、不發提示音；紀錄照樣清掉 |
| App 不在前景 | 所有窗格都算背景，提示並發系統通知（既有規則） |
| 作用中窗格被 Git 歷史或審閱蓋住 | 不算正在看，會提示（既有規則） |
| 畫面上看得到但不是作用中的分割窗格 | 算背景，會提示；點一下就清（和響鈴一致） |
| `ssh`、`docker exec` 等前景程式裡面的 shell 送出事件 | 事件到達時前景不是互動式 shell，丟掉，不動紀錄（4.1 第 0 條） |
| 互動式 `ssh` 結束 | 紀錄是互動式 `ssh`，不提示 |
| 非互動 `ssh host make test`、`ssh -N -L …` 隧道斷線 | 照一般指令提示（例如 FAIL 結束碼 255） |
| `claude -p`、`codex exec`、互動式 claude 在背景結束 | 照一般指令提示 |
| `ssh` 結束卻沒發事件，留下舊紀錄 | 下一個指令結束時，舊紀錄落在時間窗外，當成沒記到 |
| `sudo …`（讀不到 root 程序的 argv）、以 subshell 開頭的管線（`{ make; } \| tee log`，leader 是 shell） | 照樣提示，不寫名稱 |
| argv 讀不到（程序剛好結束、權限不足） | 當成沒記到 |
| 巢狀互動式 shell | 不記錄；離開它要在窗格裡打 `exit`，那時正在看，不會提示 |
| 背景工作（`make test &`） | 送進背景的當下只有一個極短的事件，低於門檻；真正跑完時沒有事件，不提示 |
| Ctrl+Z 暫停（146） | 不提示 |
| `make test; echo done`、`make test \|\| say failed` | 結束碼來自最後一段，名稱可能是前一段（第 11 節） |
| 窗格關閉後才到的事件 | 找不到窗格，丟掉 |
| 重開 App | 不保存紀錄，和其他提示一樣只存在執行期間 |
| Debug 版與穩定版同時開 | 各自管自己的窗格 |

## 7. 架構

```
每一輪    AgentMonitor ─→ WorkspaceManager.refreshStatuses()
                             └─ tracker.observe(sessionID, arguments: session.foregroundArguments)

指令結束  libghostty GHOSTTY_ACTION_COMMAND_FINISHED
          ─→ GhosttyTerminalSession.handle(action:) ─→ delegate.terminalSession(_:didFinishCommand: CommandResult)
          ─→ WorkspaceManager ─→ tracker.finish(sessionID, result:, foreground: session.foregroundArguments, rule:)
          ─→ CommandCompletion? ─→ 不是正在看的窗格 ─→ raiseAttention(.command(completion))
                ─→ Sidebar／Tab／群組列／Dock 數量／⇧⌘U／系統通知（既有流程）
```

| 單元 | 位置 | 職責 | 依賴 |
|---|---|---|---|
| `CommandResult` | `Terminal/TerminalSession.swift`（新增） | 事件的翻譯結果：`exitCode: Int?`、`duration: TimeInterval`；Equatable | 無 |
| `CommandResult.init(_ raw: ghostty_action_command_finished_s)` | `Terminal/Ghostty/`（新增擴充） | -1 轉 nil、奈秒換成秒；純函式，可單元測試 | libghostty header |
| `TerminalSessionDelegate.terminalSession(_:didFinishCommand:)` | `Terminal/TerminalSession.swift`（新增，預設空實作） | 指令結束通知，無回傳值 | `CommandResult` |
| `TerminalSession.foregroundArguments` | 同上（新增，協定擴充預設 nil） | 前景程序的原始 argv；讀不到時 nil；每次讀取都重新判斷 | 無 |
| `GhosttyTerminalSession` | 既有 | `handle(action:)` 新增 `GHOSTTY_ACTION_COMMAND_FINISHED`（一律回傳 true）；既有的 private `foregroundArguments` 改成協定要求的實作 | libghostty、`ProcessArguments` |
| `ProcessArguments.isInterpreter(_:)` | `Terminal/ProcessArguments.swift`（新增） | 第 4.4 節的直譯器判斷，共用既有的 shell 清單 | 無 |
| `CommandFinishRule` | `Workspace/CommandFinishTracker.swift`（新增） | 開關與門檻秒數，總是一起傳遞，打包成一個值；`static let default`（開啟、10 秒）與範圍常數 5–3600 | 無 |
| `CommandCompletion` | 同上 | 要提示的內容：`result: CommandResult`、`commandText: String?`；`status`（完成 `.waiting`、失敗 `.failed`）與 `summary` 從這兩者推算；Equatable | `ElapsedText` |
| `CommandFinishTracker` | 同上 | `observe(_:arguments:)`、`finish(_:result:foreground:rule:) -> CommandCompletion?`、`retain(where:)`；建構時注入時鐘（預設 `ProcessInfo.systemUptime`）；第 4.1 節第 0～6 條、第 4.2 節的分類（130、143、145、146）與第 4.4 節的文字整理都在這裡 | `ProcessArguments`、`SSHCommand.detect` |
| `ElapsedText` | `Workspace/ElapsedText.swift`（新增） | 秒數轉「N 秒／N 分 M 秒／N 小時 M 分」；`AgentPaneSummary.elapsed(from:to:)` 改成呼叫它，行為不變 | 無 |
| `AttentionReason` | `Workspace/WorkspaceAttention.swift` | 新增 `case command(CommandCompletion)`：`status`、`summary` 交給 `CommandCompletion`；`clearsWhenSeen` 為 true；`isAgent` 為 false | `CommandCompletion` |
| `WorkspaceManager` | 既有 | 持有 tracker；init 新增 `commandFinishRule: @escaping () -> CommandFinishRule = { .default }`（和 `isAppActive` 同一種注入方式）；`refreshStatuses()` 呼叫 `observe`；實作 `didFinishCommand`（4.1 第 7 條在這裡判斷）；`reconcileAttention()` 呼叫 `retain` | 上述單元 |
| `CommandFinishPreferences` | `UI/CommandFinishPreferences.swift`（新增） | UserDefaults 讀寫；`rule` 回傳 `CommandFinishRule`；沒有變更通知 | `CommandFinishRule` |
| `AppDelegate` | 既有 | 兩個建立 `WorkspaceManager` 的地方（`App/AppDelegate.swift:152`、`:170`）傳入 `commandFinishRule: { CommandFinishPreferences.rule }` | `CommandFinishPreferences` |
| `SettingsWindowController` | 既有 | 「長指令」一組；系統通知說明補字 | `CommandFinishPreferences` |
| `StatusLegendWindowController` | 既有 | WAIT 與 FAIL 的說明補上長指令 | 無 |

**介面原則：** tracker 對外三個方法，判斷規則、結束碼分類與文字整理都封裝在 `CommandFinishTracker` 與 `CommandCompletion` 裡；tracker 不讀 UserDefaults、不碰 UI 與 libghostty，規則全部能用單元測試涵蓋。「是不是正在看」屬於 `WorkspaceManager` 的既有判斷，不搬進 tracker。Ghostty 層只翻譯事件，和既有的響鈴、桌面通知寫法一致；130、143 等是商業規則，不放進 Terminal 層的 `CommandResult`。

**實作時要注意的地方：**

- **正在看的窗格仍要呼叫 `finish`：** 紀錄要清掉，只是不提出提示。
- **`foreground` 參數：** `didFinishCommand` 收到時同步讀一次 `session.foregroundArguments` 傳給 `finish`，不能用最後一次取樣代替。
- **設定視窗寫死的列號：** `UI/SettingsWindowController.swift:81-90` 用 `grid.row(at:)` 寫死列號（`usageEmptyNoteRow`、`permissionWarningRow`、群組間距），插入新的一組後會指錯列；改成依 view 找列（`grid.cell(for:)?.row`）或直接持有列物件。
- **`StatusLegendWindowController` 的文字：** 目前 WAIT 是「輪到你：claude 等你授權或回覆、回答完成、響鈴或送出通知」，FAIL 是「啟動失敗或子代理失敗」（`UI/StatusLegendWindowController.swift:59-60`），各補上長指令。
- **`FakeTerminalSession`：** 它的 `codingAgent`、`sshCommand`、`isAtShellPrompt` 是各自獨立的屬性（`Tests/SplexTests/FakeTerminalEngine.swift:43-53`），新增 `foregroundArguments` 後，測排除規則要設 argv，不要只設 `sshCommand`，避免假狀態自相矛盾。
- **argv 讀取次數：** 每個窗格每一輪多讀一次 argv（`refreshStatuses()` 已讀 `sshCommand`、`status(of:)` 讀 `isForegroundIdle`）；可以共用同一次讀取，但不是必要項目。
- **`AgentPaneSummary.elapsed` 的重構：** 只抽出秒數格式化，既有呼叫與測試行為不變。

## 8. 分階段

1. **Ghostty 翻譯層（風險閘門）：** `CommandResult` 與 `init(_ raw:)`、delegate 的新方法與預設空實作、`handle(action:)` 新增的 case、協定的 `foregroundArguments`，加上第 9 節的兩個整合測試。可以獨立 commit。**整合測試收不到 `COMMAND_FINISHED` 或讀不到 argv 就停下來回報，不往下做。**
2. **規則核心：** `ProcessArguments.isInterpreter`、`CommandFinishRule`、`CommandCompletion`、`CommandFinishTracker`、`ElapsedText`，以單元測試涵蓋第 4 節。
3. **接進「需要注意」：** `AttentionReason.command`、`WorkspaceManager` 的 observe／finish／retain 與 `commandFinishRule`（預設 `.default`）。
4. **設定與說明：** `CommandFinishPreferences`、AppDelegate 注入、設定視窗、說明面板、相關文案。
5. **文件。**

## 9. 測試

| 對象 | 方式 | 重點 |
|---|---|---|
| 真的終端機 | `GhosttyTerminalIntegrationTests` | `testCommandFinishedReachesDelegate`：預設 shell 跑 `sh -c 'sleep 1; exit 3'`，delegate 收到結束碼 3、耗時 ≥ 1 秒；再跑 `true` 收到 0。`testForegroundArgumentsWhileRunning`：跑 `sleep 5` 時 `foregroundArguments` 是 `["sleep", "5"]`，回到提示字元後是互動式 shell 的 argv |
| `CommandResult.init(_ raw:)` | 單元測試 | -1 轉 nil、0～255 照原樣、奈秒換成秒 |
| `ProcessArguments.isInterpreter` | 單元測試 | 既有 shell、`env`、`node`、`bun`、`deno`、`python3.12`、`Python`、`ruby`、`perl` 認得；`make`、`xcodebuild` 不認；不分大小寫 |
| `CommandFinishTracker`、`CommandCompletion` | 單元測試（新增 `CommandFinishTrackerTests`，注入時鐘） | 門檻：4.9 秒不提示、剛好門檻提示、設定關閉不提示；結束碼 0／1／65／137／130／143／145／146／nil；互動式 `ssh` 排除，`ssh host make test`、`ssh -N -L …`、`claude`、`claude -p …`、`codex exec …` 不排除；事件當下前景不是 shell 時回 nil 且紀錄留著；最後記到的為準、nil 與互動式 shell 不覆蓋；時間窗外的舊紀錄當成沒記到；`finish` 後紀錄清掉；沒記到照樣提示；`retain`；文字整理（空字串元素、直譯器重複剝除、`Python nap.py`、選項不去、絕對路徑、相對路徑、控制字元與換行、80 字截斷）；三種文字 |
| `ElapsedText` | 單元測試 | 59、60、3599、3600 秒的邊界；`AgentPaneSummary.elapsed` 既有測試照常通過 |
| `WorkspaceManager` | `FakeTerminalEngine`（`FakeTerminalSession` 新增 `foregroundArguments` 與 `simulateCommandFinished`），擴充 `WorkspaceAttentionTests` | 行為測試：設 argv → `refreshStatuses()` → 模擬結束 → 摘要帶出指令名稱；背景窗格提示，`status(of:)` 是 WAIT／FAIL；正在看的窗格不提示；App 不在前景時正在看的窗格也提示並觸發 `onAttentionRaised`；被 Git 歷史蓋住的作用中窗格會提示；看到就清；在窗格輸入就清；取代同窗格的響鈴；同 Workspace 有 claude 回答完成（WAIT）時另一窗格失敗：列上狀態 WAIT、最新提示是「指令失敗……」；關閉的窗格之後的事件被忽略；注入的 `commandFinishRule` 關閉時不提示 |
| 設定視窗 | 仿 `AgentUsageTests` | 預設開、10 秒；勾選與秒數寫進 UserDefaults；按 Enter、離開欄位、關閉視窗都會寫入；非數字、4、3601 退回上一個值；箭頭加減 1 並立刻寫入；取消勾選時欄位與箭頭停用；勾選框標題與「提示門檻（秒）」標籤；插入新的一組後權限警告列與用量空白列仍正確顯示與隱藏；系統通知說明含「長指令結束」 |
| 「需要注意」選單 | `AttentionMenuTests` | 長指令摘要（80 字截斷後）照常顯示 |
| 說明面板 | `StatusLegendTests` | WAIT 與 FAIL 的說明提到長指令 |

自動化測試不連真實主機、不執行真的 `ssh`、`claude`、`codex`。

**實機驗收（照 `splex-ui-verification` 的驗收版做法：改名、透明、拍完就關）：** 每一步用 `time` 記下實際耗時，確認有超過門檻。

| # | 操作（都在背景窗格，除非另外寫明） | 預期 |
|---|---|---|
| 1 | `sh -c 'sleep 12; exit 2'` | FAIL「指令失敗（結束碼 2，12 秒）：sh -c sleep 12; exit 2」 |
| 2 | `sleep 12` | WAIT「指令完成（12 秒）：sleep 12」 |
| 3 | `sleep 3` | 不提示 |
| 4 | 在正在看的窗格跑 `sleep 12` | 不提示 |
| 5 | 出現提示後按 `⇧⌘U` | 跳到該窗格，提示清掉，Dock 數量減 1 |
| 6 | App 在背景時讓指令跑完 | 跳 macOS 通知，內文同 Sidebar；點通知切到該窗格 |
| 7 | 群組收合、群組裡沒有 WAIT 成員時，成員窗格失敗 | 群組列顯示整組 FAIL |
| 8 | 同一個 Workspace：claude 回答完成（WAIT）後，另一個窗格 `sh -c 'sleep 12; exit 1'` | 列上 WAIT 色塊，第二行「指令失敗（結束碼 1，12 秒）：……」 |
| 9 | 門檻改成 5 秒，背景跑 `claude -p '說聲嗨'`（`time` 確認超過 5 秒） | WAIT「指令完成（N 秒）：claude -p 說聲嗨」 |
| 10 | 門檻 5 秒，`ssh -o ConnectTimeout=12 10.255.255.1`（`time` 確認超過 5 秒；網路立刻失敗時這步無效） | 不提示（互動式 ssh） |
| 11 | （需要可連線的主機，由使用者操作）`ssh <主機> 'sleep 12'` | WAIT「指令完成（12 秒）：ssh <主機> sleep 12」 |
| 12 | `sh -c 'sleep 11; exit 130'`、`exit 143`、`exit 145`、`exit 146` 各一次 | 都不提示 |
| 13 | `sleep 11 && sh -c 'sleep 3; exit 4'` | FAIL，名稱是 `sh -c sleep 3; exit 4` |
| 14 | 設定：取消勾選、改成 5 秒、輸入 `abc`、輸入 `3` | 分別是：不再提示；`sleep 6` 會提示；欄位退回 5；欄位退回 5 |

push 前先跑全套測試，全部通過才 push；有失敗只列出，不自行修正。

## 10. 文件與文案

實作時同步更新：

- `README.md`：「需要注意」那段補上長指令完成。
- `PRODUCT.md`：Capabilities 補上長指令完成提示。
- `Docs/KNOWN_ISSUES.md`：第 11 節的限制。
- `DESIGN.md`：
  - `:142` Failure Red（FAIL）的說明補上長指令失敗。
  - `:300` 「前景指令開始、結束沒有事件」改成「開始沒有事件；結束時有 shell integration 才有事件」（同一句在 `Workspace/WorkspaceManager.swift:92` 的註解也要改）。
  - `:306` The Answered Rule 列舉「看到就清」的種類，補上長指令。
  - Sidebar 規格補一句「列上狀態取彙總，第二行是最新一筆提示，兩者可能不同級」（本 spec 第 4.4 節）。
- 介面文案：
  - `UI/StatusLegendWindowController.swift:59-60` 說明面板的 WAIT、FAIL。
  - `UI/AttentionMenu.swift:35` 「需要注意」選單的空白提示。
  - `UI/AttentionNotifier.swift:197-198` 通知權限提醒的說明文字。
  - `UI/SettingsWindowController.swift` 系統通知的說明文字（第 5 節）。
- 程式註解：`Workspace/SessionStatus.swift:5-6,14,16`、`Workspace/WorkspaceAttention.swift:3,28,35`、`Workspace/WorkspaceManager.swift:1031`、`UI/AttentionNotifier.swift:55`、`UI/SettingsWindowController.swift:3-4`。

## 11. 已知限制

- **沒有 shell integration 的窗格：**
  - 任務窗格與接回對話的 AI 窗格用 `"${SHELL:-/bin/zsh}" -lic '…; exec "${SHELL:-/bin/zsh}" -l'` 啟動（`Workspace/TaskManager.swift:65`、`Workspace/AgentConversationLocator.swift:98`）。Ghostty 用 argv[0] 的檔名判斷 shell（`Vendor/ghostty/src/termio/shell_integration.zig:137-160`），這段指令的檔名是 `zsh}`，第一個 shell 根本沒有注入 integration；就算認得出，`-c` 模式也不跑 precmd，`exec` 出來的登入 shell 又拿不到 Ghostty 的 `ZDOTDIR`。日後修正兩件事都要處理。同一個 Workspace 另開的分割或 Tab 不受影響。
  - Workspace「預設指令」窗格也走 `command`（`WorkspaceManager.swift:1377`）：設成 `/bin/bash` 時 Apple bash 被 Ghostty 排除，設成 `tmux` 時也沒有 integration。
  - `exec zsh`（例如 `omz reload`）之後 integration 消失（`ghostty-integration:334-336`）。
  - Ghostty 設定 `shell-integration = none` 或 shell 不支援時，功能不作用，也不警告。
- **前景程式裡面的 shell：** `ssh`、`docker exec` 等程式裡面的指令不提示，只在程式本身結束時判斷。
- **背景工作（`&`）：** 跑完時沒有事件，不提示。
- **名稱：**
  - `sudo …`（讀不到 root 程序的 argv）、以 subshell 開頭的管線沒有名稱。
  - 管線的名稱是前景行程群組的 leader，也就是第一個指令（攻方 A 實驗確認），結束碼卻是最後一個（沒開 `pipefail` 時），例如 `xcodebuild test | xcpretty` 顯示 `xcodebuild test`，成功或失敗看的是 `xcpretty`。
  - `;`、`||` 串起來時，結束碼來自最後一段，名稱可能是前一段：`make test; echo done` 會顯示「指令完成：make test」（`echo` 是 builtin，取樣不到），即使 make 失敗。
  - 取樣誤差：跑不到一次取樣的指令沒有名稱，最後一次取樣之後才換上的指令可能顯示成前一個；App Nap 可能拉長取樣間隔。
- **不讀 Ghostty 的 `notify-on-command-finish*`：** 以 Splex 設定視窗為準。
- **`splex task wait` 可能誤判：** `Control/TaskAgentState.swift:71-82` 在 agent 狀態未知時，用 Workspace 彙總是否為 RUN 分辨「啟動中」與「已結束」。任務 Workspace 的另一個窗格在 agent 啟動的前幾秒出現長指令提示時，會被判成已結束。響鈴本來就有同樣的問題，列為延後的 Minor。

## 12. 對抗檢視紀錄

2026-11-11 兩個攻方與一個守方：攻方 A（正確性）11 條、攻方 B（介面化簡）14 條，守方逐條回到程式碼查證：16 條成立、9 條部分成立，沒有整條駁回；守方另外新發現 4 條（N1～N4）。主線抽查了 `stream_handler.zig:1493-1494`（沒帶結束碼當成 0）、`shell_integration.zig:141-142`（用 argv[0] 檔名判斷 shell）、`WorkspaceManager.swift:1249-1252`（任一筆是 agent 類就合併），都屬實。

**使用者拍板（全部採納守方建議）：**

| 題目 | 裁決 | 來源 |
|---|---|---|
| D1 AI CLI 要不要排除 | 不再排除 AI CLI（改寫原拍板 #2） | A3 |
| D2 非互動 ssh | 只排除互動式 ssh；前景程式裡面的 shell 送出的事件一律丟掉（N1） | A2、N1 |
| D3 看得到但非作用中的分割窗格 | 維持原規則，算背景 | A4 |
| D4 列上狀態與第二行不同級 | 維持既有行為並寫明，補驗收與測試 | B3 |
| D5 設定控制項與下限 | 保留欄位與箭頭，下限改成 5 秒，補寫入時機，不掛 NumberFormatter（改寫原拍板 #7） | B4、A8 |
| D6 Ghostty 的 `notify-on-command-finish*` | 不讀，文件寫明 | B6 |
| D7 Ctrl+Z（146）、SIGSTOP（145） | 不提示 | N2 |

**主要修正：**

- **舊紀錄（A1）：** 取樣記時間，只採用指令執行期間的紀錄；原本 `ssh` 結束沒發事件時，舊紀錄會讓下一個 `sudo` 指令被誤判成 `ssh` 而排除。
- **事件來源（N1）：** 事件到達時同步讀前景 argv，前景程式裡面的 shell 送出的事件直接丟掉，不再依賴取樣先記到 `ssh`。
- **結束碼（A5）：** 這版 libghostty 沒帶結束碼時當成 0，-1 只當防禦。
- **指令文字（A6、B11、B13）：** 去掉空字串元素與控制字元、直譯器重複剝除並共用 `ProcessArguments` 的清單、上限改成 80 字。
- **介面（A9、B2、B5）：** tracker 改成 `observe`／`finish`／`retain(where:)`，收原始 argv、自己判斷 shell；`CommandCompletion` 不再重複存 `CommandResult` 的欄位。
- **分層（B1）：** 偏好設定移到 UI 層、刪掉沒人訂閱的 `didChange`；`WorkspaceManager` 預設 `.default`，由 AppDelegate 注入，測試不受本機設定影響。
- **分階段（B8）：** 第 1 階段改成 Ghostty 翻譯層加整合測試，相依順序不再顛倒。
- **設定視窗（B7、B10）：** 完整句的勾選框標題、標籤、Tab 順序；依 view 找列，不再寫死列號。
- **文件與文案（A11、B9）：** DESIGN.md 要改三處，另補多處介面文案與註解。
- **已知限制（A7、A10、N2、N4）：** 任務窗格的原因改寫，補上預設指令窗格、`exec zsh`、`;` 與 `||`、`&`、`splex task wait`。
- **測試（B12）：** 互動測試改成行為測試，補上 App 不在前景、狀態不同級、`CommandResult` 轉換等缺口，刪掉重複的門檻測試。

**沒有採納：**

| 提議 | 不採納的原因 |
|---|---|
| 設定改用彈出選單（B4） | 使用者選擇保留欄位與箭頭（D5） |
| 只排除互動式 AI CLI、維護各家批次旗標（A3 選項 B） | 使用者選擇不再排除 AI CLI（D1），不用維護三家 CLI 的旗標 |
| 看得到的分割窗格算正在看（A4） | 同一個畫面會有兩套規則（D3） |
| 讀 Ghostty 的 `-after` 當門檻（B6） | 使用者選擇以設定視窗為準（D6） |
| 第二行改取同級提示、FAIL 排在 WAIT 前（B3 選項 b、c） | 失敗文字會被一直留著的回答完成蓋住，或要改全域規則（D4） |
| 「`-c` 後面的參數只取第一行」（A6） | 改成控制字元換空白再截斷 80 字，規則更少、效果相同 |
| 在 `AgentMonitor.refresh()` 開頭同步取樣（B14） | 有了時間窗（A1）與事件來源判斷（N1）後，取樣延遲只影響名稱，不值得改動 `AgentMonitor` |
| 刪掉 tracker 的清理、只靠 SessionID 不重用（B2） | 改用 `retain(where:)`，避免字典無限長大 |
| 結束碼分類放進 `CommandResult`（B5） | 130、143 等是商業規則，留在 Workspace 層 |
| 合併 `CodingAgent.scriptRunners` 與直譯器清單（B13） | 用途不同（找腳本），只共用 shell 清單 |

**尚未驗證：**

- `claude -p` 會不會寫 `~/.claude/sessions/<pid>.json`（D1 之後不影響規則）。
- `xcodebuild` 被 Ctrl+C 中斷後的結束碼是不是 130；不是的話，按 Ctrl+C 後馬上切走會顯示 FAIL。
- App Nap 會不會延後 libghostty 的事件處理與取樣。
- vendored 的 Ghostty 原始碼和編好的 xcframework 是不是同一版（第 8 節第 1 階段的整合測試會確認事件確實送到）。
- 帶 shell integration 的遠端 shell、tmux 會不會轉送 OSC 133、開了 `ssh-env` 時 `ghostty +ssh` 包裝後的 argv：都是推演，沒有連線實測。
- 事件來源判斷的競態：使用者在背景窗格預先打好下一個指令時，事件處理與下一個指令啟動之間有極小的時間差（推估很罕見）。

**實驗紀錄：** 攻方 A 在 scratchpad 的 `attack-a/` 用 `zsh -f -i` 在 pty 裡實驗前景 leader 的 argv、`KERN_PROCARGS2`、Ctrl+C 的 `$?`、本機 `npm run`，並用 mmap 搜尋 claude 執行檔字串（沒有執行 claude）；守方在 `defense/` 把 `SSHCommand`、`CodingAgent`、`ProcessArguments` 原檔編成小程式判斷各種 argv、用真的 `ProcessArguments.read` 讀子程序、在 pty 測 Ctrl+Z 與 `&` 的 `$?`。三方都沒有修改 repo，沒有執行 `xcodebuild`、`dev.sh`、`ssh`、`claude`、`codex`，也沒有讀使用者的 `~/.zshrc` 內容。
