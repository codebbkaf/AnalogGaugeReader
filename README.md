# AnalogGaugeReader（指針式儀表讀取 App）

iPhone App（iOS 26.6），全部在裝置上執行：

- **指針式儀表**：Vision 找刻度數字 + Core ML 指針模型（gaugelens / mv2npp），必要時問內建視覺語言模型；也可用相機即時辨識、投票選值（第 6 節）。
- **七段顯示器**：自己訓練的 Core ML 偵測模型（本文件第 1 節）。
- **表格與圖表**：Vision（`RecognizeDocumentsRequest` + `RecognizeTextRequest`）。
- **App 內 MCP server**：把上面的辨識功能和「今日任務單」包成 MCP 工具（第 2 節）。
- **今日任務模擬**：內建語言模型（Qwen3-VL 2B、Qwen3.5 0.8B，MLX）只透過 MCP 工具完成一份任務單，畫面即時顯示填寫過程，結束後打分（第 3、4 節）。

程式碼結構：App 在 `AnalogGaugeReader/`，邏輯都在 Swift 套件 `Packages/GaugeKit`
（`GaugeCore` 純邏輯與 Core ML/Vision、`GaugeMCP` MCP server 與代理流程、`GaugeMLX` MLX 模型）。
模型權重在 git 忽略的 `ModelAssets/`，用 `scripts/download_model.sh` 下載；七段模型例外，已提交在 repo 裡。

---

## 1. 七段顯示器偵測模型（自訓練）

詳細說明、重新訓練與轉換指令：[`scripts/sevenseg/README.md`](scripts/sevenseg/README.md)。

**技術**

- 單階段、無錨框（anchor-free）、CenterNet 式偵測器：類 ResNet 骨幹（stride 2–32）+ 小型 FPN 上採樣到 stride 4，
  兩個輸出頭：12 類中心熱圖（`0`–`9`、`.`、`-`）與框（offset x/y、寬、高）。
- 2,580,440 個參數；Core ML float16 ML program，5.2 MB（App 內編譯後 `SevenSegmentDetector.mlmodelc` 5.0 MB）；
  輸入 320×320 RGB，letterbox 補灰 114；3×3 峰值篩選做在模型裡。
- App 端（`SevenSegmentReader`，`GaugeCore`）：整張圖 + 分塊搜尋 → 合併重複 → 依高度與對齊分群 → 對最可能的顯示區做放大再讀
  → `SevenSegmentDecoder` 依位置組成數值（小數點只接在數字後面，負號只能在開頭）。
- 記憶體約 0.1 GB（Release 量到行程峰值增加 43 MB）。

**訓練**

- 資料全部是合成的：`scripts/sevenseg/generate.py` 用多邊形畫七段字（不用字型），隨機 LCD/LED 顏色、殘影段、傾斜、透視、
  模糊、雜訊、反光、JPEG 壓縮等。訓練 20,000 張（seed 1）、驗證 2,000 張（seed 2）。
- PyTorch 2.7，AdamW lr 2e-3（cosine）、batch 64、36 epochs、seed 7；focal loss + L1。Apple M3 Max（MPS）訓練 60.7 分鐘。
- 用 coremltools 9 轉成 Core ML，50 張驗證圖上 PyTorch 與 Core ML 偵測結果相同。

**驗證結果**

| 資料 | 結果 |
| --- | --- |
| 合成驗證集 2,000 張，字元正確率（PyTorch / Core ML） | 98.47% / 98.46% |
| 合成驗證集，小數點召回 / 負號召回（Core ML） | 97.49% / 99.56% |
| 合成驗證集，整張顯示器完全正確（App 的讀取流程，單行顯示器） | 92.92%（1601/1723） |
| 任務照片 14 張真實七段顯示器，主要那一行完全正確 | 78.6%（11/14） |
| 每張照片時間（Release，M3 Max，含 JPEG 解碼） | 平均 0.066 s，最長 0.097 s |

