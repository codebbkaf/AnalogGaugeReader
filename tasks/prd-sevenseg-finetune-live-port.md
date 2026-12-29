# PRD：七段模型微調、即時辨識模式，以及移植到 AnalogGaugeReader_Gaugelens（離線開發用）

## 1. 簡介

這次有三部分，依序做完，同一次 Ralph 執行：

1. **七段顯示器模型微調**（AnalogGaugeReader）：目前自己訓練的七段偵測模型讀不出 Mitutoyo 量表那種 LCD（細的斜體筆畫、筆畫之間有空隙、偏黃底色、細長負號、拍螢幕的摩爾紋）。擴充合成資料產生器 `generate.py` 加入這類顯示器，從我們自己的 `best.pt` 接著訓練（微調），再轉回 Core ML。`reference/digital_seven_segment/` 的 4 張照片（實際值都是 `-0.02365`）**只用來驗證，不拿來訓練**。
2. **即時辨識模式**（AnalogGaugeReader）：儀表讀取與七段顯示器目前只能「拍照」或「從相簿選取」。新增第三種方式「即時辨識」：開啟相機串流，連續辨識每一張畫面。每個辨識到的數值都記一票（信心低也算），使用者按「停止」後，依票數由多到少列出，讓使用者選一個。畫面上要顯示這次參與辨識的 AI 模型名稱與參數量。
3. **移植到 AnalogGaugeReader_Gaugelens**：使用者要在一台**不能連外部網路（不能下載 Hugging Face 模型）**的封閉環境電腦上開發。把 AnalogGaugeReader 的七段顯示器（程式、自訓練模型、訓練腳本）與即時辨識模式移植到 AnalogGaugeReader_Gaugelens。gaugelens 與 mv2npp-gauge-pose 的模型檔已經 commit 在 Gaugelens 的 `NeedleModels/`。最後合併進 Gaugelens 的 `main` 並推上 GitHub，讓那台電腦 clone 下來就有全部需要的程式碼與三個模型。Qwen3-VL 2B、Qwen3.5 0.8B、SmolVLM2 500M 這三個語言模型**留在 AnalogGaugeReader，不移植**。

## 2. 目標

- 微調後，4 張 `digital_seven_segment` 照片中，整串讀值完全等於 `-0.02365` 的張數比微調前多（微調前是 0 張）。
- 微調不讓舊的表現變差：原本的合成驗證集字元正確率 ≥ 98%；14 張任務七段照片（`SimulationImages` 的 sevenseg-*）完全正確的張數不少於微調前的 11 張。
- 產生資料加訓練，在這台 Mac（M3 Max）上共 30–40 分鐘（最多 60 分鐘）。
- 即時辨識：儀表（gaugelens、mv2npp、互相檢查）與七段顯示器都能用。每個數值都記一票，停止後依票數排行，使用者點選一個值。畫面持續顯示參與的模型與參數量。
- Gaugelens：從 GitHub 上新 clone 的 `main`，不必下載任何東西就能編譯、跑測試，並包含三個 Core ML 模型與七段訓練腳本。

## 3. User Stories

> 分支：US-001～US-007 在 **AnalogGaugeReader** 的 `ralph/sevenseg-finetune-live`（從目前的 `ralph/sevenseg-mcp-agent` 開出）。US-008～US-012 修改隔壁資料夾 `../AnalogGaugeReader_Gaugelens`（同一層的 `/Users/red/Documents/SourceCode/ios_project/demo/AnalogGaugeReader_Gaugelens`），在那邊的分支 `ralph/offline-port`（從 `feat/mv2npp-pivot-scale` 開出）commit，用 `git -C ../AnalogGaugeReader_Gaugelens ...`。AnalogGaugeReader 這邊只 commit `prd.json` 與 `progress.txt` 的更新。

