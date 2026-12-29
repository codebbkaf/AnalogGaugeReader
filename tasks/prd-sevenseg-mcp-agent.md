# PRD：七段顯示器辨識、App 內 MCP，以及內建語言模型自動完成今日任務的展示

## 1. 簡介

這個功能有三部分，都做在原本的 AnalogGaugeReader 專案：

1. **七段顯示器辨識**：自己訓練一個小型偵測模型，轉成 Core ML 放進 App。它要認得 0–9、小數點和負號。這個模型和既有模型一樣，要寫上技術說明、大約記憶體和硬碟大小。
2. **App 內的 MCP server**：用官方 MCP Swift SDK，把 App 的功能做成 MCP 工具，包括讀指針錶頭、讀七段顯示器、讀表格與圖表、讀寫今日任務單。全部在 App 裡、離線執行。
3. **今日任務模擬**：畫面上有兩個按鈕，分別用 Qwen3-VL 2B 和 Qwen3.5 0.8B。按下後，模擬的「任務 API」隨機產生一份今日任務單。每個任務是一張要辨識的照片和一個要填的欄位，例如「這個壓力錶是否大於 6 bar？填 yes / no」。接著，被選的內建語言模型只透過 MCP 呼叫 App 的工具，自動填完並送出任務單。畫面即時顯示每次 MCP 呼叫，最後和正確答案比對打分。

目的是展示：App 內建的語言模型，可以透過已經建好的 MCP，幫使用者完成每天的辨識工作。

## 2. 目標

- 七段顯示器：在合成驗證集上，字元正確率 ≥ 98%，小數點與負號的召回率 ≥ 97%。在下載的真實照片上，整串數值完全正確 ≥ 70%（實際結果寫進 README）。
- MCP：每個工具都能用 MCP 用戶端在 App 內呼叫，用 `tools/list` 和 `tools/call` 測試。
- 模擬：每次產生的任務單都是隨機的，每份 4–6 個任務，涵蓋三種照片：指針錶頭、七段顯示器、Excel 樣式的圖表或表格。
- 兩個模型都能從頭跑到送出任務單。在 Mac 上各跑 5 次，記錄完成率、正確率、步數和時間。
- 每張下載的照片都有來源、作者和授權紀錄，App 內有顯示出處的畫面。

## 3. User Stories

### US-001：下載任務用的照片，標上答案與出處
**Description:** As a 展示者, I want 一批真實照片當任務題目, so that 模擬看起來像真實工作。

**Acceptance Criteria:**
- [ ] 從 Wikimedia Commons 等網站下載照片，只收 Public Domain、CC0、CC BY、CC BY-SA 授權，不收 NC（非商業）和 ND（禁止改作）。
- [ ] 數量：
  - 指針錶頭 ≥ 12 張。
  - 七段顯示器 ≥ 12 張，其中至少 3 張有小數點、至少 2 張有負號。
  - Excel 樣式的圖表或表格 ≥ 8 張，上面要有看得到的數字。
- [ ] 圖表或表格若找不到 8 張合用的授權照片，不足的部分可以事先用腳本產生成靜態 PNG（不是每次執行時繪製），來源標成「合成」，並寫進 progress.txt。
- [ ] 照片縮到長邊 ≤ 1600 px，放在 `AnalogGaugeReader/SimulationImages/`，並加進 App 的 Resources。
- [ ] `SimulationImages/catalog.json` 每張照片記錄以下欄位：
  - `id`、`file`、`kind`（`gauge` / `sevenSegment` / `chart`）
  - `answers`（數值、單位；圖表則是多個「項目 → 數值」）
  - `sourceURL`、`author`、`license`
  - `verified: false`（答案由 Ralph 看圖標註，等人工確認）
- [ ] 一個測試讀取 catalog.json，檢查每個檔案都存在、欄位齊全、授權在允許清單內。
- [ ] 不把 `reference/` 資料夾裡的照片放進來（授權不明）。
- [ ] Typecheck passes
- [ ] Tests pass

### US-002：產生七段顯示器合成訓練資料
**Description:** As a 開發者, I want 大量帶標註的七段顯示器合成圖, so that 可以訓練偵測模型。

