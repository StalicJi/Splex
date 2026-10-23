---
name: Splex
description: 以終端機狀態列語法組織多 Agent 工作情境的原生 macOS 終端機外框
colors:
  wait-yellow: "#FFCC00"
  run-green: "#34C759"
  fail-red: "#FF3B30"
  exit-gray: "#00000080"
  label: "#000000D9"
  secondary-label: "#00000080"
  quaternary-label: "#0000001A"
  window-background: "#ECECEC"
  unemphasized-selected-content-background: "#DCDCDC"
  control-accent: "#007AFF"
typography:
  text:
    fontFamily: "SF Pro Text, -apple-system, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 400
  text-emphasized:
    fontFamily: "SF Pro Text, -apple-system, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 600
  section-header:
    fontFamily: "SF Pro Text, -apple-system, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 600
    letterSpacing: "0.4px"
  subsection-title:
    fontFamily: "SF Pro Text, -apple-system, system-ui, sans-serif"
    fontSize: "12px"
    fontWeight: 400
  data:
    fontFamily: "SF Mono, ui-monospace, Menlo, monospace"
    fontSize: "11px"
    fontWeight: 400
  token:
    fontFamily: "SF Mono, ui-monospace, Menlo, monospace"
    fontSize: "11px"
    fontWeight: 600
rounded:
  plate: "3px"
  tab: "6px"
  pane-card: "8px"
  inspector-group: "8px"
spacing:
  hairline: "2px"
  tight: "4px"
  small: "8px"
  gutter: "12px"
  section: "16px"
components:
  status-wait-plate:
    backgroundColor: "{colors.wait-yellow}"
    textColor: "#000000"
    typography: "{typography.token}"
    rounded: "{rounded.plate}"
    padding: "0 4px"
    height: "16px"
    width: "52px"
  status-text:
    textColor: "{colors.run-green}"
    typography: "{typography.token}"
    padding: "0 4px"
    height: "16px"
    width: "52px"
  tab:
    textColor: "{colors.label}"
    typography: "{typography.text}"
    rounded: "{rounded.tab}"
    padding: "0 4px 0 8px"
    height: "22px"
  tab-hover:
    backgroundColor: "{colors.quaternary-label}"
  tab-selected:
    backgroundColor: "{colors.unemphasized-selected-content-background}"
    textColor: "{colors.label}"
    typography: "{typography.text-emphasized}"
  section-header:
    textColor: "{colors.secondary-label}"
    typography: "{typography.section-header}"
  sidebar-row:
    textColor: "{colors.label}"
    typography: "{typography.text}"
    height: "60px"
  sidebar-card:
    backgroundColor: "{colors.quaternary-label}"
    rounded: "10px"
  status-bar:
    typography: "{typography.text}"
    padding: "0 12px 0 8px"
    height: "24px"
  tab-strip:
    padding: "0 8px"
    height: "28px"
  pane-header:
    typography: "{typography.text}"
    height: "24px"
  pane-card:
    rounded: "{rounded.pane-card}"
  inspector-group:
    backgroundColor: "quaternaryLabelColor × 0.5 alpha"
    rounded: "{rounded.inspector-group}"
    padding: "8px"
  inspector-group-compact:
    padding: "4px"
  subsection-title:
    textColor: "{colors.secondary-label}"
    typography: "{typography.subsection-title}"
  terminal-area:
    padding: "8px"
---

# Design System: Splex

## Overview

**Creative North Star: "The Status Line"**

Splex 的外框用終端機自己的語言說話：tmux window list、statusline、固定寬度的等寬狀態欄位。它拒絕 macOS source list 常見的「彩色圓點＋說明文字」，改成一欄可以由上而下一眼掃完的狀態字（WAIT／RUN／IDLE／EXIT／FAIL），讓「哪個 agent 在等我」成為整個畫面唯一大聲的東西。

外框是系統原生的：半透明側欄材質、系統語意色、SF Pro 與 SF Mono、SF Symbols，自動跟隨淺色／深色外觀與輔助功能設定。狀態色不是 App 自己挑的，而是直接取自使用者 Ghostty 主題的 ANSI 色盤，所以外框與任何終端機配色都屬於同一個世界；沒有主題時退回系統色。外框整體只用一個字級（12pt），層次只靠字重、大寫、反白與細分隔線。