### US-001：擴充 generate.py，加入 Mitutoyo 式 LCD
**Description:** As a 開發者, I want 合成資料包含細斜體、偏黃、有摩爾紋的 LCD, so that 模型能學會讀這類顯示器。

**Acceptance Criteria:**
- [ ] `scripts/sevenseg/generate.py` 新增一種顯示器樣式（例如 `lcd_thin`），可用參數控制出現比例（預設約 35%，其他樣式照舊）。樣式包含：
  - 細的斜體筆畫（筆畫寬約為字高的 5–9%，斜體 6–14°），相鄰段之間有明顯空隙。
  - 偏黃或偏綠灰的 LCD 底色、深色字，外面有深色圓形或圓角錶殼，顯示器只佔錶殼的一部分。
  - 開頭的負號是細長的橫線（長度約為字寬的 0.8–1.2 倍、粗細與筆畫相同），垂直位置在字的中間。
  - 小數點畫在兩個數字之間的下方，框標註在正確位置；不在其他地方畫出像小數點的點。
  - 偶爾出現的單位小字與右側小符號（例如 `in`、`mm` 或一小段橫線），不標成字元，讓模型學會忽略。
  - 模糊（高斯或動態模糊）與摩爾紋（疊加細的正弦條紋或網點後再縮放），各約 30% 的機率。
  - 顯示器在畫面中佔 30–100% 的寬度（包含佔滿畫面的構圖）。
- [ ] 舊的樣式與 `--seed` 結果不變：用相同參數、`lcd_thin` 比例設成 0 時，產生的前 20 張與修改前逐位元相同（用雜湊比對，寫進 progress.txt）。
- [ ] 產生 20 張 `lcd_thin` 預覽圖（`preview.py`，畫上框），Ralph 看過、確認框的位置正確，並與 `reference/digital_seven_segment/` 的 4 張照片目視比較外觀是否接近（只看，不複製任何像素），結論寫進 progress.txt。
- [ ] 預覽圖與資料放在 git 忽略的 `TrainingData/`，不進 git。
- [ ] Typecheck passes

### US-002：從 best.pt 微調七段模型，驗證後才換掉 App 的模型
**Description:** As a 使用者, I want 七段模型讀得出 Mitutoyo 量表, so that 這類照片也能辨識。

**Acceptance Criteria:**
- [ ] `train.py` 新增 `--init <checkpoint>`：只載入模型權重（不載入 optimizer 與 epoch），從頭計算學習率排程。只載入我們自己產生的 `TrainingData/sevenseg/run/best.pt`。
- [ ] 資料：新產生一份訓練集（例如 12,000 張，`lcd_thin` 約 35%），與原本的 2 萬張訓練集混在一起，或直接用新的一份（Ralph 決定並寫明）。另產生一份 `lcd_thin` 專用驗證集（例如 1,000 張，不同種子）。
- [ ] 微調：學習率約 2e-4（原本的 1/10）、5–10 輪，輸出到新的資料夾（例如 `TrainingData/sevenseg/run-ft/`），不覆蓋原本的 `run/`。產生資料加訓練的總時間記錄在 progress.txt（目標 30–40 分鐘，上限 60 分鐘；用 `--max-minutes` 分段跑）。
- [ ] 評估（寫進 progress.txt，微調前後並列）：
  - 原本的合成驗證集：字元正確率、小數點召回率、負號召回率。
  - 新的 `lcd_thin` 驗證集：同上。
  - 14 張任務七段照片（`SevenSegmentMeasurementTests`）：完全正確的張數與每張讀值。
  - 4 張 `reference/digital_seven_segment/` 照片：每張的讀值（用 App 的 `SevenSegmentReader` 讀整張照片），以及完全等於 `-0.02365` 的張數。這 4 張不進任何訓練資料，也不拿來挑選訓練參數；只比較最後的模型。