**Acceptance Criteria:**
- [ ] `scripts/sevenseg/generate.py` 用程式畫七段字形（不用字型檔，避免授權問題），共 12 類：`0`–`9`、`.`、`-`。
- [ ] 隨機變化項目：
  - 位數 1–6，可有小數點和開頭的負號。
  - 顏色：LCD 灰底黑字、LED 黑底紅、綠、藍字。
  - 段的粗細與斜體角度、沒亮的段淡淡顯示（ghost segments）。
  - 外框、透視變形、模糊、雜訊、反光、JPEG 壓縮。
  - 背景：純色、雜訊或漸層。
- [ ] 輸出 YOLO 格式標註（每個字元一個框，小數點也是一個框）：訓練集 ≥ 20,000 張，驗證集 ≥ 2,000 張，用不同的亂數種子。
- [ ] Python 版本和套件用 `scripts/sevenseg/requirements.txt` 鎖定，虛擬環境放在 git 忽略的資料夾，產生的資料也不進 git。
- [ ] 產生 20 張預覽圖並把框畫上去，人工看過標註位置正確（寫進 progress.txt）。
- [ ] Typecheck passes

### US-003：訓練七段偵測模型並轉成 Core ML
**Description:** As a 開發者, I want 一個能放進 App 的小型七段偵測模型, so that 可以在 iPhone 上離線辨識。

**Acceptance Criteria:**
- [ ] `scripts/sevenseg/train.py` 是自己寫的 PyTorch 單階段偵測器（YOLO 類的 anchor-free 架構，例如 CenterNet 或 FCOS 式），不用 Ultralytics，因為它是 AGPL 授權。
- [ ] 參數 ≤ 3M，輸入固定（例如 320×320，灰階或 RGB，由 Ralph 決定並寫明）。
- [ ] 在 Mac 上用 MPS 或 CPU 訓練，訓練時間 ≤ 2 小時。訓練指令與亂數種子寫進 README。
- [ ] 合成驗證集上：字元正確率 ≥ 98%，小數點與負號的召回率各 ≥ 97%。
- [ ] `scripts/sevenseg/export_coreml.py` 用 coremltools 9 轉成 `SevenSegmentDetector.mlpackage`，大小 ≤ 10 MB。
- [ ] 用同一張圖比對 PyTorch 和 Core ML 的輸出，差異在容許範圍內。
- [ ] 訓練好的模型要進 git：放在 `ModelAssets/SevenSegment/SevenSegmentDetector.mlpackage`，在 `.gitignore` 加例外。它是自己訓練的，沒有下載腳本可以重建。
- [ ] 加進 App 的 Resources，以及「Check Model Files」build phase 的 inputPaths。
- [ ] Typecheck passes

### US-004：把偵測結果組成數值（GaugeCore）
**Description:** As a 開發者, I want 把偵測到的字元框組成正確的數字, so that 小數點和負號不會擺錯位置。

**Acceptance Criteria:**
- [ ] `GaugeCore/SevenSegmentDecoder.swift`：輸入字元框（類別、框、信心），輸出 `SevenSegmentReading`，內容包括：
  - `text`（例如 `"-12.50"`）
  - `value: Double?`
  - `confidence`
  - `lines`（多行顯示器分成多行）
- [ ] 規則：
  - 依 y 座標分行，每行依 x 座標排序。
  - 重疊的框保留信心較高的。
  - 小數點只接在數字之後，一個數字最多一個小數點。
  - 負號只能在開頭；位置不合理的字元丟掉並降低信心。
- [ ] 至少 10 個單元測試，包括：小數點在框的右下角、兩個小數點、負號在中間、兩行顯示、空輸入。
- [ ] Typecheck passes
- [ ] Tests pass

### US-005：七段辨識的 Core ML 讀取器與準確度量測
**Description:** As a 開發者, I want 一個呼叫 Core ML 模型的讀取器, so that App 和 MCP 都能用同一套方法讀七段顯示器。

