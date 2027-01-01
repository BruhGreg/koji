# koji

AI 程式碼代理的儲存庫內記憶層。如同發酵的麴種——為任何專案植入結構化的工作階段延續性。

AI 程式碼代理會遺忘。每次新對話都從零開始——昨天的決策、修正與細節都不會延續。koji 把專案狀態寫入儲存庫中的純 markdown,讓下個工作階段(以及下一個代理)讀取它,從你中斷處繼續。

十個技能,涵蓋工作階段生命週期、文件漂移追蹤,以及跨模型對抗式規劃/審查。純 bash + markdown,無需建置步驟。

## 安裝

```bash
git clone --depth 1 https://github.com/BruhGreg/koji.git ~/.claude/skills/koji
cd ~/.claude/skills/koji && ./setup
```

`/duet-*` 技能和記憶功能需要 Python 3；在 Windows 上，koji 也會找 `python` 或 `py -3`。每個技能每天檢查一次 koji 新版本，並詢問是否更新；通知會附上[版本說明](https://github.com/BruhGreg/koji/releases)的連結。

若要安裝在其他位置，請在各主導代理的環境中設定 `KOJI_SKILLS`。請使用以 `/skills/koji` 結尾的絕對路徑，例如 `export KOJI_SKILLS="$HOME/Agent Tools/skills/koji"`。在該儲存庫執行 `"$KOJI_SKILLS/setup"`。Windows 需要 Git Bash 和原生 Python 3。從 PowerShell 5.1 透過 Bash 執行時，請[分別傳入各參數](tests/windows-smoke.sh)。

## 快速開始

請在專案資料夾內啟動 Claude，讓它載入正確的專案記憶。如果上層資料夾尚未初始化，也不在 Git 儲存庫內，`/kick-off` 會列出直屬的子專案，然後停止，不會檢查更新或寫入工作階段資料。請選擇專案，在該資料夾內啟動 Claude。

```bash
> /koji-init       # 建立 .koji/ 與 TODO.md,詢問 2 個設定問題
> /kick-off        # 開始工作階段(第一次為空白上下文)
... 進行工作、記下筆記 ...
> /wrap            # 寫入工作階段日誌 + 教訓 + 交接,並提交
```

隔天:

```bash
> /kick-off        # 讀取上次工作階段 + 交接 + 教訓
... 代理已掌握昨天的狀態,從你中斷處接續 ...
```

會寫入儲存庫的內容:

```
.koji/                       # 工作階段文件(已提交)
├── agent-session.md
├── AI_HANDOFF.md
├── lessons.md
├── CODEBASE_CONVENTIONS.md
└── sessions/                # 歸檔目錄
TODO.md                      # 任務追蹤
```

## 技能

**工作階段生命週期**

| 技能 | 功能 |
|------|------|
| `/koji-init` | 初始化:在任何專案中建立文件骨架和 `.koji.yaml` |
| `/kick-off` | 開始工作階段:載入交接、教訓、上次紀錄。`/kick-off <焦點>` 指定方向 |
| `/take-note` | 工作階段中途:儲存進度。`/take-note <註記>` 直接使用你的說明 |
| `/wrap` | 結束工作階段:更新教訓 + 交接 + 日誌、歸檔、提交 |
| `/inspect-doc-drift` | 掃描帶有 `covers:` frontmatter 的文件,檢查與所覆蓋程式碼的漂移狀況 |

**Duet 工作流程** — 跨模型代理協作。必須使用 `duet` 關鍵字才會觸發;一般的「來規劃一下」或「審查這個」不會觸發這些技能。

| 技能 | 功能 |
|------|------|
| `/duet-plan` | Claude 與外部聲音(agy → codex → claude,絕不是你自己的家族)之間的多輪規劃對話。達成共識後將計畫鎖定到 `$DOCS_PATH/plans/<slug>.md`。也可從已儲存的計畫開始,就地修訂它。duet 設定選了兩個外部聲音時,兩個外部聲音會同時評論 |
| `/duet-impl` | 依照鎖定的計畫實作,並以任務清單追蹤進度。基礎階段之後,每二到五個步驟做一次關卡審查(盡量落在計畫的 `<!-- gate: NAME -->` 標記上),由你的 duet 設定所選的審查者執行(設定選了兩個外部聲音時,兩者一起審查),最後執行 `/duet-review` |
| `/duet-review` | 依模型家族的對抗式程式碼審查。Claude + 外部聲音(或兩個外部聲音)並行**背景執行**——你可以繼續做其他事——意見分歧時交叉審查,高信心修正提示你套用。範圍可為 `base..HEAD`、已暫存(staged)、或未提交的**工作目錄(working tree)**。說出你已知且接受的問題,就不會有審查者再回報它們 |

所有 duet 技能皆遵循 [代理自主原則](references/agent-autonomy.md):代理之間共同解決技術問題;只有在無法協商或涉及政策選擇時才會詢問使用者。

**Triangulate** — 使用者作為參與者的跨模型決策。

| 技能 | 功能 |
|------|------|
| `/triangulate` | Claude + 外部聲音(或說「three voices」讓兩個外部聲音都加入)對同一個問題並行論述,每個聲音可進行網路與程式碼研究。你綜合判斷做出決定。可選擇儲存到 `.koji/plans/` 或 `.koji/research/`,或附加到既有計畫——根據專案目前進行中的項目以對話方式選擇 |

與 `/duet-*` 不同:duet 技能讓 AI 聲音達成共識;`/triangulate` 把**你**保留為第三個參考點與綜合者。

**計畫硬化** — 對鎖定計畫的自主跨模型審查(需要 gstack 與一個外部聲音:agy、codex 或 claude)。

| 技能 | 功能 |
|------|------|
| `/plan-triangulate-review` | 在鎖定的計畫上內聯驅動 gstack 的 `/plan-eng-review`;對每項發現先分流,只有真正有爭議的才跑一輪 Claude↔外部聲音論述(達成共識即自動鎖定,硬性 3 輪上限),最後以一份勘誤(erratum)批准。設計上保持精簡——不是扇出。需以 `triangulate-review` 意圖叫用(非單獨的 `/triangulate`) |

## 設定

`.koji.yaml` 放在專案根目錄。所有欄位皆為選填。

```yaml
docs_dir: .koji              # 工作階段文件位置
template: default            # "default"（完整）或 "simple"（精簡）
archive:
  strategy: numbered         # "numbered"（archive-NN.md）或 "dated"（YYYY-MM/DD-slug.md）
  threshold: 5               # 達到此數量時歸檔
  keep: 1                    # 保留在活躍檔案中的數量
agents:                      # 工作階段條目的標籤
  - Claude
wrap:
  starter_prompt: true       # 為下個工作階段印出 starter prompt
  commit_gate: auto          # auto = 有的話跑 `npm run lint:check` | none | "<指令>"
  commit_gate_timeout: 1800  # 提交閘門逾時秒數（正整數）
gate_checks:                 # /duet-impl 在每個關卡依變更的檔案執行這些檢查（每次執行都會改動檔案的檢查會使審查停止）
  - "*.md => none"           # 樣式 => 指令；`*` 也會比對 /，`none` 表示不需檢查
  - "web/* => npm test --prefix web"   # 沒有規則涵蓋的檔案會執行全部指令
```

全域偏好設定（`commit_strategy` — `together` | `split` | `amend-if-same-session` —、`duet_setup` — 你上次選的 duet 設定 —、`outside_order` — 外部聲音用哪個 CLI、依什麼順序：`agy,codex,claude`（預設）、`codex,agy`、`agy`、`codex` 或 `claude` —、`auto_update` — `true` 時不詢問直接更新 —、`keepawake` — `off` 時 koji 不會讓電腦保持喚醒 —、以及 `session_instructions` — `/kick-off` 在整個工作階段都會遵循的文字，例如回覆風格）放在 `~/.config/koji/config.yaml`。用 `koji-config set <key> "<value>"` 設定。

## 重要功能

**審查與復原。** 在[審查選項](references/reviewer-backend.md#reviewer-options)中，分別設定各提供者的模型、推理強度與逾時秒數（單次審查與各角度），也可為主導者的單一角度設定推理強度，或讓最終審查只由兩個外部聲音進行；說「只用這一次」就不會改動已儲存的設定。`/duet-impl` 執行中也可要求更換關卡或最終審查的審查者；關卡的更換會等進行中的那次審查結束。可讓獨立任務各用[一個工作樹](duet-impl/references/parallel-slices.md)，也可在關卡審查期間用它先做下一段。每個關卡會列出審查修正與這一段都改過的檔案。若兩者衝突，`koji-slices land --3way` 會留下衝突標記讓你處理。在原工作樹執行 `bin/koji-run-record progress "$RUN_DIR"` 可查看進度。`resume` 會顯示已驗證的下一步，若狀態過期則停止。已結束的 `/duet-impl` 只要不是以 BLOCKED 結束、相關資料夾還在，且主導者與分支都沒變，就能接著進行，換一個工作階段也可以。審查者到了時限仍在工作時會獲得更多時間，最多為時限的兩倍。`/duet-review` 的變更超過 300 KB 時，不論扇出設定，每個家族都會分組審查，每位審查者各讀一組檔案；若有一組無人讀過，結論即為 REJECT。

**工作階段選項。** 用 `guide.md#setup` 載入指定章節，加上 `<!-- pin -->` 保留啟動項目。`/wrap` 會建議相關測試，並附上清理報告連結。可用 `bin/koji-checks pre-push '測試指令'` 比對推送前與 `/wrap` 的檢查。它會記錄耗時，保留原指令的結束狀態，不會安裝 Git 掛鉤。

**固定用量的教訓。** `/kick-off` 最多完整列出最近十則教訓，再以一行一則列出放得下的較舊教訓，總量上限為 24,576 位元組。代理會打開與這次工作相關的舊教訓。若篩選失敗，會顯示警告，並在同一上限內擷取檔案開頭。新增 `YYYY-MM-DD — [領域1,領域2] — …` 時，請放在前言之後、舊教訓之前。

**Load on Kick-Off。** 在 `agent-session.md` 的 `## Load on Kick-Off` 區段列出要載入的文件。`/kick-off` 會在讀取前先計算大小，超過 `budget_warn_tokens`（預設 24,000）就提出警告。`/wrap` 會讓清單保持精簡：加入下次工作階段需要完整閱讀的文件，移除不需要的，並列出每項變更、新的總量與復原方式。進行中的計畫只有一或兩份時，系統會自動載入，加入清單會增加 0 位元組。達三份以上時，由清單決定啟動時載入哪些計畫。詳見 [kick-off](kick-off/SKILL.md)。

**文件漂移偵測。** 任何文件都可以用 `covers:` frontmatter 標記它所描述的程式碼路徑。當被覆蓋路徑自文件最後編輯以來的提交數超過閾值時,`/kick-off` 會警告。`/inspect-doc-drift` 會稽核整個專案。完全確定性——不需要 LLM。

**Wrap 零提示。** `/wrap` 全程不提示：`## Load on Kick-Off` 的增減直接套用（並印出改動、總量與還原方法），提交則印出訊息後直接進行、不等待確認。它唯一會問的是提交方式（一次提交，或先程式碼再文件），每台機器問一次，答案會被記住。`wrap.commit_gate` 會在 `/wrap` 提交前先跑你的提交閘門——`auto` 會在 `package.json` 有 `npm run lint:check` 時使用它；閘門失敗絕不默默提交，閘門不存在則略過、絕不致命。`commit_strategy: amend-if-same-session` 會把僅含文件的 wrap 併入你自己本工作階段、尚未推送的最後一次提交（`git commit --amend --trailer`，保留原標題），而不是在後面多掛一個 `docs(koji)` 提交。

**會跟著專案走的記憶。** 在 `/kick-off` 時說「move memory into the repo」，或在 `/koji-init` 回答 yes。koji 就會把專案的記憶筆記放在 koji 文件資料夾（`.koji/memory/`），跟文件一起提交。每台機器上，`/kick-off` 會把 Claude Code 的 auto memory 指向那裡；在其他 harness 裡的 agent 會在 kick-off 時讀索引。`/wrap` 會列出這次 session 新增或修改的每則筆記，含機密的筆記不會進提交。duet 的審查者會拿到擁有者的常設規則（每則規則筆記一行），不會要求擁有者已否決的做法。公開的 repo 不要放記憶。

**Duet 工作流程。** 不會卡住使用者的跨模型代理協作。`/duet-plan` 執行多輪 Claude↔外部聲音對話直到共識,鎖定計畫。執行期間可以隨時補充主題:每位評論者都讀過你補充的內容之前,不算達成共識。`/duet-impl` 依關卡逐步走過計畫,每關都有關卡審查（由誰審查依下方的 duet 設定）,接著針對鎖定計畫中每一項明確承諾稽核累積 diff——這是與品質審查不同的契約驗證。`/duet-review` 由兩到三個模型家族進行對抗式檢查,任何只有一個家族提出的 medium/high 發現皆觸發嚴重程度感知的交叉審查;硬性閘門、`-PRELIMINARY` 後綴,加上由 `/duet-impl` 內聯驅動時的呼叫端事後檢查,確保交叉審查不會被悄悄略過。三個技能皆以背景任務執行審查者——進行中你可以繼續工作；`/duet-impl` 的中間關卡從不卡住。`/duet-review` 的 Claude 端會隨你選的功夫調整深度（預設扇出時）：在 `max`（或明確說「完整審查」、「扇出」、「深度審查」）時，會扇出成五個角度審查者（正確性、移除行為、跨檔呼叫、重用簡化、設計高度），由主代理綜整成單一發現集；`xhigh` 與 `high` 則跑單次整體審查，而說「快一點」、「省 token」即使在 max 下也會強制單次。你指定的外部聲音（兩個都選，或只選一個，例如「codex only」）也能扇出（「fan out claude and agy, agy at high」）；它的各角度發現只以完全相同的指紋合併，絕不經主代理之手，而 duet 設定會記住扇出（說「default fan-out」可還原）。

**會結束的審查迴圈。** 每個發現都要寫出觸發條件與發生的可能性。需要多個罕見條件同時成立的情況會被評為 low，因此不會引發修正回合。`/duet-impl` 的關卡只修正一次，之後只審查修正本身。最終審查只有一輪修正與一次針對修正的審查；之後由仲裁者對每個未解決的點建議 fix、covered 或 accept，由你決定。`/duet-plan` 從第 3 輪起不再因次要問題卡住，第 4 輪先由一位全新的讀者尋找更簡單的根本設計、而不是再打一次補丁，並在第 4 輪後詢問你一次。此時或到達輪數上限時，你也可以先鎖定計畫，再由仲裁者裁決未解決的點。

**Duet 設定。** 每次 duet 執行都從一個問題開始：預算怎麼花。選一種審查策略——`both`（Claude 與外部聲音每一輪、每一關都審查；在關卡與最終審查時交叉審查彼此不一致之處）、`claude-then-codex`（全新上下文的 Claude 審查每一輪與每一關，每次鎖定或通過由一次外部聲音呼叫確認）、`codex`（外部聲音審查一切），或 `claude`（完全不用外部聲音——同一模型家族、訊號較弱，是配額耗盡時的逃生口）——再加上 Claude 與外部聲音各自的功夫層級（`max` / `xhigh` / `high`）、Claude 審查者模型，以及一個或兩個外部聲音：選兩個時，你的兩個外部聲音(Claude Code 下是 agy 與 codex)並排審查，各自是獨立的審查者，所以兩者一致也算共識。選擇會被記住，下一次只需一鍵：沿用或更改。直接在叫用語句裡說出來（「duet impl the oauth plan with both reviewers at max」）就完全不會問。Claude 審查者透過 `setup` 安裝的 `koji-reviewer-*` 代理以你選的功夫執行——永遠是全新上下文，絕不是撰寫端工作階段的 fork；外部聲音則以該功夫執行(agy 會降到其模型提供的最高層級,並註明)。配額規則：當所有外部聲音在「非最終」的審查上都用盡(配額、錯誤或無法啟動)時，koji 會為該次審查改用全新上下文的 Claude 審查者，下一次再試外部聲音；只有最終審查會等待。

**程式碼契合（codebase fit）。** duet 技能會讓新程式碼契合「這個專案」既有的慣例——檔案結構、命名、慣用寫法、分層——而不只看正確性。`/duet-plan` 會在每份計畫中寫入一段 Codebase Fit Contract,`/duet-impl` 的關卡審查與 `/duet-review` 都帶有 `codebase-fit` 審查視角。共用的參考是 koji 文件目錄中的 `CODEBASE_CONVENTIONS.md`:一個中樞,它透過 `sources:` 清單「指向」（而非複製）專案自己的慣例文件——`CONTRIBUTING.md`、`AGENTS.md`、`.cursorrules`、`STYLE.md`——並從審查實際抓到的問題逐步累積標準範例索引與「已否決模式」紀錄。`/koji-init` 為新專案建立它,`/kick-off` 則把它回填到既有專案。

**死碼掃描(dead-code sweep)。** `/duet-review` 與 `/duet-impl` 的關卡審查者會主動標出 diff 讓哪些程式碼路徑變得不可達(`deadcode` finding)——被取代的 helper、結構上已死的分支、永遠不會進入的 match arm。內建例外處理:測試 scaffolding、生成程式碼、以及前向相容/遷移橋接程式碼會被略過,讓「加新路徑、保留舊路徑」的基底搭建階段順利通過。`/duet-impl` 的執行末段報告也會在 promise 稽核旁顯示一個程式碼增刪比(例如 `+2310 / −267 (ratio 8.6:1)`)——基底搭建 vs 重構的元訊號,搭配 deadcode 發現一起判讀。

**三角化(`/triangulate`)。** 當你想要多方論述但希望由「你」當綜合者(而不是讓代理收斂)時:Claude + 外部聲音並行針對單一問題論述,各自可進行網路研究,呈現立場,你權衡與決定。可選擇儲存到 `.koji/plans/` 或 `.koji/research/`,或將綜合段落附加到既有計畫——根據專案目前進行中的項目以對話方式選擇。若要對「鎖定的」計畫做*自主*的逐項硬化,這個迴圈現在已成為獨立技能——**`/plan-triangulate-review`**(見下);單獨的 `/triangulate` 維持為純粹的單一問題引擎。

**計畫硬化(`/plan-triangulate-review`)。** 對「鎖定的」計畫做自主、精簡的跨模型硬化。內聯驅動 gstack 的 `/plan-eng-review`;對每項發現先分流——大多數只需讀原始碼就能反駁或記錄,只有真正有爭議的才進入論述(Claude↔外部聲音,達成共識即自動鎖定,硬性 3 輪上限)。最後以一份勘誤批准已鎖定的決定、跨模型讓步與仍有分歧的項目。需以 `triangulate-review` 意圖叫用(非單獨的 `/triangulate`);需要 gstack 與一個外部聲音(agy、codex 或 claude)。參考執行在 4 次模型呼叫內硬化了一份鎖定的 ADR——是分流迴圈,不是扇出。

**離線(walk-away)工作階段。** `/duet-plan`、`/duet-impl` 與 `/plan-triangulate-review` 會在背景 AI 任務執行期間讓機器保持喚醒(`caffeinate` / `systemd-inhibit` / Windows `SetThreadExecutionState`),並在結束時釋放,讓你能啟動一段長時間執行後離開。若電腦本來就設定為永不睡眠,則不做任何事。(單獨的 `/triangulate` 是互動式的——它把每個決定交給你——因此跟 `/duet-review` 一樣略過喚醒。)僅這些流程採用(絕不包含一般的 `/kick-off`);每次執行各自持有喚醒程序,崩潰的執行不會縮短之後的執行,且具擁有權安全:絕不會關閉你自己啟動的喚醒程序。`/duet-impl` 天生就適合無人值守:預設情況下中間關卡絕不凍結。預設關卡在用盡重試後仍無法通過時,會被記錄成 `deferred-findings.md` 中的延後項目——待你回來時一次全部呈現——並繼續往下走,而不是卡在彈窗提示上。若計畫作者明確標記關鍵關卡為 `<!-- gate: NAME blocking -->`,未解決的 HIGH 會停止該關卡而非延後（有人值守時詢問一次——用 `koji-loop grant` 多給一次重試、覆寫延後、或記為 `BLOCKED` 停止;無人值守時寫入 `BLOCKED`、略過 Step 3,並經由 Step 4 與 Step 6 乾淨結束）。啟動 `/duet-impl` 或 `/duet-plan` 時(或在 `/duet-plan` 執行途中)說「unattended」,整個流程就不再提問:`/duet-impl` 會為仲裁者的修正裁決多跑一輪經審查的修正,並在結束時列出慣例提案,`/duet-plan` 在回合用盡仍無共識時會鎖定最後一版計畫並附上未解決的評論,兩者都會在結果中註明。而外部聲音的配額回覆或啟動失敗也絕不會被誤讀為「零發現→通過」:最後一關之前的關卡會改用全新上下文的 Claude 審查者繼續往下走,只有最終的 `/duet-review` 關卡會退避（約 15 分鐘）並在該提供者的配額視窗內恢復——配額耗盡只會讓流程變慢,絕不會默默記下一次不實的通過審查。每次 `/duet-impl` 執行都會寫入結構化的 `run-record.json`（記錄主導者、功夫、設定來源、跨主導者續接時的既有作者家族排除、透過 `duet-setup.final` 分離關卡與最終審查設定、於 PASS 時驗證的關卡測試收據、綁定樹與 diff 雜湊的不可變 `verdict-history/` 快照，以及依後端調整的承諾稽核與過期檢查），並記錄已完成的外部聲音派送供零呼叫 `--replay` 復原；執行與內嵌審查紀錄及主導者筆記皆保留在 `.koji/runs/`（git 忽略），直到確認已合入預設分支——`/wrap` 會列出可退役的紀錄，由 `koji-run-keep prune --apply` 安全刪除。

**任何主導者:Claude Code、Codex 或 agy。** 技能也能從 Codex 與 agy 執行(`setup` 會把技能連結到兩者都會讀的 `~/.agents/skills`)。執行檔案與紀錄會寫明誰做了什麼。唯一的規則不變:外部聲音一定是與主導者不同的模型家族。在 Codex 底下,外部聲音是 agy 與 claude;agy 主導時先說一次自己的模型(`koji-lead set gemini`)。工具對照:[references/agent-leads.md](references/agent-leads.md)。

**清掉殘留物。** 每次執行開始時,koji 記下當下已有的東西。結束時,它刪除執行目錄,以及主導者標記為這次執行產生的路徑——只限暫存資料夾、git 忽略的檔案與 Xcode DerivedData,而且從不刪除仍在使用中或屬於另一個執行的路徑。沒被告知的新項目會保留,並列出大小。`/wrap` 即使提交失敗也會清理;koji 也會在拿到可用的回覆後,刪除自己的 agy 與 codex 審查工作階段。

**外部聲音:agy 優先,codex 其次,claude 第三。** 每個跨模型技能中的第二個模型永遠不是主導者的家族。每個 CLI 只代表一個家族(agy 是 Gemini、codex 是 GPT、claude 是 Claude),且絕不是主導者自己的 CLI,所以「兩個都用」的組合依主導者而定:Claude Code 用 agy + codex,Codex 用 agy + claude,Gemini 上的 agy 用 codex + claude。Claude CLI 這個聲音唯讀(可上網搜尋)、單一執行、不留會話。koji 先問 agy(Google Antigravity CLI),再問 codex,最後 claude:當其中一個沒有可用的回答——配額、錯誤、逾時、空白回覆,或格式不符的回覆——同一份提示就交給下一個,而執行紀錄會寫明是誰回答的。duet 設定選了兩個外部聲音時,koji 改為同時詢問符合資格的那兩個,各自是獨立的審查者。用 `koji-config set outside_order codex,agy` 更改順序。agy 使用你的 Gemini 模型——GPT 模型,或與主導者同一家族的模型,會被拒絕——功夫則取它所提供、且不超過你所選的最高層級。**agy 預設只讀取檔案**:當審查需要 shell 指令時,改由 codex 回答。一個全域設定 `koji-config set agy_bypass yes` 讓 agy 以略過權限(bypass)模式執行 shell 工具——只在 koji 的包裝器內,你自己的 agy 設定不受影響——並以拒絕規則擋下大部分的寫入與副作用(shell 重新導向與 `$(...)` 除外);專案檔案變動時,`/duet-impl` 的關卡仍會拒絕通過。預設關閉,是因為審查內容可能包含不受信任的文字,例如 PR diff 或網頁。超過約 160 KB 的提示會改以檔案交給 agy 讀取,因為 agy 會截斷內嵌的長提示;codex 在超過 1,048,576 個字元(它可接受的上限)時也以同樣方式交付。koji 讀取的是 codex 的事件,而非它的對話紀錄,因此只是提到配額或 429 的審查,絕不會被誤判為配額不足。`/duet-impl` 的關卡只會在它審查過的那棵樹上通過:若樹在審查期間變動,該關卡會重新審查,而最終審查會以失敗收場(fail closed)。文件資料夾中的記憶筆記不會進入那棵樹,也不會出現在任何審查 diff 中。每一次呼叫都在期限內、並透過同一個包裝器執行——在每一台機器上皆然,包含未安裝 `coreutils` 的原生 macOS。審查過程衍生的任何程序都不會存活得比它久。各種失敗模式被明確區分,因此沒有一種能被讀成一次乾淨的審查:當工作階段「本身」就跑在 codex 或 agy 代理之下時,整個執行會直接停止(審查者 A 不能是外部聲音自己的模型);派送區塊若遺失變數或組出空白提示,會被回報為區塊有誤,絕不會被悄悄降級成替代審查者;而真正的環境失敗——暫存目錄滿了、CLI 卡住——則依照審查者失敗一貫的方式降級,並附上明說的橫幅。koji 也會對已知有 stdin 死鎖問題的 codex CLI 版本提出警告,因為 koji 正是以 stdin 餵入每一份提示。

**計畫與研究工作文件。** `.koji/plans/`(已決定、待實作的工作)與 `.koji/research/`(調查發現,待驗證)。研究檔案以主題為定址單位——新發現會累積進現有主題檔案(`## Decisions` 段落由新到舊),而不是另開以工作階段命名的平行檔案。輕量的 YAML frontmatter(`status:` 欄位,依類型而定:plans 為 pending/in-progress/completed/archived,research 為 unvalidated/validated/archived)。計畫與研究文件可宣告 `pending-checks:`（例如裝置或人工檢查），在用 `koji-plans-research --clear-check <path> <id>` 清除前會擋下 `completed`/`validated`。`/kick-off` 會列出進行中的計畫與研究的狀態，以及已記錄的下一步。已實作並通過、只等這類檢查的計畫只佔一行，只有列在 `## Load on Kick-Off` 時才會載入。`/duet-impl` 會將已完成的計畫標記為 `completed`。若執行結果為 REJECT，而之後的工作階段修好了未解決的發現，`koji-final after` 會把那些提交記錄到計畫中。修訂已實作的計畫時，狀態會回到 `pending`，附上標有日期的勘誤，且只有受影響的 walk 與檢查會失去通過紀錄。可用 `koji-plans-research --set-next-step <path> "<text>"` 記錄下一步。`/wrap` 會依本次工作核對已記錄的下一步。若本次修改的計畫沒有下一步，可提出建議，保留檔案原文。工作文件免做漂移檢查。

## 更詳細的文件

README 刻意保持簡短。詳細內容在各 SKILL.md 中:
- [`kick-off/SKILL.md`](kick-off/SKILL.md)、[`wrap/SKILL.md`](wrap/SKILL.md)、[`take-note/SKILL.md`](take-note/SKILL.md)、[`koji-init/SKILL.md`](koji-init/SKILL.md)、[`inspect-doc-drift/SKILL.md`](inspect-doc-drift/SKILL.md)
- [`duet-plan/SKILL.md`](duet-plan/SKILL.md)、[`duet-impl/SKILL.md`](duet-impl/SKILL.md)、[`duet-review/SKILL.md`](duet-review/SKILL.md)
- [`triangulate/SKILL.md`](triangulate/SKILL.md) — Claude + 外部聲音 + 你 = 一個決策的三個參考點
- [`plan-triangulate-review/SKILL.md`](plan-triangulate-review/SKILL.md) — 對鎖定計畫的自主逐項硬化(驅動 `/plan-eng-review` + 逐項論述)
- [`references/agent-autonomy.md`](references/agent-autonomy.md) — duet 技能共用的自主原則
- [`references/reviewer-backend.md`](references/reviewer-backend.md) — 審查者後端對應表、唯讀條款、配額規則
- [`tests/run.sh`](tests/run.sh) — bash 輔助腳本的 fixture 測試器（`tests/run.sh [case]`）;不是安裝閘門

## 常見問題

**工作階段文件存放在哪裡?** 在每個專案的 `.koji/` 目錄中,提交到 git。`~/.config/koji/` 只儲存全域偏好設定。

**為什麼 `/kick-off` 會問我 bypass 金鑰的事?** 舊版 `/koji-init` 曾把 `permissions.defaultMode: bypassPermissions` 寫進 `.claude/settings.local.json`。自 Claude Code 2.1.257 起,這個鍵在專案層級已無效,所以 `/kick-off` 會提議移除它,而 `/wrap` 的權限整理現在改從使用者與受管設定讀取實際生效的模式。koji 絕不會寫入 `~/.claude/settings.json`。

**`/koji-init` 會覆蓋現有文件嗎?** 不會。若在 `docs/` 找到現有工作階段檔案,koji 會詢問要遷移還是保留原處。內容會被保留。

**與 gstack 衝突嗎?** 不會。技能名稱不同,設計為共存。

**會回傳資料嗎?** 沒有遙測,沒有分析。所有工作階段資料留在你的儲存庫中。

## 支援

- **Claude Code**（主要目標)
- **Codex** 與 **agy** 作為主導者([references/agent-leads.md](references/agent-leads.md))
- 任何能讀取 markdown 技能檔案的 AI 代理

## 授權

MIT