- [ ] 用 `export_coreml.py` 轉成 Core ML，並做 PyTorch 與 Core ML 的輸出比對。
- [ ] **只有在**以下三項都成立時，才替換 `ModelAssets/SevenSegment/SevenSegmentDetector.mlpackage`：原本的合成驗證集字元正確率 ≥ 98%、14 張任務照片完全正確 ≥ 11 張、4 張照片完全正確的張數 > 0。不成立時保留原本的模型，把結果與失敗原因寫進 progress.txt，並把這個 story 的 `notes` 寫明「未替換」。
- [ ] 不修改 `SevenSegmentReader` 的搜尋流程（上一輪已確認單靠搜尋流程無法讀對）。
- [ ] Typecheck passes
- [ ] Tests pass

### US-003：即時辨識的投票邏輯（GaugeCore）
**Description:** As a 開發者, I want 一個與畫面無關的投票計數器, so that 儀表與七段的即時辨識共用同一套規則，並能用單元測試驗證。

**Acceptance Criteria:**
- [ ] `GaugeCore/LiveVoteTally.swift`（名稱可調整），純 Swift，不依賴 SwiftUI、UIKit、AVFoundation。
- [ ] 每一張畫面的結果都記一筆：
  - 有讀值：記一票，信心低、推估值（`needleEstimated`）、超出刻度的值都算。頭尾不明有 A／B 兩個候選時，只記 A。
  - 沒有讀值：只計入「未讀到」的次數，不進排行。
- [ ] 分組規則：
  - 儀表：依「單位 + 四捨五入後的數值」分組。分組的間距 = 10^floor(log10(全刻度 ÷ 100))，全刻度取該次讀值的刻度最大值減最小值（例如全刻度 1000 → 間距 10；1 MPa → 0.01）。沒有全刻度時用數值的 3 位有效數字。
  - 七段：依主行的文字完全相同分組（例如 `-0.02365`），空字串不記票。
- [ ] 排行：票數多的在前；同票數時平均信心高的在前；再相同時先出現的在前。每一列提供：顯示用數值（含單位）、票數、占全部票數的百分比、平均信心。
- [ ] 至少 8 個單元測試，包括：低信心也記票、未讀到不進排行、儀表間距（1000、1、25 三種全刻度）、七段文字分組、同票數排序、A／B 候選只記 A、清空重來。
- [ ] Typecheck passes
- [ ] Tests pass

### US-004：相機串流與「即時辨識」畫面框架
**Description:** As a 使用者, I want 一個開啟相機、連續辨識的畫面, so that 我不必一張張拍照。

**Acceptance Criteria:**
- [ ] 用 `AVCaptureVideoDataOutput` 取得畫面，不影響既有的拍照流程（`CameraService` 拍照照舊）。
- [ ] 一次只處理一張：上一張辨識完，才取最新的一張畫面，中間的畫面直接丟掉（不排隊）。畫面先轉成直立的 `CGImage` 再交給辨識。
- [ ] 畫面內容：
  - 上方是相機預覽。
  - 「參與辨識的模型」區塊，持續顯示（見 US-005、US-006 的內容）。
  - 已辨識張數、未讀到張數、最近一張的辨識時間（秒）。
  - 即時更新的排行（前 5 名），每列顯示數值、票數、百分比、平均信心。
  - 「停止」按鈕。按下後相機關閉，顯示完整排行，使用者點一列即選定該值；選定後顯示「已選擇：<數值>（<票數> 票）」，並可「重新開始」（清空投票）。
- [ ] App 進入背景或離開畫面時停止相機與辨識（沿用既有的 `ForegroundGPUWork` 做法，避免背景使用 GPU）。
- [ ] 模擬器沒有相機：此時用「測試畫面來源」，每 0.3 秒輪流送出一張內建測試圖片（例如 `SimulationImages` 的一張指針錶與一張七段照片），讓模擬器也能驗證整個流程。實機一律用真相機。
- [ ] 相機權限被拒時顯示說明文字與「前往設定」按鈕。
- [ ] Typecheck passes
- [ ] Verify in simulator (screenshot via the `/tmp` UI-test driver pattern in progress.txt)