**Acceptance Criteria:**
- [ ] `GaugeCore/SevenSegmentReader.swift`：`read(_ image: CGImage) async throws -> SevenSegmentReading`，內部用 `SevenSegmentDetector` 和 `SevenSegmentDecoder`。照片先經過 `UprightImage`，再依模型輸入縮放（保持比例補邊），結果座標轉回原圖。
- [ ] 量測測試，以環境變數開啟：
  - 合成驗證集：結果寫進 progress.txt。
  - US-001 的七段照片：完全正確 ≥ 70%；未達標時寫下失敗的照片和原因。
- [ ] 在 Release 量測單張時間，在 Mac 上 ≤ 0.2 秒。
- [ ] Typecheck passes
- [ ] Tests pass

### US-006：App 裡的七段顯示器辨識畫面與模型資訊
**Description:** As a 使用者, I want 在 App 裡拍照或選照片來讀七段顯示器, so that 我可以直接驗證這個模型。

**Acceptance Criteria:**
- [ ] 首頁新增「七段顯示器」入口，可以拍照或從相簿選照片。
- [ ] 結果畫面顯示：
  - 大字讀值（含負號和小數點）。
  - 照片上畫出每個字元框，標上類別。
  - 信心低時顯示提示。
- [ ] 和既有模型一樣顯示模型資訊：
  - 名稱「七段顯示器偵測（自訓練）」。
  - 技術說明，例如：「單階段物件偵測（Core ML）：小型卷積網路找出每個字元（0–9、小數點、負號）的位置，再依位置組成數值」。
  - 記憶體和硬碟大小：實際量測後填入，記憶體用 Instruments 或 `phys_footprint` 量。
- [ ] 模擬器截圖確認畫面正確，用 US-001 的一張七段照片。
- [ ] Typecheck passes
- [ ] Verify in simulator (screenshot via the `/tmp` UI-test driver pattern in progress.txt)

### US-007：讀表格與圖表的工具（Vision）
**Description:** As a 開發者, I want 一個能讀出 Excel 樣式圖表與表格數值的方法, so that 任務可以問「三月的數值是多少」。

**Acceptance Criteria:**
- [ ] `GaugeCore/ChartTableReader.swift`：
  - 表格用 Apple Vision 的 `RecognizeDocumentsRequest`（iOS 26 起）讀出儲存格。
  - 圖表用文字辨識取得所有文字與位置，依 x 座標對齊（直條圖）或 y 座標對齊（橫條圖），把類別標籤配上資料標籤數值。
- [ ] 輸出 `ChartTableReading`：
  - `table: [[String]]?`
  - `pairs: [(label, value)]`
  - `texts: [(text, box)]`，給語言模型看的原始資料
- [ ] US-001 的圖表與表格照片上，能配對出的「項目 → 數值」正確率寫進 progress.txt。至少一半照片的配對完全正確。
- [ ] Typecheck passes
- [ ] Tests pass

### US-008：App 內 MCP server 與辨識工具
**Description:** As a 開發者, I want 把 App 的辨識功能做成標準的 MCP 工具, so that 內建語言模型（或之後其他 MCP 用戶端）能呼叫它們。

**Acceptance Criteria:**
- [ ] 加入官方 `modelcontextprotocol/swift-sdk`，版本鎖定，兩個 Package.resolved 一起提交。需要時調高 GaugeKit 的最低平台版本，並寫進 progress.txt。
- [ ] 新 target `GaugeMCP`（依賴 GaugeCore 和 MCP SDK，不依賴 MLX），裡面是 `GaugeMCPServer`。
- [ ] 用 App 內部的連線，不開網路埠：SDK 有 in-memory transport 就用；沒有的話，自己寫一對實作 SDK `Transport` 協定的記憶體連線。
- [ ] 工具清單如下。每個都要有清楚的中英文說明和 JSON Schema 參數：

  | 工具 | 參數 | 回傳 |
  |---|---|---|
  | `list_recognition_methods` | 無 | 各辨識做法的名稱、技術、記憶體、硬碟 |
  | `read_analog_gauge` | `image_id`，`method`（預設 `gaugelens_mv2npp`，只允許 Core ML 指針做法） | 讀值、單位、信心、說明 |
  | `read_seven_segment` | `image_id` | 文字、數值、信心 |
  | `read_chart_or_table` | `image_id` | 表格或「項目 → 數值」配對，以及原始文字 |
  | `compare_value` | `value`、`operator`（`>`、`>=`、`<`、`<=`、`==`）、`threshold` | `yes` / `no` |