密度高而安靜：開著（RUN、IDLE）是預設狀態，不需要被強調；顏色只出現在狀態與可操作元素上；唯一的有色色塊是 WAIT。

**Key Characteristics:**
- 單一字級（12pt SF Pro），等寬字（11pt SF Mono）只用於狀態字與資料。
- 全 App 共用同一個狀態欄位元件：SF Symbol＋等寬狀態字，固定寬度上下對齊。
- 狀態色取自終端機主題 ANSI 色盤（黃＝WAIT、綠＝RUN、紅＝FAIL、亮黑＝IDLE／EXIT）。
- WAIT 是唯一的有色反白色塊；選取中的 Tab 與 Sidebar 選取卡片同樣是無彩的淺灰底。
- 原生材質與系統語意色，無自訂陰影、無漸層。

## Colors

色盤是借來的：狀態色屬於使用者的終端機主題，其餘全部是 macOS 系統語意色。frontmatter 的數值是淺色外觀下的系統退回值，實際顏色在執行時由主題與外觀解析。

### Primary
- **Prompt Yellow**（WAIT，主題 ANSI yellow，退回 `systemYellow`）：只用於 WAIT 色塊。直接使用主題原色、不做對比調整，色塊上的文字在黑與白之中選對背景較高者。色塊不需要對視窗背景達到 3:1，因為狀態同時由狀態字與 SF Symbol 表達；保留主題原色才認得出是同一個黃。

### Secondary
- **Running Green**（RUN，主題 ANSI green，退回 `systemGreen`）：Sidebar、狀態列、Inspector 的 RUN 狀態字與符號。
- **Failure Red**（FAIL，主題 ANSI red，退回 `systemRed`）：啟動失敗的狀態字與符號。
- **Exited Gray**（IDLE／EXIT，主題 ANSI bright black，退回 `secondaryLabelColor`）：閒置與已結束的狀態字與符號。

### Neutral
- **Label**（`labelColor`）：名稱與主要文字；選取中 Tab 的底色（0.88 不透明度）。
- **Secondary Label**（`secondaryLabelColor`）：區段標題、branch、路徑、數量、快捷鍵、Tab 編號、工具按鈕圖示。
- **Quaternary Label**（`quaternaryLabelColor`）：Tab 滑過時的底色；Sidebar 選取卡片的底色。
- **Tertiary Label**（`tertiaryLabelColor`）：Sidebar 選取卡片的 1pt 細框。
- **Window Background**（`windowBackgroundColor`）：狀態文字對比的計算基準；選取中 Tab 的文字色。
- **Control Accent**（`controlAccentColor`）：狀態列「全部重新啟動」這類文字動作；Sidebar 取得鍵盤焦點時選取卡片的細框。

### Named Rules
**The Borrowed Palette Rule.** 狀態色一律從 `ANSIPalette` 解析（`StatusColors.resolve`），沒有主題時退回對應的系統色。不要為狀態寫死自訂色值。

**The Legible Text Rule.** 非色塊的狀態字（RUN／IDLE／EXIT／FAIL）必須對 `windowBackgroundColor` 達到 4.5:1；不足時以 5% 為一步往白（深背景）或黑（淺背景）混色直到達標。理由：終端機色盤是為終端機背景調校的，放在淺色外框上會被沖淡。

**The One Plate Rule.** WAIT 是唯一的有色色塊。其他狀態只有彩色文字，選取中的 Tab 與 Sidebar 選取卡片是無彩的淺灰底；新增狀態或元件不得再引入第二種有色色塊。

**The Color Means State Rule.** 顏色只用在狀態與可操作元素上；名稱、標題、資料一律使用系統語意灰階。

## Typography

**Body Font:** SF Pro（`NSFont.systemFont`）
**Label/Mono Font:** SF Mono（`NSFont.monospacedSystemFont`）

**Character:** 一個 12pt 字級撐起整個外框，像終端機狀態列一樣只靠字重、大寫與反白分層；11pt SF Mono 與 12pt SF Pro 在視覺上等高，所以資料與名稱能同列並排而不跳動。