注意：讀取流程的規則是看著這 14 張真實照片調的（repo 裡沒有其他真實七段照片），所以 78.6% 對新照片偏樂觀。
讀錯的三張：sevenseg-07（沒亮的灰色段被讀成 8）、sevenseg-08（「MINUS」是印刷字不是七段的負號）、
sevenseg-10（VFD 一行兩個數字，不在訓練資料的樣式內）。

**授權**

- 模型架構、訓練程式碼和權重都是本專案自己寫、自己訓練的：沒有用 Ultralytics（AGPL）程式碼，也沒有用任何預訓練權重，
  訓練資料是本專案程式產生的合成圖。所以程式碼和權重的權利屬於本專案。
- repo 目前**沒有 LICENSE 檔**：對外要用什麼授權發布，由專案擁有者決定。
- 訓練用的 Python 套件（PyTorch BSD、coremltools BSD、NumPy BSD、OpenCV Apache 2.0、Pillow MIT-CMU）只在開發時使用，不會打包進 App。
- 其他內建模型各有自己的授權：Qwen3-VL-2B-Instruct 與 Qwen3.5-0.8B 是 Apache 2.0（見 `ModelAssets/*/README.md`）。

---

## 2. MCP 工具

`GaugeMCPServer`（`GaugeKit/Sources/GaugeMCP`）用官方 MCP Swift SDK（`modelcontextprotocol/swift-sdk` 1.0.0），
透過 App 內的 `InMemoryTransport` 連線，**不開網路埠**。每個工具都有中英文說明與 JSON Schema。
結果是 JSON 文字（同時放在 `structuredContent`）；工具失敗回傳 `isError: true` 與中英文說明，只有不存在的工具名稱會丟 JSON-RPC 錯誤。

`image_id` 是任務照片的代號（例如 `gauge-05`、`sevenseg-06`、`chart-09`），或使用者照片 `user-N`。

| 工具 | 參數 | 回傳 |
| --- | --- | --- |
| `list_recognition_methods` | 無 | 每個辨識做法的名稱、技術、記憶體、模型大小、對應的工具 |
| `read_analog_gauge` | `image_id`（必填）、`method`：`gaugelens_mv2npp`（預設：先 gaugelens，讀不到再 mv2npp）\| `gaugelens` \| `mv2npp` | `status`（`reading` / `no_reading` / `unclear`）、讀值、單位、信心、用了哪個做法、說明 |
| `read_seven_segment` | `image_id`（必填） | `text`（照顯示的樣子）、`value`、`lines`、`confidence` |
| `read_chart_or_table` | `image_id`（必填） | `table`、`pairs`（項目 → 數值與原始文字）、`texts`（原始文字與像素框） |
| `compare_value` | `value`（number）、`operator`（`>` `>=` `<` `<=` `==`）、`threshold`（number），都必填 | `yes` / `no` |
| `get_today_tasks` | 無 | 今日任務單：`task_id`、`image_id`、`question`、`answer_type`（`number` / `yes_no` / `text`）、`unit`；**不含答案**；送出前每次回傳同一份 |
| `fill_task_answer` | `task_id`、`answer`（字串），都必填 | 存下的答案（已正規化，例如 `20.50` → `20.5`）、已填 / 未填數量、未填的任務；格式錯誤回傳說明 |
| `submit_task_list` | 無 | `submitted`、`filled`、`unfilled`、`unfilled_task_ids`；送出後不能再改 |

---

### 防呆（MCP server 端）

- 任務照片只能用對應種類的辨識工具；用錯會回錯誤，並說明該用哪個工具。
- 一題的照片還沒被辨識工具讀過，就不能填答（`requiresReadingBeforeFill`，預設開啟）。
- 還有沒讀也沒填的題目時，第一次 `submit_task_list` 會被擋下並列出待讀照片；第二次就放行。

### Log 與 token