- [ ] `image_id` 對應 US-001 的 catalog.json，或使用者在 App 裡選的照片。找不到時回傳 MCP 工具錯誤（`isError: true`）和可讀的訊息，不讓 App 崩潰。
- [ ] 測試用 MCP 用戶端在同一個程序裡連上 server，呼叫 `tools/list` 和每個工具的 `tools/call`。
- [ ] Typecheck passes
- [ ] Tests pass

### US-009：模擬的今日任務 API 與任務單工具
**Description:** As a 展示者, I want 每次都隨機產生一份今日任務單, so that 模擬像是從公司 API 拿到當天的工作。

**Acceptance Criteria:**
- [ ] `GaugeCore/TaskListService.swift`：模擬的 HTTP API。它是 async、隨機延遲 0.3–1.0 秒，回傳 JSON 格式的今日任務單（`date`、`tasks`），可以注入亂數種子讓測試固定。
- [ ] 每份任務單有 4–6 個任務，從 catalog.json 隨機選照片，每份至少涵蓋 2 種照片。任務類型：
  - 指針或七段：「讀出數值」填數字。
  - 指針或七段：「是否大於（或小於）X」填 yes / no。X 隨機，但和真實值至少差 5% 滿刻度，避免模稜兩可。
  - 圖表：「某項目的數值」填數字，或「哪個項目最大」填項目名稱。
- [ ] 每個任務有 `task_id`、`image_id`、`question`、`answer_type`（`number` / `yes_no` / `text`）、`unit`。正確答案只放在 server 端，不出現在任務單裡。
- [ ] `GaugeMCPServer` 新增的工具：
  - `get_today_tasks`：取得任務單。
  - `fill_task_answer(task_id, answer)`：檢查格式，錯了回傳說明。
  - `submit_task_list`：回傳已填和未填數量。
- [ ] `TaskScorer` 比對答案：數字容許誤差 3% 滿刻度（七段要完全相同）；yes / no 和文字要完全相同（忽略大小寫與空白）。
- [ ] 測試：同一個亂數種子產生相同任務單；不同種子不同；打分規則正確；格式錯誤會被拒絕。
- [ ] Typecheck passes
- [ ] Tests pass

### US-010：語言模型透過 MCP 完成任務的代理流程（不含真模型）
**Description:** As a 開發者, I want 一個「模型 ↔ MCP 工具」的對話迴圈, so that 任何會呼叫工具的模型都能完成任務單。

**Acceptance Criteria:**
- [ ] `GaugeMCP/TaskAgent.swift`：
  - 協定 `ToolCallingModel`：輸入訊息和工具定義，輸出文字或工具呼叫。
  - `TaskAgent(model:client:)`：用 MCP 用戶端的 `tools/list` 取得工具，轉成模型用的工具定義，然後一直重複：產生 → 透過 MCP `tools/call` 執行 → 把結果當工具訊息送回，直到呼叫 `submit_task_list`。
- [ ] 系統提示（繁中加英文工具名）說明流程：先 `get_today_tasks`，每個任務先呼叫對應的辨識工具，需要比較時用 `compare_value`，再 `fill_task_answer`，最後 `submit_task_list`。
- [ ] 防護機制：
  - 最多 40 步；同一個任務連續失敗 3 次就跳過。
  - 工具呼叫的 JSON 壞掉時，把錯誤訊息回給模型讓它重試。
  - 支援取消。
- [ ] 每一步發出 `AgentEvent`（模型輸出、工具呼叫、工具結果、填答、完成、錯誤），給畫面即時顯示。
- [ ] 用一個照劇本回答的假模型測試：正常完成；JSON 壞掉後重試；超過步數上限停止；取消時停止。
- [ ] Typecheck passes
- [ ] Tests pass

### US-011：Qwen3-VL 2B 與 Qwen3.5 0.8B 的工具呼叫實作（MLX）
**Description:** As a 開發者, I want 兩個內建模型都能輸出工具呼叫, so that 它們能驅動 TaskAgent。