### US-005：儀表的即時辨識
**Description:** As a 使用者, I want 用相機即時讀指針錶, so that 多張畫面投票出最可能的讀值。

**Acceptance Criteria:**
- [ ] 首頁儀表區塊在「拍照」「從相簿選取」之外，新增「即時辨識」按鈕。
- [ ] 進入前選擇做法：只提供 Core ML 做法（gaugelens、mv2npp、互相檢查）。語言模型做法（直接讀值）太慢，不提供即時模式。
- [ ] 每張畫面用所選做法的 `GaugeReadingMethod.read`，結果交給 US-003 的投票計數器。
- [ ] 「參與辨識的模型」顯示每個用到的模型的名稱、架構與參數量，例如：
  - `gaugelens（ResNet-18 熱圖）— 約 X M 參數`
  - `mv2npp-gauge-pose（YOLO11s-pose）— 約 Y M 參數`
  - `Apple Vision 文字辨識（讀刻度數字）— 參數未公開`
  - 「互相檢查」時列出前兩個模型。
- [ ] 參數量要用實際數出來的數字：數 Core ML 模型檔裡的權重數量（例如解析 `model.mil` 的權重常數，或從轉檔前的 ONNX 計算），方法與數字寫進 progress.txt 與 README，App 裡用常數顯示。
- [ ] 模擬器截圖：用測試畫面來源跑 mv2npp，排行至少出現 1 列，模型區塊顯示正確。
- [ ] Typecheck passes
- [ ] Verify in simulator (screenshot via the `/tmp` UI-test driver pattern in progress.txt)

### US-006：七段顯示器的即時辨識
**Description:** As a 使用者, I want 用相機即時讀七段顯示器, so that 多張畫面投票出最可能的數值。

**Acceptance Criteria:**
- [ ] 首頁七段顯示器區塊新增「即時辨識」按鈕。
- [ ] 每張畫面用 `SevenSegmentReader.read`，主行的文字交給投票計數器。
- [ ] 「參與辨識的模型」顯示：`七段顯示器偵測（自訓練，CenterNet 式）— 2,580,440 參數`（若 US-002 換了模型，參數量不變，但要註明是微調後的版本）。
- [ ] 模擬器截圖：用測試畫面來源（一張七段照片），排行第一名是該照片的讀值。
- [ ] Typecheck passes
- [ ] Verify in simulator (screenshot via the `/tmp` UI-test driver pattern in progress.txt)

### US-007：AnalogGaugeReader 的文件與回歸檢查
**Description:** As a 開發者, I want README 記錄微調與即時辨識, so that 之後的人知道怎麼重做與目前的效果。

**Acceptance Criteria:**
- [ ] README 第 1 節（七段模型）加上：`lcd_thin` 樣式、微調指令與種子、微調時間、US-002 的前後評估表（含 4 張照片的結果，說明只用來驗證）、是否替換了模型。
- [ ] README 新增「即時辨識」一節：流程、投票與分組規則、模型與參數量表、模擬器的測試畫面來源。
- [ ] 既有套件測試全部通過；App 編譯成功。
- [ ] 不把 `reference/` 的照片或其衍生圖加進 repo（`git status` 確認）。
- [ ] Typecheck passes
- [ ] Tests pass

### US-008：Gaugelens 移植分支與七段辨識核心
**Description:** As a 封閉環境的開發者, I want Gaugelens 也有七段辨識的核心程式與模型, so that 不必連網就能讀七段顯示器。