### Hierarchy
- **Text**（400，12pt）：Workspace／Tab／終端機名稱、Inspector 的鍵名、狀態列標題、WAIT 通知摘要。
- **Text Emphasized**（600，12pt）：選取中或需要注意的名稱（選取列、WAIT 列、選取中 Tab、作用中終端機）、Inspector 的 Workspace 名稱（即該欄標題）。
- **Section Header**（600，12pt，字距 0.4，全大寫，`secondaryLabelColor`）：WORKSPACES、QUICK ACCESS、TERMINALS，以及 Inspector 分組卡片外的標題（「作用中窗格 · Tab N」這種中文標題不必大寫）。用 SF Pro 而不是等寬字，因為標題不是資料。
- **Subsection Title**（400，12pt，`secondaryLabelColor`，不全大寫，`Typography.subsectionTitle`）：卡片內的 L2 小標（Inspector 的「子代理」）。比 Section Header 低一階，靠字重與大小寫區分，不換字級；右側可放數量。
- **Data**（SF Mono 400，11pt，中段截斷）：branch、路徑、數量、快捷鍵、Tab 編號。
- **Token**（SF Mono 600，11pt）：狀態字 WAIT／RUN／EXIT／FAIL。

### Named Rules
**The One Size Rule.** 外框只有 12pt（等寬 11pt 為光學對齊）。不要用字級製造層次，改用字重、大寫、反白或分隔線。

**The Mono Is Data Rule.** 等寬字只用在狀態字與資料（branch、路徑、數量、編號）。標題、名稱、說明文字用 SF Pro。

## Layout

三欄 `NSSplitViewController`：Sidebar（最小 220pt）、內容區、Inspector（最小 200pt）；預設視窗 1180×720，最小 640×360，`fullSizeContentView` 讓 Sidebar 材質延伸到標題列下方。

間距以 4pt 為基準：`hairline` 2、`tight` 4、`small` 8、`gutter` 12、`section` 16。

- **標題列：** 精簡標題列（`unifiedCompact`），高度留給終端機。紅綠燈之後是 Sidebar 切換；內容欄起點（系統標題原本的位置）是 App 圖示（20pt，取自執行中的 App，Debug 版自動帶 DEV 標籤）＋「Splex」（系統標題列字型，間距 8pt），不加邊框、沒有膠囊背景；右側由左至右是三顆按鈕：Git 歷史、需要注意（「輪到你」的終端機清單，tooltip 寫新的與仍在等的數量，⌥⌘U 也能叫出）、Inspector 切換。系統標題文字隱藏；視窗標題仍是目前 Workspace 名稱，只用於「視窗」選單與 Mission Control。分割指令只放在選單列與窗格標題列，工具列不重複。
- **Sidebar：** 內容左起點 20pt（列內容比 source list 的 16pt 再內縮 4pt，標題與 Quick Access 跟著對齊）；Workspace 清單的捲軸只在超出版面時顯示；每個 Workspace 一列 60pt（通知列 74pt）、兩行；選取列是自繪的卡片（`WorkspaceTableRowView`）：`quaternaryLabelColor` 底、1pt `tertiaryLabelColor` 細框（Sidebar 取得鍵盤焦點時改 `controlAccentColor`）、10pt 圓角、無陰影，離 Sidebar 左右邊緣 4pt、上下內縮 4pt（卡片高 52pt，相鄰兩列留 8pt），卡片內左右留白約 16pt、兩行文字上下置中；第一行為狀態欄位＋名稱＋⌘N，第二行為 branch／路徑（或 WAIT 時的通知摘要，可換行加高）＋右側數量欄。狀態欄位以 -4pt 外推，讓狀態字（而非色塊邊緣）與標題文字對齊。
- **Tab 列：** 高 28pt，左右內距 8pt，Tab 之間 2pt。
- **終端機區域：** 每個窗格是一張卡片：上方 24pt 窗格標題列＋下方終端機。卡片之間、卡片與終端機區域四邊都留 `PaneCard.gap` 8pt 間隙，間隙就是可拖曳的分隔，拖曳範圍再往兩側各多 3pt。Focus Mode 沒有標題列，不畫卡片：終端機滿版貼齊邊緣，窗格之間只留 1pt `separatorColor` 分隔線。
- **狀態列：** 高 24pt，左內距 8pt（加上狀態欄位自身 4pt 內距＝12pt 文字起點），右內距 12pt；左側狀態欄位＋終端機標題，右側 branch｜目錄｜動作，區段之間以 12pt 高的細分隔線隔開。
- **Inspector：** 四周 12pt 內距，分組卡片之間 12pt；卡片內距 8pt（精簡版面 4pt）；終端機名冊每列上下各 4pt。寬度窄於 260pt 時改用精簡版面（見 Inspector 分組卡片）。