**Acceptance Criteria:**
- [ ] `GaugeMLX/MLXToolCallingModel.swift` 實作 `ToolCallingModel`，用既有的模型資料夾（Qwen3-VL-2B-Instruct-4bit、Qwen3.5-0.8B-4bit）和 `LocalTokenizerLoader`。
- [ ] 工具定義透過 chat template 的 `tools` 傳入。
- [ ] 工具呼叫的解析方式：
  - mlx-swift-lm 3.33 內建的工具呼叫解析能正確處理這兩個模型時，就用內建的。
  - 不能的話，自己解析 `<tool_call>{"name":…,"arguments":…}</tool_call>`。
  - Qwen3.5 若輸出 XML 式的 `<function=…>` 格式，也要能解析。
  - 實際採用的格式寫進 progress.txt。
- [ ] Qwen3.5 關閉思考模式，或把 `<think>` 內容剝掉、不當成答案。
- [ ] 只送文字給模型、不送照片。照片由 MCP 工具處理，以節省記憶體和時間。
- [ ] 用完釋放記憶體，與既有 `VisionModelService` 的釋放方式一致。
- [ ] 整合測試在 Mac 上用真模型（放在序列化的整合測試 suite），每個模型跑 1 份固定種子的任務單，必須送出任務單。正確率記錄在 progress.txt，不設門檻。
- [ ] 模擬器沒有 MLX，維持既有 `GAUGE_STUB` 的做法：模擬器用照劇本的假模型。
- [ ] Typecheck passes
- [ ] Tests pass

### US-012：「今日任務模擬」畫面
**Description:** As a 展示者, I want 按一個按鈕就讓內建模型自動完成今日任務, so that 觀眾看得到模型如何透過 MCP 做事。

**Acceptance Criteria:**
- [ ] 首頁新增「今日任務模擬（MCP 展示）」入口，畫面上方有兩個按鈕：
  - 「用 Qwen3-VL 2B 完成今日任務」
  - 「用 Qwen3.5 0.8B 完成今日任務」
- [ ] 按下後依序：
  1. 呼叫模擬 API 取得任務單，顯示表單：每列有照片縮圖、問題、答案欄（一開始空白）。
  2. 載入模型，顯示「載入模型中」。
  3. 開始代理流程：答案欄隨 `fill_task_answer` 即時填入。
- [ ] 下方是「MCP 呼叫紀錄」：每一筆顯示工具名稱、參數、結果摘要、耗時，可展開看完整 JSON。
- [ ] 完成後每一列顯示對或錯（正確答案此時才顯示），總結列出：正確數／總數、總時間、步數、MCP 呼叫次數。
- [ ] 可以取消；取消或完成後釋放模型。跑的過程中另一個按鈕不能按。
- [ ] 每次按都是新的隨機任務單。
- [ ] 「照片出處」頁列出每張照片的作者、授權和來源網址（CC BY / BY-SA 必須標示）。
- [ ] 模擬器用照劇本的假模型跑完整流程並截圖：表單填好、紀錄有內容、總結正確。
- [ ] Typecheck passes
- [ ] Verify in simulator (screenshot via the `/tmp` UI-test driver pattern in progress.txt)

### US-013：量測結果與文件
**Description:** As a 使用者, I want 知道兩個內建模型實際完成任務的能力, so that 我可以評估導入的效果。

**Acceptance Criteria:**
- [ ] 在 Mac 上用 Release，每個模型跑 5 份不同種子的任務單。記錄：
  - 送出率、答案正確率
  - 平均步數、平均時間
  - 工具呼叫 JSON 壞掉的次數
  - 最常見的錯誤類型
- [ ] README 新增：
  - 七段模型的技術、訓練方式、驗證結果、授權（自訓練，程式碼與權重的授權）。
  - MCP 工具清單與參數。
  - 任務模擬的流程圖（文字即可）。
  - 上述量測表、已知限制（例如 0.8B 容易填錯格式）。
  - 照片出處說明。
- [ ] 舊功能沒有變差：
  - 既有套件測試全部通過。
  - 指針辨識的 `comparesMethodsOnReferencePhotos()` 結果與改前一致，有差異要說明。
- [ ] Typecheck passes
- [ ] Tests pass

## 4. Functional Requirements