**Acceptance Criteria:**
- [ ] 在 `../AnalogGaugeReader_Gaugelens` 從 `feat/mv2npp-pivot-scale` 開出 `ralph/offline-port`。不修改、不刪除 Gaugelens 根目錄既有的 `prd.json`、`progress.txt`、`CLAUDE.md`、`scripts/ralph/`。
- [ ] 把 AnalogGaugeReader `GaugeCore` 的七段相關檔案（`SevenSegmentDetector`、`SevenSegmentDecoder`、`SevenSegmentReader` 及其依賴）與 US-003 的投票計數器移植到 Gaugelens 的 `GaugeCore`。Gaugelens 已有的同名或功能重疊的檔案（例如 `UprightImage`）保留 Gaugelens 版本，必要時只補上缺少的部分。
- [ ] 七段模型（US-002 之後的版本）放進 Gaugelens repo，例如 `SevenSegmentModels/SevenSegmentDetector.mlpackage`，並 commit（自訓練，5 MB 左右）。加進 App target 的 Resources。
- [ ] 移植對應的單元測試（解碼器、讀取器、投票計數器），在 Gaugelens 跑通過。量測類測試（需要 `reference/` 或任務照片的）可以不移植，或改成照片不存在時跳過。
- [ ] `Package.swift` 仍然沒有任何外部依賴；Xcode 專案沒有 `XCRemoteSwiftPackageReference`。
- [ ] Typecheck passes（Gaugelens 的 typecheck 指令見其 progress.txt）
- [ ] Tests pass（Gaugelens 套件測試）

### US-009：Gaugelens 的七段顯示器畫面與模型資訊
**Description:** As a 使用者, I want 在 Gaugelens App 裡拍照或選照片讀七段顯示器, so that 兩個 App 的功能一致。

**Acceptance Criteria:**
- [ ] Gaugelens 首頁新增「七段顯示器」區塊：拍照、從相簿選取。
- [ ] 結果畫面與 AnalogGaugeReader 相同：大字讀值、照片上的字元框與類別、信心低的提示、模型資訊（名稱、技術說明、記憶體、硬碟大小）。
- [ ] 不移植 MCP、今日任務模擬、語言模型相關的程式與資源。
- [ ] 模擬器截圖確認畫面正確（用 AnalogGaugeReader `SimulationImages` 的一張七段照片匯入模擬器相簿；照片本身不加進 Gaugelens repo）。
- [ ] Typecheck passes
- [ ] Verify in simulator (screenshot via the `/tmp` UI-test driver pattern in Gaugelens progress.txt)

### US-010：Gaugelens 的即時辨識模式
**Description:** As a 使用者, I want Gaugelens 也能即時辨識儀表與七段顯示器, so that 封閉環境也能用這個功能。

**Acceptance Criteria:**
- [ ] 移植 US-004～US-006 的即時辨識：儀表（gaugelens、mv2npp、互相檢查）與七段顯示器，投票規則、排行、停止與選值、模型與參數量顯示都相同。
- [ ] Gaugelens 的儀表做法若有額外的辨識過程標示，即時模式不必顯示，但讀值與 A／B 候選的處理要依 US-003 的規則。
- [ ] 模擬器的測試畫面來源使用 Gaugelens repo 內已有的測試圖片（例如 `TestImages/setpoint-hands/` 的一張），與一張程式產生或已 commit 的七段測試圖；不加入授權不明的照片。
- [ ] 模擬器截圖：儀表與七段各一張，排行至少出現 1 列。
- [ ] Typecheck passes
- [ ] Verify in simulator (screenshot via the `/tmp` UI-test driver pattern in Gaugelens progress.txt)

### US-011：Gaugelens 的七段訓練腳本、離線說明與乾淨 clone 驗證
**Description:** As a 封閉環境的開發者, I want 一份從 clone 到編譯都不需連網的 repo, so that 我在那台電腦上能繼續開發。

