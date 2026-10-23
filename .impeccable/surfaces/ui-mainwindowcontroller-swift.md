---
version: 1
slug: "ui-mainwindowcontroller-swift"
primary_target: "UI/MainWindowController.swift"
related_targets: ["UI/WorkspaceSidebarViewController.swift","UI/TabStripView.swift","UI/InspectorViewController.swift","UI/WorkspaceContentViewController.swift"]
---

# Splex 主視窗

範圍：主視窗外框（Sidebar、Tab 列、狀態列、Inspector）。模式：Operate。
使用者：作者本人，同時跑多個 Claude Code / Codex agent。任務：一眼知道哪個在等我、哪個在跑、各在哪個 branch、最新通知說什麼，然後一鍵切過去。
限制：保留三欄結構、所有快捷鍵、系統半透明側欄材質；要像 Mac App；外框不搶終端機；高密度；與 Ghostty 主題配色一致。
狀態只有真實存在的四種：WAIT（需要注意）、RUN（執行中）、EXIT（已結束／被結束）、FAIL（啟動失敗）。沒有 DONE／agent 偵測，不得捏造。

## Direction contract

THESIS：外框用終端機自己的語言說話。拒絕「圓點＋說明文字」的 source list 預設，改成 tmux／statusline 式的固定欄位狀態字，讓所有 agent 的狀態能由上而下一眼掃完。

OWN-WORLD：系統半透明側欄上的文字列；狀態色直接取自使用者 Ghostty 主題的 ANSI 色盤（黃＝WAIT、綠＝RUN、紅＝FAIL、亮黑＝EXIT），低於對比門檻時退回系統色。外框只用一個字級（12pt；等寬狀態字 11pt 光學對齊），層次只靠字重、大寫、反白（WAIT 是反白色塊）與細分隔線。狀態一律搭配 SF Symbol 符號，不只靠顏色。顏色只用在狀態與可操作的元素上。

STORY：使用者掃左欄的狀態欄位 → 看到反白的 WAIT 與通知摘要 → ⌘⇧U 或點選切過去 → 狀態列確認自己在哪個 branch、哪個目錄。

FIRST VIEWPORT：左欄每列兩行：第一行是固定寬度的狀態欄位＋Workspace 名稱＋⌘N；第二行是 branch（或 WAIT 時的通知摘要）。中欄頂端是 tmux window list 式的 Tab 列：編號、名稱、狀態旗標，選取中反白。底部是分段狀態列：左邊是狀態欄位＋終端機標題，右邊是 branch｜目錄｜動作。右欄 Inspector 是 AI 工作台：目前 Workspace 每個 Claude Code／Codex 窗格一張卡片，一樣有狀態欄位，下面是最後回答與執行中、失敗的子代理。

FORM：候選清單第 3 名（終端機狀態列語法）；seed key a4a829d7。招牌互動：狀態欄位全 App 共用同一個元件，WAIT 出現時以一次 120ms 反白閃爍進場（遵守減少動態效果設定）。

FINISH：unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