**The Fixed Column Rule.** 狀態欄位固定寬 52pt（只有符號時 16pt）；沒有終端機時保留寬度但隱藏，同一欄的名稱永遠上下對齊。

## Elevation & Depth

完全扁平，沒有自訂陰影。深度只來自 macOS 原生材質：Sidebar 與 Inspector 使用 `NSVisualEffectView` 的 `.sidebar` 材質，內容區是終端機背景。分隔靠系統分隔線（`NSBox.separator`）與材質差異。

終端機區域的卡片同樣不加陰影：間隙底色比卡片背景暗一階（淺色外觀疊 6% 黑、深色外觀疊 35% 黑），卡片再加 1pt 外框，靠底色差分出卡片。

**The Native Depth Rule.** 不加陰影、不加漸層；需要分層時用系統材質或 1pt 分隔線。

## Shapes

近乎直角的小圓角，只出現在有底色的元素上：WAIT 色塊 3pt，Tab 6pt（選取與滑過時才看得到），Sidebar 選取卡片 10pt。其餘文字列無外框、無圓角容器。Increase Contrast 開啟時 WAIT 色塊加 1pt `labelColor` 描邊。

圓角容器只有三種：

- **終端機窗格卡片：** 8pt 圓角（`PaneCard.cornerRadius`），標題列負責上方兩角、終端機負責下方兩角，非作用中窗格的變暗覆蓋層也跟著圓角。Focus Mode 不做圓角。
- **Sidebar 選取卡片：** 10pt 圓角（`WorkspaceTableRowView.cornerRadius`），只有選取列有，未選取的列沒有底色與外框。
- **Inspector 分組卡片：** 8pt 圓角（`InspectorGroup.cornerRadius`），無彩淺灰底、無陰影；提高對比時加 1pt `separatorColor` 外框。卡片內作用中的一列用選取中 Tab 的無彩灰底與 6pt 圓角。

**The Neutral Container Rule.** Inspector 的分組卡片底色是 `quaternaryLabelColor` 的一半濃度，屬於無彩的灰，跟選取中的 Tab、Sidebar 選取卡片同一類；它表示「這些資訊是一組」或「選取中」，不表示狀態，所以不違反 One Plate Rule。卡片不得改用有色底、不得加陰影；Sidebar 除了選取卡片、內容區除了窗格卡片，都不用圓角容器。

## Components

### Status Column（招牌元件，`StatusBadge`）
終端機狀態列式的狀態欄位，Sidebar、Tab 列、狀態列、Inspector 共用同一個元件，狀態在全 App 長得一樣。
- **結構：** SF Symbol（9pt semibold）＋3pt 間距＋Token 狀態字；高 16pt，左右內距 4pt。
- **符號：** WAIT `circle.fill`、RUN `circle.lefthalf.filled`、IDLE `circle`、EXIT `circle.slash`、FAIL `xmark.circle.fill`。狀態永遠由符號＋文字表達，不只靠顏色。
- **RUN 與 IDLE：** 終端機開著時，前景有指令在跑、或 AI CLI 主對話在忙是 RUN；Shell 停在提示字元（前景程序是 Shell 本身、不是 `-c` 執行指令）、或 AI CLI 主對話閒置是 IDLE。
- **Agent 狀態**（Inspector，`StatusIndicator`）：主對話閒置 IDLE（與終端機的 IDLE 相同）；子代理 RUN／FAIL 沿用上面的符號，完成 DONE `checkmark.circle`、停止 STOP `stop.circle`。IDLE、DONE、STOP 用 EXIT 的灰，顏色規則與終端機狀態相同。
- **樣式：** 完整版（符號＋狀態字，52pt）與只有符號版（16pt，WAIT 不畫色塊）；同一個元件可在執行中切換（Inspector 變窄時）。窗格標題列平時用只有符號版，WAIT 時切成完整版（色塊＋狀態字），所以標題列上只有這一個 WAIT。
- **WAIT：** 主題黃色色塊（3pt 圓角，貼合內容寬度），文字黑或白取對比較高者。語音名稱與 tooltip 是「輪到你」（畫面上仍是 WAIT）。
- **說明面板：** 「說明 › 狀態與數字說明…」開啟非強制回應的面板（`StatusLegendWindowController`），列出狀態字、Agent 狀態與數量的意思。
- **RUN／IDLE／EXIT／FAIL：** 彩色文字，依 Legible Text Rule 調整到 4.5:1。
- **放在有色底上**（選取中 Tab）：非色塊狀態改用 `foregroundOverride`；WAIT 色塊不受影響。
- **閃爍：** 同一個對象的狀態真的從非 WAIT 變成 WAIT 時，色塊以 `labelColor` 起始反白閃一次（120ms，ease-out）。cell 重用換對象時不閃；系統「減少動態效果」開啟時不播放。
- **輔助功能：** 元件本身不是無障礙元素，狀態的語音名稱併入所在列的 accessibility label；tooltip 為語音名稱。