- FR-1：七段偵測模型認得 12 類（0–9、`.`、`-`），完全在 iPhone 上用 Core ML 執行。
- FR-2：七段讀值依位置組成，小數點只接在數字之後，負號只能在開頭。
- FR-3：七段模型在 App 內顯示名稱、技術、記憶體和硬碟大小，格式與既有模型相同。
- FR-4：App 內的 MCP server 使用官方 MCP Swift SDK，用 App 內部連線，不開網路埠。
- FR-5：MCP 工具必須涵蓋 App 的辨識功能（指針、七段、圖表／表格、辨識做法清單）與任務單操作（取得、填答、送出），外加 `compare_value`。
- FR-6：今日任務單由模擬 API 隨機產生，每份 4–6 題，題目答案不外露給模型。
- FR-7：內建語言模型只能透過 MCP 工具取得辨識結果與填答，不能直接讀照片或正確答案。
- FR-8：模擬畫面即時顯示任務表單的填寫過程與每次 MCP 呼叫，完成後打分。
- FR-9：每次只載入一個語言模型，用完釋放。
- FR-10：所有下載照片都記錄來源、作者、授權，並在 App 內標示。

## 5. Non-Goals

- 不開放區網或網際網路上的 MCP 端點；外部 MCP 用戶端（例如 Mac 上的 Claude）連進來不在範圍內。
- 不連接真正的公司任務 API；任務單一律由模擬 API 產生。
- 七段模型不認字母、冒號、單位符號（例如 °C、%），也不處理點陣顯示器。
- 不重新訓練或修改既有的指針模型與語言模型。
- 不讓語言模型直接看照片回答（那是既有「直接讀值」做法的範圍）。

## 6. Design Considerations

- 模擬畫面分成上下兩部分：上面是任務表單（像一份工作清單），下面是 MCP 呼叫紀錄（像終端機 log）。
- 答案剛被填入時短暫標亮，讓觀眾看得出是模型剛填的。
- 繼續使用既有的 `MethodSelection`／`ComparisonView` 風格與文字寫法（直接寫繁體中文）。

## 7. Technical Considerations

- **記憶體**：Qwen3-VL 2B 約 3.2 GB，Qwen3.5 0.8B 約 2.2 GB；加上 Core ML 指針與七段模型（< 0.5 GB）。同時只載入一個語言模型。
- **小模型的工具呼叫能力有限**：0.8B 可能填錯格式或跳步驟。靠 `compare_value`、清楚的錯誤訊息與重試來補，結果誠實寫進量測表。
- **授權**：
  - 不用 Ultralytics（AGPL）。
  - 七段字形用程式畫，不用字型檔。
  - CC BY-SA 照片必須標示作者和授權。
  - 既有 mv2npp 是 AGPL，與這次無關，但 README 仍要寫清楚。
- **MCP Swift SDK** 的最低平台版本可能高於 GaugeKit 目前的 iOS 17／macOS 14。App 本身是 iOS 26.6，所以只需調高套件設定。
- **下載的檔案是不可信資料**：只當圖片處理，不執行任何下載的程式碼。Python 腳本放在 `scripts/sevenseg/`，資料放在另外的資料夾。
- **既有的模式**（見 progress.txt 的 Codebase Patterns）：
  - MLX 程式只放 `GaugeMLX`。
  - 量測一律用 Release。
  - 兩個測試不能同時跑。
  - 新模型資料夾要更新 pbxproj 和「Check Model Files」。

## 8. Success Metrics

- 七段照片完全正確 ≥ 70%；合成驗證集字元正確率 ≥ 98%。
- Qwen3-VL 2B 在 5 次模擬中送出率 100%。兩個模型的正確率都有實際數字。
- 觀眾看模擬畫面時，能一步一步看到「取得任務 → 呼叫辨識工具 → 比較 → 填答 → 送出」。

## 9. Open Questions

- 如果 Wikimedia Commons 上合用的「Excel 圖表」照片不夠，可以接受事先產生的靜態圖表 PNG 嗎？目前 PRD 允許，並標成「合成」。
- 答案由 Ralph 看圖標註（`verified: false`），需要使用者之後人工確認嗎？
- 之後是否要開放區網 MCP 端點，讓 Mac 上的其他 AI 呼叫 App 的工具？