執行今日任務模擬時，Xcode console 會印出每一步，以 `[今日任務]` 開頭：送給模型的新訊息、第 1 步完整的 rendered prompt
（含工具定義）、模型原始輸出、每步的 token 數與速度、MCP 呼叫與結果、評分。
在 scheme 的環境變數加上 `AGENT_LOG_FULL_PROMPT=1`，每一步都會印完整 prompt。畫面上也會顯示累計 token。
Mac 上用 `TEST_RUNNER_GAUGE_AGENT_CONSOLE=1` 跑 `completesATaskListWithTheRealModel`，可以看到同樣的 log。

詳細說明（MCP 介紹、工具清單、怎麼寫、應用）見 GitHub Pages：[`docs/index.md`](docs/index.md)。

---

## 3. 今日任務模擬的流程

```
使用者按「用 Qwen3-VL 2B / Qwen3.5 0.8B 完成今日任務」
  │
  ├─ App：模擬 API（TaskListService，隨機 0.3–1.0 s 延遲）產生 4–6 題的任務單
  │        App 先自己呼叫 get_today_tasks → 畫面顯示空白表單（縮圖、題目、空答案欄）
  │
  ├─ 載入語言模型（MLX，App 內）
  │
  └─ TaskAgent 迴圈（最多 40 步；一步 = 模型生成一次）
       │
       ├─ 模型 ← 系統提示 + 對話紀錄 + 工具清單（chat template 的 tools）
       ├─ 模型輸出 <tool_call> … </tool_call>
       │     └─ 解析（JSON 或 XML 格式）→ 驗證參數 JSON → MCP client.callTool
       │           get_today_tasks → read_* 辨識工具 → （compare_value）→ fill_task_answer
       │     └─ 工具結果加回對話；畫面「MCP 呼叫紀錄」即時新增一列，填答即時出現在表單
       ├─ 錯誤處理：壞掉的 JSON / 不存在的工具 / 只回文字 → 回覆中英文錯誤訊息讓模型重試；
       │           同一題連續失敗 3 次 → 跳過該題，並告訴模型下一題或該送出了
       └─ submit_task_list 成功 → 結束（或到達 40 步、取消、模型失敗）
  │
  └─ 打分（伺服器端的答案，模型看不到）：每題 ✓/✗ 與正確答案、正確 n/總數、總時間、步數、MCP 呼叫次數
     釋放語言模型、關閉 MCP 連線、卸載 Core ML 模型
```

評分規則（`TaskScorer`）：數字題容許誤差為滿刻度的 3%（七段顯示器要完全相同），yes/no 與文字題忽略大小寫與空白。

---

## 4. 量測：兩個內建模型完成任務的能力

**條件**：2026-12-27，MacBook Pro Apple M3 Max，**Release**（`-configuration Release ENABLE_TESTABILITY=YES`），
每個模型 5 份任務單（種子 1–5，兩個模型拿到相同的 5 份），真的 MCP server 和真的 Core ML / Vision 辨識工具，
temperature 0、每步最多 384 tokens、思考關閉。時間包含辨識工具的時間；種子 1 也包含第一次載入模型。

重現：

```sh
cd Packages/GaugeKit
TEST_RUNNER_GAUGE_AGENT_MEASURE=all TEST_RUNNER_GAUGE_AGENT_MEASURE_REPORT=/tmp/agent-measure.txt \
xcodebuild test -scheme GaugeKit-Package -destination 'platform=macOS' -skipMacroValidation \
  -configuration Release ENABLE_TESTABILITY=YES -derivedDataPath /tmp/gk-Release \
  '-only-testing:GaugeMLXTests/VisionModelIntegrationTests/measuresTaskAgents()'
```

（`TEST_RUNNER_GAUGE_AGENT_MEASURE` 也可以是單一模型資料夾名稱，`TEST_RUNNER_GAUGE_AGENT_SEEDS=1,2,3` 改種子。報告檔每份任務單一行 `RUN …` 加上每一步的紀錄。）

### 總表