### Subagent Count（`SubagentCountView`）
窗格標題列 AI icon 旁的子代理計數，只有文字「子代理 N」（Token 字型，N 是執行中的子代理數），0 個時隱藏。它不畫色塊（色塊只給 WAIT），WAIT 時照樣顯示；點一下打開 Inspector 並把這個窗格設為作用中。

### Tab（tmux window list）
- **內容：** Data 字型的編號＋名稱，不是 RUN、IDLE 時加只有符號的狀態旗標；關閉鈕僅在選取或滑過時顯示（以透明度切換，不影響排版與鍵盤操作）。
- **預設：** 無底色，名稱 `labelColor`，編號 `secondaryLabelColor`。
- **滑過：** `quaternaryLabelColor` 底。
- **選取：** `unemphasizedSelectedContentBackgroundColor` 底、6pt 圓角與淡陰影，文字維持 `labelColor`，名稱改 600 字重。

### Sidebar Row（prompt 式列）
- **第一行：** 狀態欄位、名稱（選取或 WAIT 時 600）、⌘N 快捷鍵（Data）。
- **第二行：** branch／路徑（Data，`secondaryLabelColor`）或 WAIT 通知摘要（Text，`labelColor`）；右側數量欄。
- **數量欄：** `還開著/全部`（還開著＝程序活著，RUN 或 IDLE 都算）；全部開著時只顯示總數（`2`），否則顯示 `1/2`。格式只有一個定義（`RunningCount`），Sidebar 與 Inspector 共用，不各自拼字串。有 tooltip「還開著／全部終端機」，並寫入該列的 accessibility label。
- **選取：** 淺灰卡片（見 Layout 的 Sidebar），文字顏色不反白；Sidebar 取得鍵盤焦點時只有細框改成強調色。

### Pane Card（終端機窗格，`TerminalAreaView`）
- **結構：** 窗格標題列（`PaneHeaderView`，24pt）在上、終端機在下，拼成一張 8pt 圓角卡片；卡片背景是終端機主題的背景色，沒有設定時用 `windowBackgroundColor`。
- **外框：** 每張卡片都有 1pt `separatorColor` 外框，圓角與卡片一致，蓋在終端機與變暗覆蓋層上面。
- **作用中窗格：** 有兩個以上窗格時，作用中那張的外框改成 2pt `controlAccentColor`（0.8 不透明度），非作用中的終端機蓋上 Ghostty `unfocused-split-opacity` 的半透明顏色；只有一個窗格時不強調。
- **外觀：** 整個終端機區域的淺色／深色跟著卡片背景的亮度，不跟系統外觀；深色主題配淺色系統時，標題列文字才看得清楚。
- **Focus Mode：** 不畫卡片，沒有圓角與間隙，終端機滿版；窗格之間是 1pt 分隔線，多窗格時只保留作用中窗格的 2pt 強調外框。
- **標題列動作：** 右側由左至右是更多（…）、放大（tooltip「放大窗格｜還原窗格（⇧⌘↩）」）、分割（SF Symbol `rectangle.righthalf.inset.filled`，語音名稱「向右分割」；不用 `+`，因為 `+` 已經代表新增 Workspace 與 Tab）、關閉（tooltip「關閉窗格（⌘W）」）。
- **已結束的窗格：** 終端機區換成說明（`SessionPlaceholderView`），標題 12pt Text Emphasized，不另開字級；按鈕「重新啟動這個終端機」。