**Acceptance Criteria:**
- [ ] 把 `scripts/sevenseg/`（`generate.py`、`preview.py`、`model.py`、`train.py`、`export_coreml.py`、`requirements.txt`、`setup.sh`、`README.md`）複製到 Gaugelens 的 `scripts/sevenseg/`。`.venv`、`__pycache__`、`TrainingData/` 加進 Gaugelens 的 `.gitignore`。不放訓練資料與 `.pt` 權重。
- [ ] Gaugelens README 新增：
  - 「離線開發」一節：repo 已包含哪些模型（路徑、大小、授權）、不需要任何下載；重新訓練七段模型需要 Python 3.12 與 `requirements.txt` 的套件（封閉環境要自行準備），訓練資料由 `generate.py` 重新產生。
  - 七段顯示器與即時辨識的說明（可精簡自 AnalogGaugeReader README）。
  - 三個模型的授權：gaugelens（Apache 2.0）、mv2npp-gauge-pose（模型頁面 MIT，模型檔標示 AGPL-3.0）、七段模型（本專案自訓練）。
- [ ] 乾淨 clone 驗證：`git clone` Gaugelens 本機 repo 的 `ralph/offline-port` 到 `/tmp` 下的新資料夾，在該 clone 裡 App 編譯成功、套件測試通過，且 repo 內沒有任何下載腳本被編譯步驟呼叫。結果寫進 progress.txt。
- [ ] 檢查 repo 內最大的檔案 < 50 MB（GitHub 對超過 50 MB 會警告、100 MB 拒收），列出三個模型檔的大小。
- [ ] Typecheck passes
- [ ] Tests pass

### US-012：合併到 Gaugelens main 並推上 GitHub
**Description:** As a 封閉環境的開發者, I want GitHub 上 Gaugelens 的 main 就有全部內容, so that 那台電腦 clone 預設分支即可。

**Acceptance Criteria:**
- [ ] 在 Gaugelens：`main` 合併 `feat/mv2npp-pivot-scale` 與 `ralph/offline-port`（不 rebase、不 force push）。合併後在 `main` 上再跑一次 App 編譯與套件測試。
- [ ] `git -C ../AnalogGaugeReader_Gaugelens push origin main`。推送失敗（權限或網路）時不重試其他方式，把錯誤訊息寫進 progress.txt 與這個 story 的 `notes`，並讓 `passes` 維持 false。
- [ ] 推送後用 `git ls-remote origin main` 確認遠端的 commit 等於本機 `main`。
- [ ] 不推送 AnalogGaugeReader（這次不要求）。
- [ ] Typecheck passes
- [ ] Tests pass

## 4. Functional Requirements

- FR-1：`generate.py` 的新樣式 `lcd_thin` 可用參數調整比例；比例 0 時舊樣式的輸出與修改前完全相同。
- FR-2：微調只從我們自己訓練的 `best.pt` 開始；4 張 `digital_seven_segment` 照片不得出現在任何訓練資料中。
- FR-3：只有在 US-002 的三項門檻都達成時，才替換 App 裡的七段模型。
- FR-4：即時辨識每張畫面的結果都記一票（信心低也算）；沒讀到值的畫面只計數，不進排行。
- FR-5：儀表依「單位 + 依全刻度決定間距的四捨五入值」分組；七段依主行文字完全相同分組。
- FR-6：排行依票數、平均信心、出現先後排序；使用者按「停止」後點選一列即選定。
- FR-7：即時辨識畫面持續顯示參與的模型名稱、架構與參數量；參數量是從模型檔數出來的實際數字。
- FR-8：相機一次只處理一張畫面，處理中的新畫面直接丟棄；App 進入背景即停止。
- FR-9：Gaugelens 不依賴任何外部套件，repo 內含 gaugelens、mv2npp-gauge-pose、七段模型三個 Core ML 模型。
- FR-10：Gaugelens 不包含 MCP、今日任務模擬與三個語言模型。
- FR-11：Gaugelens 的 `main` 合併所有變更後推上 GitHub。

## 5. Non-Goals