| | Qwen3-VL 2B | Qwen3.5 0.8B |
| --- | --- | --- |
| 送出率 | 3/5（60%） | 5/5（100%） |
| 答案正確率 | 10/24（41.7%） | 4/24（16.7%） |
| 平均步數 | 27.6 | 7.2 |
| 平均時間 | 57.9 s | 4.5 s |
| 工具呼叫 JSON 壞掉的次數 | 0 | 0 |
| 最常見的錯誤 | 讀不到的指針錶反覆重讀（`no_reading` 14 次），題目被跳過後還繼續處理（19 次） | 沒呼叫辨識工具就直接填答案（18/20 題錯答） |

### 每份任務單

| 模型 | 種子 | 結果 | 正確 | 步數 | 時間 |
| --- | --- | --- | --- | --- | --- |
| Qwen3-VL 2B | 1 | 送出 | 3/5 | 19 | 45.1 s |
| Qwen3-VL 2B | 2 | 送出 | 2/5 | 25 | 48.7 s |
| Qwen3-VL 2B | 3 | 送出 | 2/4 | 14 | 22.1 s |
| Qwen3-VL 2B | 4 | 40 步上限 | 3/5 | 40 | 94.4 s |
| Qwen3-VL 2B | 5 | 40 步上限 | 0/5 | 40 | 79.0 s |
| Qwen3.5 0.8B | 1 | 送出 | 1/5 | 7 | 4.6 s |
| Qwen3.5 0.8B | 2 | 送出 | 1/5 | 8 | 5.1 s |
| Qwen3.5 0.8B | 3 | 送出 | 1/4 | 6 | 3.5 s |
| Qwen3.5 0.8B | 4 | 送出 | 1/5 | 8 | 5.0 s |
| Qwen3.5 0.8B | 5 | 送出 | 0/5 | 7 | 4.3 s |

### 錯誤類型（5 份合計）

| 錯誤類型 | Qwen3-VL 2B | Qwen3.5 0.8B |
| --- | --- | --- |
| 辨識工具讀不到（`read_analog_gauge` 回 `no_reading`） | 14 | 0 |
| 題目已跳過還繼續呼叫工具處理它 | 19 | 0 |
| 題目因連續失敗 3 次被跳過 | 4 | 0 |
| `fill_task_answer` 格式錯誤（例如數字題填 `yes`、yes/no 題填數字） | 2 | 4 |
| 只回文字、沒有呼叫工具 | 2 | 0 |
| 壞掉的工具呼叫標記或參數 JSON | 0 | 0 |
| 錯答：沒有填 | 8 | 2 |
| 錯答：沒呼叫該照片的辨識工具就填 | 0 | 18 |
| 錯答：有呼叫辨識工具，但填錯 | 6 | 0 |

### 觀察

- **工具呼叫的格式兩個模型都沒問題**：10 份任務單、共 174 次模型輸出裡沒有一次 JSON 壞掉（Qwen3-VL 用 `<tool_call>{json}`，Qwen3.5 用 XML `<function=…>`，兩種都解析）。
- **Qwen3.5 0.8B 很快但幾乎不用辨識工具**：每份都是呼叫 `get_today_tasks` 後直接編答案（常見 `yes`、`20.5`）再送出，
  答對的 4 題全是正確答案剛好為 `yes` 的 yes/no 題；也會把 `yes` 填到數字題、把數字填到 yes/no 題（格式錯誤 4 次，被 `fill_task_answer` 擋下）。
- **Qwen3-VL 2B 會照流程讀照片**，七段與表格題通常答對；失敗主要來自：
  - 指針錶辨識工具在很多任務照片上讀不到（13 張指針照片只有 5 張有讀值，US-008 已記錄），模型就重複呼叫同一個工具。
    種子 5 的模型在 gauge-12 讀不到、題目被跳過後，仍交替重讀 sevenseg-06 和 gauge-12 直到 40 步，一題都沒填。
  - 種子 4 五題都填了，但沒有呼叫 `submit_task_list`，只回「今日任務單已全部完成」然後重讀圖表直到 40 步（答案仍被計分 3/5）。
  - 有讀到正確數值卻填錯：例如種子 4 的 task-1（sevenseg-12 讀到 `40`，是否大於 66）模型先拿 task-2 的 `26.2 > 54` 去比較，再把 `yes` 填到 task-1；表格題 chart-09 問「E 線」卻填了「A 線」的 412。