### Status Bar（分段狀態列）
左：狀態欄位＋終端機標題（Text）＋縮放提示；右：branch 群組（符號＋Data）｜路徑（Data，中段截斷，tooltip 完整路徑）｜文字動作（`controlAccentColor`）。區段以 `Rule.vertical` 分隔。

### Inspector 分組卡片（`InspectorGroupView`）
- **結構：** 卡片外的 L1 標題（Section Header，可省略）與右側附件（例如數量），下面是圓角卡片；標題與卡片內文字從同一條線開始。accessibility 是 group，名稱等於標題。
- **高度：** 卡片跟內容一樣高；內容超過可用高度時在卡片內捲動，不撐高視窗。
- **精簡版面（Inspector 窄於 260pt）：** 內距 4pt、狀態欄位只有符號、子代理經過時間移到 tooltip、Branch／Project 分兩行、樹狀縮排變小。

### Inspector Roster
由上而下三張卡片：
1. **Workspace**（沒有外部標題）：Workspace 名稱（Text Emphasized）、路徑、Branch 與 Project 並排一行（精簡版面分兩行）。
2. **TERMINALS**（右側為數量）：每個窗格一列：狀態欄位＋Tab 編號（Data）＋標題（作用中 600），標題拿掉 AI CLI 加在前面的狀態符號；作用中那列是選取中 Tab 的無彩灰底，VoiceOver 念成已選取。可有第二行細節或 WAIT 通知摘要。點選切換到該終端機。最多占 Inspector 高度的三分之一，超過時在卡片內捲動。
3. **作用中窗格 · Tab N**（沒有 Workspace 時不顯示）：卡片標題列是主對話——AI icon（tint 同窗格標題列）＋清理後的標題＋右側狀態欄位（在等你是 WAIT 色塊，在忙 RUN、閒置 IDLE 為文字），第二行是「N 前有動作／閒置 N」。下面以分隔線隔開子代理段：L2 小標「子代理」＋右側「執行中數/總數」；每列一個 1pt `separatorColor` 樹狀分支（最後一列 └），狀態欄位＋名稱＋右側經過時間，執行中的第二行是目前動作、失敗的是原因。執行中在前，已結束的由新到舊列 5 筆，其餘寫「另有 N 個已結束」。沒有子代理時整段不顯示；不是 AI CLI 或讀不到狀態時，卡片內只有一行灰字說明。每列的 tooltip 與語音名稱是「名稱，狀態，經過時間」，已結束的再加「HH:mm 結束」。

### 說明面板與設定視窗的提示
- **說明面板**（說明 › 狀態與數字說明…，`StatusLegendWindowController`）：非強制回應的小面板，分「終端機」「主對話與子代理（Inspector）」「數字」三段，用真的 `StatusBadge` 畫，內容由 `SessionStatus.allCases` 與 `StatusIndicator` 產生，新增狀態時不會漏。「說明」選單只放這一個項目。
- **設定視窗的用量提示：** 勾選了某家 AI CLI 卻讀不到用量時，在用量選項下逐家寫一行原因（Claude Code 需要 statusline 寫出 `~/.claude/splex-usage.json`；Codex 是 `~/.codex/sessions` 沒有紀錄）；讀得到就不顯示。

### 任務列與審閱畫面（職責分工）
- **任務列**（內容區頂端）：任務走到哪、下一步做什麼、生命週期動作。進行中是「審閱變更」；審閱中是「繼續修改」＋「合併…」；清理未完成是「重試清理」；⋯ 選單放「丟棄任務…」「只移除紀錄…」。有未貼上的意見時顯示「意見 N」。Focus Mode 只收終端機外框，審閱中任務列保留。窄視窗依序截斷錯誤訊息、`branch ← 基底`、名稱，狀態字與按鈕不壓縮。
- **審閱畫面**：只負責內容——摘要、並排切換、意見 (N)、貼到 claude（⌘↩）、重新整理（⌘R）、檔案清單與 diff。不放任何生命週期動作；離開審閱不丟意見。

### Section Header
`Typography.sectionHeader`：12pt semibold、全大寫、字距 0.4、`secondaryLabelColor`；右側可放 `+` 工具按鈕或數量。

### 未驗證行為
以下行為存在於程式碼，但淺色／深色驗證截圖未涵蓋，屬未驗證：視窗為 key window 時的材質 vibrancy；Sidebar 取得焦點時選取卡片的強調色細框；120ms WAIT 閃爍；提高對比時的 1pt 描邊與 Inspector 分組卡片外框（外框有單元測試，但沒有截圖）。