- 不修改 `SevenSegmentReader` 的搜尋流程，也不重新設計模型架構（參數量不變）。
- 不用 `reference/` 的照片訓練，也不把它們或衍生圖放進任何 repo。
- 即時辨識不提供語言模型做法；不錄影、不儲存相機畫面。
- 不把 Qwen3-VL 2B、Qwen3.5 0.8B、SmolVLM2 500M、MCP、今日任務模擬移植到 Gaugelens。
- 不推送 AnalogGaugeReader；不刪除 Gaugelens 裡既有的 Ralph 檔案。
- 不在 Gaugelens repo 放 PyTorch 權重或訓練資料。

## 6. Design Considerations

- 即時辨識畫面：上半是相機預覽，下半依序是「參與辨識的模型」、統計列（已辨識／未讀到／最近一張秒數）、排行。停止後預覽換成完整排行。
- 排行每列：大字數值、票數與百分比（例如「12 票（40%）」）、平均信心（高／中／低，沿用既有的信心文字）。
- 文字直接寫繁體中文，沿用既有 `MethodSelection`、`ComparisonView` 的風格。
- Gaugelens 首頁加上七段顯示器區塊，版面與 AnalogGaugeReader 一致。

## 7. Technical Considerations

- **時間**：微調含產生資料約 30–40 分鐘，上限 60 分鐘；用 `--max-minutes` 分段，避免單次 Ralph 迭代逾時。產生資料約每 2 萬張 4 分鐘。
- **資料安全**：`TrainingData/sevenseg/run/*.pt` 是我們自己產生的，可以載入；不要載入任何下載的 `.pt`。Python 一律用 `scripts/sevenseg/.venv`。
- **相機效能**：mv2npp 只用 CPU，每張約 0.3–0.5 秒；互相檢查更慢。採「處理完才取下一張」，不設固定幀率。
- **Core ML 與 GPU**：沿用 `ForegroundGPUWork`，背景時不可使用 GPU（之前因此閃退過）。`GaugePose` 不可改用 GPU。
- **參數量**：七段模型 2,580,440（README 已記錄）。gaugelens 與 mv2npp 要實際數，不要照網路上的數字填。
- **Gaugelens 的差異**：Gaugelens 的指針流程比 AnalogGaugeReader 更完整（上下限箭頭、設定指針、A／B 候選、辨識過程標示），移植時不要用 AnalogGaugeReader 的指針程式覆蓋 Gaugelens 的版本。
- **跨 repo**：US-008～US-012 的程式變更 commit 在 Gaugelens 的 `ralph/offline-port`；AnalogGaugeReader 只 commit `prd.json`、`progress.txt`。Gaugelens 的 typecheck、測試、模擬器截圖做法寫在 Gaugelens 的 `progress.txt`。
- **授權**：Gaugelens 是公開 repo。gaugelens（Apache 2.0）與 mv2npp（AGPL-3.0 標示）的授權檔已在 `NeedleModels/`；README 要寫清楚。
- **既有模式**：量測一律用 Release；兩個 xcodebuild 測試不能同時跑；新模型資料夾要更新 pbxproj 與「Check Model Files」build phase（AnalogGaugeReader）。

## 8. Success Metrics

- 4 張 Mitutoyo 照片完全正確的張數 > 0（目標 ≥ 3），且舊的評估不變差。
- 即時辨識：用同一個錶拍 10 秒，排行第一名是正確讀值（實機由使用者驗證；模擬器以測試畫面來源驗證）。
- 封閉環境的電腦 clone Gaugelens `main` 後，不連網即可編譯與測試。

## 9. Open Questions

- 微調後若 4 張照片仍是 0 張完全正確，要不要請使用者多拍不同數值的照片，再做一輪（那時可以把部分新照片拿來訓練）？
- 即時辨識選定的值之後要做什麼（例如帶回結果畫面、複製、填進任務單）？目前只顯示「已選擇」。
- 上一輪留下的問題：Gaugelens 版本才有的「刻度數字繞軸心要在 3° 內」檢查，要不要也補回 AnalogGaugeReader？