## 5. 指針錶：mv2npp 的軸心與刻度點

mv2npp（`GaugePose`，YOLO11s-pose）每次輸出 7 個點：軸心、指針尖端、刻度最小、刻度最大、25%、50%、75%。
模型檔沒有改（仍是下載的原始權重），改的是 App 怎麼用這 7 個點（`Packages/GaugeKit/Sources/GaugeCore`）：

1. **軸心當圓心**（`PrintedScaleReader.readDial`）：mv2npp 找到的軸心在照片內、且離錶盤中心不到一個半徑時，
   就用它當圓心，不看信心高低；刻度數字的角度改成繞這個軸心重新量（`CircularScale.seen(from:)`）。
   刻度只占上方一小段弧的錶（例如微差壓錶），用數字排成的圓推出來的圓心會偏很多，改用軸心後才讀得準。
2. **數字不夠時用刻度點建刻度**（`ScalePointScale`）：Vision 讀到的數字排不成刻度（少於 4 個）時，
   用模型的 5 個刻度點（每個點信心 ≥ 0.5）當 0%、25%、50%、75%、100% 的位置，再用讀到的數字決定數值：
   - 數字要落在刻度點的半徑附近，先兩兩配對找出最多數字同意的刻度，再用最小平方法重算，每個數字的誤差都要在全程的 4% 內。
   - 兩端接近整數（例如 0、1）就取整數；只讀到 2 個數字時，兩端都必須是整數才採用，避免拼出 −886～1871 這種刻度。
   - 刻度點必須順時針排列；不符合就不採用，回到「找不到錶盤」。
3. **從軸心找細指針線**（`NeedleDetector.outerNeedle`，在 `GaugeReadingPipeline` 裡）：只在刻度範圍內、
   兩端各多 2.2 格（不超過刻度沒涵蓋的角度的一半）搜尋從軸心向外的細線，用線的外端相對軸心的角度算讀數。
   跟模型角度相差 12° 以內時信心取兩者較高；找到的線明顯比模型角度上的更清楚時改用這條線。
   這是為了紅色細指針：模型估的尖端常偏幾度。

gaugelens 不輸出軸心和刻度點，所以這三項只對 mv2npp 有效，gaugelens 的結果不變。

在 13 張任務指針錶照片上（mv2npp）：在誤差範圍內讀對的從 1 張變成 7 張；gauge-05、gauge-08 給出錯的讀值但標為低信心，gauge-06 仍讀錯。
讀到的值若停在刻度端點外，說明文字會寫「讀值取最近的端點」，並提醒「再讀一次也是同樣結果」，避免語言模型反覆重讀。
代理迴圈也會擋下與上一次成功呼叫完全相同的工具呼叫，直接回上次結果並提示填答（算一次失敗，連續 3 次跳過該題）。

---

## 6. 指針錶的即時辨識

首頁指針錶區塊的「即時辨識」先選做法，只提供 Core ML 做法（語言模型每張要好幾秒）：
gaugelens、mv2npp、gaugelens + mv2npp 互相檢查。相機畫面一張讀完才取下一張（不排隊），
每張用該做法的 `GaugeReadingMethod.read`，有讀值就記一票（`LiveGaugeVote` → `LiveVoteTally`，`GaugeCore`），
停止後依票數排行，點一列選定數值。模擬器沒有相機，改用 `gauge-01.jpg`、`gauge-02.jpg` 輪流當測試畫面。

- **互相檢查**（即時模式）：兩個模型各讀一次；單位相同且相差不到較大值的 2% 時算一致，取信心較高者的值、信心 +0.2；
  不一致時信心較高者投票（信心減半），另一個只當第二候選；只有一個讀到就用那一個。