## Behavior Rules

畫面以外的行為約定，新增功能時一併遵守。

**The Single Source of State Rule.** 一個終端機的狀態只有一個答案：`WorkspaceManager.status(of:)` 取「提示的狀態」與「claude 仍在等（`agentWaiting`）」較高者，兩者都沒有時再分 RUN／IDLE／EXIT／FAIL，Sidebar、Tab、窗格標題列、狀態列、Inspector 都讀它。前景指令開始、結束沒有事件，`AgentMonitor` 每一輪（2 秒）呼叫 `refreshStatuses()` 重算，有變才重繪。claude 還在等，所有層級就都是 WAIT，看過一眼不會讓它消失；不要在某一層自己再推一個「在等你」。

**The Cover Rule.** 終端機被 Git 歷史或審閱蓋住時（`isTerminalCovered`），終端機選單指令停用、不交出鍵盤焦點、不算「正在看」（提示照常進來）。跳轉（`reveal`）一律先離開審閱與 Git 歷史再交焦點，意見保留。

**The Answered Rule.** 回答完成（`.agent(.answered)`）代表「輪到你」，不是「有事發生、看一眼就好」：使用者正在看那個窗格也照樣顯示 WAIT（但不發系統通知），之後只有兩件事會清掉它——在那個窗格按下會送進終端機的鍵（含貼上，只按修飾鍵不算），或 AI CLI 開始新的一輪（狀態不再是閒置，例如審閱意見自動貼進去送出）。點進窗格、⇧⌘U 跳過去、回到 App、進入審閱都只算「看到」，不清掉。響鈴、通知、等你授權、子代理失敗仍照舊在使用者看到時清掉。

**The One Count Rule.** 終端機計數只有一個定義（`RunningCount`）：全部開著只寫總數（`2`），否則 `1/2`；語音念成「2 個終端機，1 個還開著」。Sidebar 與 Inspector 共用；子代理計數是另一個格式（「1 執行中/3」）。

**The Task Actions Live in the Task Bar Rule.** 任務的生命週期動作（審閱、繼續修改、合併、重試清理、丟棄、只移除紀錄）只放在任務列與「任務」選單，審閱畫面不重複。

**The Every Action Has a Menu Item Rule.** 每個畫面上的動作都要有選單項目（含快捷鍵），選單列是動作的完整索引；只靠按鈕或手勢才能做的動作不得新增。

## Do's and Don'ts

### Do:
- **Do** 所有狀態顯示都使用 `StatusBadge`，不要另做圓點或彩色標籤。
- **Do** 狀態色從 `StatusBadge.palette`（主題 ANSI 色盤）解析，退回系統色。
- **Do** 非色塊狀態字對 `windowBackgroundColor` 維持 ≥4.5:1。
- **Do** 讓 RUN、IDLE 保持安靜：Tab 列不為它們顯示旗標。
- **Do** 層次只用字重、大寫、反白與細分隔線，字級固定 12pt（等寬 11pt）。
- **Do** 每個狀態都搭配 SF Symbol 與文字，並把語音名稱寫進所在列的 accessibility label。
- **Do** 遵守「減少動態效果」與「提高對比」：前者停用閃爍，後者為 WAIT 色塊加 1pt `labelColor` 描邊、為 Inspector 分組卡片加 1pt `separatorColor` 外框。

### Don't:
- **Don't** 在 WAIT 以外引入任何有色色塊或有色選取底（Sidebar 選取卡片是無彩灰底，焦點只改細框顏色）。
- **Don't** 在標題上方加 kicker／eyebrow 小標；Inspector 的 Workspace 名稱本身就是標題。卡片內的 L2 小標（Subsection Title）是區段的標題，不是 eyebrow。
- **Don't** 把 Inspector 分組卡片的無彩底換成有色底，或在 Inspector 以外的地方套用分組卡片。
- **Don't** 把等寬字用在標題、名稱或說明文字上。
- **Don't** 用字級大小製造層次。
- **Don't** 覆寫終端機區的字型或配色；外框必須與任意主題相容。
- **Don't** 為 cell 重用或首次顯示播放 WAIT 閃爍；只有同一對象的真實狀態變化才閃。
- **Don't** 加入自訂陰影或漸層。