- 讀值沒有帶刻度全程，所以排行把讀值取 3 位有效數字分組（例如 `20.4 bar`）。

### 參與辨識的模型與參數量

| 模型 | 架構 | 參數量 |
|---|---|---|
| gaugelens（`GaugelensPoints`） | ResNet-18 + 3 層反卷積熱圖 | 15,367,812（約 15.4 M） |
| mv2npp-gauge-pose（`GaugePose`） | YOLO11s-pose | 9,701,154（約 9.7 M） |
| Apple Vision 文字辨識（讀刻度數字） | 系統內建 | 參數未公開 |

數法：`python3 scripts/count_model_params.py ModelAssets/NeedleModels/*.mlmodelc`，加總編譯後 `model.mil` 裡
所有非純量的浮點常數（卷積權重與偏差；轉檔時 BatchNorm 已併進卷積），不算 YOLO 的 anchor/stride 表（42,000 個值）。
因為 BatchNorm 已併入，數字比 PyTorch 原始模型略少：同樣數法在七段模型得 2,577,560，PyTorch 數的是 2,580,440。
App 裡以常數顯示（`LiveGaugeMethod`）。

---

## 7. 已知限制

- **Qwen3.5 0.8B 容易填錯格式、也容易不讀照片就亂填**：正確率 16.7% 幾乎等於猜。只適合展示流程，不適合實際使用。
- **Qwen3-VL 2B 不一定會送出**（5 份裡 2 份到 40 步上限），遇到讀不到的照片會重複呼叫；每份任務單約 1 分鐘（Mac Release，iPhone 會更慢）。
- **指針錶辨識**：mv2npp 在 13 張任務指針錶照片讀對 7 張，其餘仍讀不到或讀錯（老舊錶盤、刻度看不清、指針在靜止位置），這限制了指針題的上限，與語言模型無關。第 4 節的量測是在第 5 節的修改之前做的。斜拍、反光讓 Vision 幾乎讀不到數字的照片仍讀不出來；直條式（edgewise）電表不支援。
- 七段讀取不認得印刷的「MINUS」字樣、VFD 一行兩個數字、沒亮的灰色殘影段可能被讀成 8；規則是看著 14 張任務照片調的。
- 圖表讀取（Vision）讀不到旋轉 90° 的座標軸文字；答案只在圖例或軸標題時讀不出來（9 張任務圖表中 6 張全部正確）。
- 量測只有每個模型 5 份任務單（24 題），數字的誤差很大；temperature 0，同一份任務單每次結果相同。
- 模擬器沒有 MLX GPU，模擬器裡的「今日任務模擬」用規則式的假模型（`ScriptedToolCallingModel`），只有實機才跑真的語言模型。

---

## 8. 照片出處

任務照片共 36 張，在 `AnalogGaugeReader/SimulationImages/`，每張的標題、作者、授權、來源網址都記在
[`catalog.json`](AnalogGaugeReader/SimulationImages/catalog.json)，App 的「今日任務模擬 → 照片出處」頁面也逐張列出（網址可點）。

- 34 張來自 **Wikimedia Commons**（13 張指針錶、14 張七段顯示器、7 張圖表），只用允許再散布的授權：
  CC BY-SA 4.0（19）、CC BY 2.0（4）、CC BY-SA 3.0（4）、公眾領域（3）、CC0（1）、CC BY-SA 2.5（1）、CC BY 4.0（1）、CC BY-SA 2.0（1）。
  依 CC BY / CC BY-SA 的要求，作者與授權以 `catalog.json` 與 App 內的出處頁為準。照片已縮小到長邊 ≤ 1600 px。
- 2 張（`chart-08` 長條圖、`chart-09` 表格）是本專案用 `scripts/simulation/make_synthetic_charts.py` 畫的合成圖，CC0。
- 答案是由開發代理從照片讀出來的，`verified: false`，尚未經人確認。
- 使用者自己的照片（`reference/`）沒有放進任務照片，也不在 repo 裡。
