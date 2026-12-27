---
layout: default
title: App 內建 MCP：讓 iPhone 上的語言模型自己完成今日任務
---

# App 內建 MCP：讓 iPhone 上的語言模型自己完成今日任務

AnalogGaugeReader 是一個在 iPhone 上離線執行的 App。它可以讀出指針式儀表、七段顯示器和 Excel 樣式的圖表與表格。
App 把這些辨識功能做成 **8 個 MCP 工具**。App 內建的語言模型（Qwen3-VL 2B、Qwen3.5 0.8B）只能透過這些工具，
自動完成一份隨機產生的「今日任務單」：讀照片、比較數值、填答、送出。

這一頁說明：

1. [MCP 是什麼](#1-mcp-是什麼)
2. [這個 App 為什麼要在手機裡放一個 MCP server](#2-為什麼在-app-裡放-mcp-server)
3. [架構](#3-架構)
4. [可以使用的 8 個 MCP 工具](#4-可以使用的-8-個-mcp-工具)
5. [MCP 工具是怎麼寫的](#5-mcp-工具是怎麼寫的)
6. [語言模型怎麼呼叫 MCP 工具](#6-語言模型怎麼呼叫-mcp-工具)
7. [防呆：讓小模型不能亂填](#7-防呆讓小模型不能亂填)
8. [看得到每一步：log 與 token](#8-看得到每一步log-與-token)
9. [實測結果與限制](#9-實測結果與限制)
10. [應用與延伸](#10-應用與延伸)
11. [新增一個工具的步驟](#11-新增一個工具的步驟)

---

## 1. MCP 是什麼

**MCP（Model Context Protocol）** 是一個開放協定，規定 AI 模型（或使用模型的程式）怎麼發現和呼叫外部工具。
它用 JSON-RPC 2.0 傳訊息，分成兩個角色：

| 角色 | 做什麼 | 在這個 App 裡 |
| --- | --- | --- |
| **MCP server** | 提供工具（tools）、資料（resources）、提示範本（prompts） | `GaugeMCPServer`：把辨識功能和任務單操作做成工具 |
| **MCP client** | 連上 server，列出工具、呼叫工具，把結果交給模型 | `TaskAgent` 用的 MCP `Client` |

這個 App 只用到 MCP 的「工具」部分，主要是兩個請求：

- `tools/list`：server 回傳每個工具的名稱、說明，以及參數的 JSON Schema。模型靠這些資訊知道有哪些工具可用、每個參數怎麼填。
- `tools/call`：client 送出工具名稱和參數，server 執行後回傳結果。結果是文字或結構化 JSON；失敗時 `isError: true`。

MCP 的好處是**工具和模型分開**：同一組工具可以給不同的模型或不同的 AI 程式用，不用為每個模型各寫一套串接。

## 2. 為什麼在 App 裡放 MCP server

一般的 MCP server 是電腦上的一支程式，或網路上的一個服務。這個 App 把 MCP server 直接放在 App 裡面：

- **完全離線**：server 和 client 透過 MCP Swift SDK 的 `InMemoryTransport` 在同一個程序內連線，**不開任何網路埠**。
  照片、辨識結果和答案都不會離開手機。
- **標準協定**：雖然在 App 內，用的仍是標準的 MCP 訊息（`initialize`、`tools/list`、`tools/call`）。
  以後要讓 Mac 上的其他 AI 呼叫這些工具，只要換一種 transport，工具本身不用改。
- **語言模型只負責「決定下一步」**：真正讀照片的是專門的辨識模型（Core ML、Apple Vision），比語言模型直接看圖更快、更準。
  語言模型只要照任務單決定呼叫哪個工具、怎麼填答。

## 3. 架構

```
┌────────────────────────── iPhone（全部離線） ──────────────────────────┐
│                                                                        │
│  今日任務模擬畫面（SwiftUI）                                           │
│    │ 按「用 Qwen3-VL 2B / Qwen3.5 0.8B 完成今日任務」                  │
│    ▼                                                                   │
│  TaskAgent（代理迴圈，GaugeMCP）                                       │
│    │  1. tools/list 取得工具 → 轉成模型的 tools 定義                   │
│    │  2. 把對話交給語言模型 ──► MLXToolCallingModel（MLX，Qwen）       │
│    │  3. 解析模型輸出的 <tool_call>                                    │
│    │  4. tools/call ──────────┐                                        │
│    ▼                          │ InMemoryTransport（JSON-RPC，不開埠）  │
│  MCP Client ◄─────────────────┘                                        │
│    │                                                                   │
│  GaugeMCPServer（8 個工具）                                            │
│    ├─ read_analog_gauge   → gaugelens / mv2npp（Core ML）+ Vision 讀刻度│
│    ├─ read_seven_segment  → 自訓練七段偵測模型（Core ML）              │
│    ├─ read_chart_or_table → Apple Vision 文件與文字辨識                │
│    ├─ compare_value       → 數值比較                                   │
│    └─ get_today_tasks / fill_task_answer / submit_task_list            │
│          └─ TaskListService（模擬的「今日任務 API」，每次隨機）        │
└────────────────────────────────────────────────────────────────────────┘
```

程式位置（`Packages/GaugeKit/Sources`）：

| 檔案 | 內容 |
| --- | --- |
| `GaugeMCP/GaugeMCPTools.swift` | 8 個工具的名稱、中英文說明、JSON Schema |
| `GaugeMCP/GaugeMCPServer.swift` | MCP server：處理 `tools/list`、`tools/call`，執行工具、回傳結果與錯誤 |
| `GaugeMCP/GaugeRecognizers.swift` | 工具背後的真辨識器（Core ML、Vision） |
| `GaugeMCP/TaskAgent.swift` | 代理迴圈：模型 ↔ MCP 工具 |
| `GaugeMCP/AgentConsoleLog.swift` | 把每一步印成可讀的 log |
| `GaugeMLX/MLXToolCallingModel.swift` | 讓 Qwen 模型輸出工具呼叫（MLX） |
| `GaugeCore/TaskListService.swift` | 模擬的今日任務 API |

## 4. 可以使用的 8 個 MCP 工具

`image_id` 是照片代號：任務照片是 `gauge-05`、`sevenseg-06`、`chart-09` 這種格式，使用者自己選的照片是 `user-1`、`user-2`。

### 辨識工具（4 個）

| 工具 | 參數 | 回傳 | 背後的技術 |
| --- | --- | --- | --- |
| `list_recognition_methods` | 無 | 每個辨識做法的名稱、技術、記憶體、模型大小，以及用哪個工具呼叫 | — |
| `read_analog_gauge` | `image_id`（必填）、`method`：`gaugelens_mv2npp`（預設）、`gaugelens` 或 `mv2npp` | `status`（`value` / `no_reading` / `unclear`）、讀值、單位、信心、說明 | 關鍵點模型找指針軸心與尖端（Core ML），Apple Vision 讀刻度數字 |
| `read_seven_segment` | `image_id`（必填） | `text`（照顯示的樣子，含小數點與負號）、`value`、`lines`、`confidence` | 自訓練的單階段偵測模型（Core ML，5 MB） |
| `read_chart_or_table` | `image_id`（必填） | `table`（表格儲存格）、`pairs`（項目 → 數值）、`texts`（原始文字與位置） | Apple Vision 文件辨識與文字辨識 |

### 輔助工具（1 個）

| 工具 | 參數 | 回傳 |
| --- | --- | --- |
| `compare_value` | `value`、`operator`（`>` `>=` `<` `<=` `==`）、`threshold`，都必填 | `yes` 或 `no` |

小模型的數學不可靠，「是否大於 60 psi」這類題目交給這個工具判斷。

### 任務單工具（3 個）

| 工具 | 參數 | 回傳 |
| --- | --- | --- |
| `get_today_tasks` | 無 | 今日任務單：`task_id`、`image_id`、`question`、`answer_type`（`number` / `yes_no` / `text`）、`unit`。**不含正確答案**；送出前每次回傳同一份 |
| `fill_task_answer` | `task_id`、`answer`，都必填 | 存下的答案（已正規化）、已填和未填的數量；格式錯誤時回傳說明 |
| `submit_task_list` | 無 | `submitted`、`filled`、`unfilled`、`unfilled_task_ids`；送出後不能再改 |

### 結果與錯誤的格式

- 成功：結果是 JSON 文字（模型讀這個），同一份資料也放在 MCP 的 `structuredContent`。
- 工具失敗（例如照片代號不存在、參數錯誤、辨識器出錯）：回傳 `isError: true` 和中英文說明，讓模型看得懂、能修正後重試。
- 只有「不存在的工具名稱」會變成 JSON-RPC 協定錯誤。

## 5. MCP 工具是怎麼寫的

用的是官方的 [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk)（`modelcontextprotocol/swift-sdk` 1.0.0，
版本鎖定在 `Package.swift`）。寫一個工具分三步。

### 步驟 1：定義工具（名稱、說明、參數的 JSON Schema）

說明寫中文加英文：小模型比較會照英文指示做，App 畫面上則顯示中文。

```swift
case .readSevenSegment:
    Tool(
        name: "read_seven_segment",
        description: "讀七段顯示器（數位電表、溫度計等 LED/LCD 數字）：回傳顯示的文字、數值與信心。"
            + " Reads a seven-segment display (LED/LCD digits): returns the displayed text, its numeric value and a confidence.",
        inputSchema: [
            "type": "object",
            "properties": ["image_id": imageID],
            "required": ["image_id"],
        ],
        title: "讀七段顯示器 / Read seven-segment display",
        annotations: [.readOnly])
```

`annotations` 告訴 client 這個工具的性質：`.readOnly` 只讀不改，`.idempotent` 呼叫多次結果相同。

### 步驟 2：在 server 註冊 `tools/list` 和 `tools/call` 的處理函式

```swift
let server = Server(name: "AnalogGaugeReader", version: "1.0.0", capabilities: [.tools])
await server.setHandler(for: ListTools.self) { _, _ in
    ListTools.Result(tools: GaugeMCPServer.tools)          // 8 個工具的定義
}
await server.setHandler(for: CallTool.self) { [self] params, _ in
    guard let tool = GaugeToolName(rawValue: params.name) else {
        throw MCPError.invalidParams("Unknown tool: \(params.name)")   // 只有這個是協定錯誤
    }
    return await call(tool, params.arguments ?? [:])         // 其他失敗都回 isError 結果
}
```

### 步驟 3：執行工具，回傳結果或錯誤

```swift
case .readSevenSegment:
    let id = try Self.imageID(arguments)                 // 驗證參數
    try await checkTool(.readSevenSegment, for: id)      // 防呆：照片種類要對（見第 7 節）
    let image = try await images.image(for: id)          // 照片代號 → 影像
    let reading = try await recognizers.readSevenSegment(image)   // Core ML 辨識
    return try Self.result(SevenSegmentResult(imageID: id, reading: reading))
```

任何 `throw` 都會被轉成 `CallTool.Result` 的錯誤，並附上中英文說明：

```swift
} catch {
    return .error(Self.message(for: error))   // isError: true，模型看得到原因
}
```

### 連線：App 內的 InMemoryTransport

```swift
let (clientTransport, serverTransport) = InMemoryTransport.makePair()
try await server.start(transport: serverTransport)
let client = Client(name: "AnalogGaugeReader-agent", version: "1.0.0")
try await client.connect(transport: clientTransport)
// 之後：try await client.listTools()、try await client.callTool(name:arguments:)
```

## 6. 語言模型怎麼呼叫 MCP 工具

`TaskAgent` 是「語言模型 ↔ MCP」之間的橋樑。每一步的流程：

1. **工具定義轉給模型**：`tools/list` 的結果轉成 OpenAI 風格的 function 定義
   （`{"type":"function","function":{"name","description","parameters"}}`），透過模型的 chat template 的 `tools` 放進 prompt。
2. **系統提示**說明流程：先 `get_today_tasks`，依照片代號呼叫對應的辨識工具，需要比較時用 `compare_value`，
   再 `fill_task_answer`，最後 `submit_task_list`。
3. **模型輸出工具呼叫**：兩個模型的格式不同，都由 mlx-swift-lm 內建的 Qwen 解析器處理：
   - Qwen3-VL 2B：`<tool_call>{"name": "read_seven_segment", "arguments": {"image_id": "sevenseg-06"}}</tool_call>`
   - Qwen3.5 0.8B：`<tool_call><function=read_seven_segment><parameter=image_id>sevenseg-06</parameter></function></tool_call>`
4. **執行**：檢查參數 JSON → MCP `tools/call` → 結果以 `tool` 訊息加回對話。
5. 重複，直到 `submit_task_list` 成功。上限是 40 步；同一題連續失敗 3 次就跳過。

設計重點：

- **只送文字給語言模型，不送照片**：照片由辨識工具處理。這樣省記憶體、速度也快，Qwen3.5 0.8B 只占約 0.4 GB。
- **正確答案只在 server 端**：模型拿不到答案，只能靠工具。
- **溫度 0、關閉思考模式**：同一份任務單每次結果相同，方便比較。

## 7. 防呆：讓小模型不能亂填

實測發現小模型常常不讀照片就直接填答案，或用錯工具（例如用讀七段的工具去讀圖表）。
這些規則寫在 MCP server 裡，**任何 client 都一樣受到約束**：

| 規則 | 被擋下時回傳的說明 |
| --- | --- |
| 照片種類和工具要相符（任務照片才檢查，使用者照片不限） | 「照片 chart-01 不能用 read_seven_segment，請改用 read_chart_or_table(image_id: "chart-01")」 |
| 還沒用辨識工具讀過照片，就不能填該題的答案 | 「還沒讀過 task-2 的照片，不能填答。請先呼叫 read_analog_gauge(image_id: "gauge-05")」 |
| 還有題目沒讀也沒填就送出：第一次會被擋下並列出該讀的照片；第二次送出就放行，避免卡死 | 「還有 4 題沒讀照片也沒填答，先不要送出……下一個 Next: read_analog_gauge(image_id: "gauge-07")」 |

錯誤訊息直接告訴模型下一步該呼叫哪個工具、填什麼參數，讓模型能照著修正。

## 8. 看得到每一步：log 與 token

執行今日任務模擬時，Xcode 的 console 會印出每一步，每一行都以 `[今日任務]` 開頭：

```
[今日任務] ════ 今日任務模擬開始：Qwen3-VL 2B ════
[今日任務] 任務 task-1｜gauge-07｜yes_no｜照片中這個指針式儀表的讀數是否小於 60 psi？請填 yes 或 no。
[今日任務] ── 第 1 步 step 1：送給模型 2 則訊息，其中新增 2 則 ──
[今日任務]   [system] 你是儀表讀取助理，只能透過工具完成「今日任務單」……
[今日任務]   [user] 請完成今日任務單。Please complete today's task list.
[今日任務]   ▼ 第 1 步實際送給模型的 prompt（chat template 之後）rendered prompt:
<|im_start|>system …（含 8 個工具的定義）
[今日任務]   ▲ prompt 結束 end of prompt
[今日任務]   token：輸入 prompt 1782，輸出 generated 16，0.88 秒（18.1 token/s）
[今日任務]   模型原始輸出 raw output:
<tool_call>
{"name": "get_today_tasks", "arguments": {}}
</tool_call>
[今日任務]   → [1] MCP tools/call get_today_tasks {}
[今日任務]   ← [1] 結果 result get_today_tasks: {"date":"2026-12-28","tasks":[…]}
……
[今日任務] 評分 task-2 gauge-05：填 44.582，正確答案 44 → ✓
[今日任務] ════ 結果：正確 3/4，14 步，MCP 呼叫 14 次，token 輸入 39,345、輸出 402 ════
```

- **完整 prompt**（chat template 處理後、含工具定義的實際文字）只在第 1 步印出。之後每一步只印新增的訊息，
  因為每一步都會把整段對話重送給模型。想要每一步都印完整 prompt，在 Xcode scheme 的環境變數加上 `AGENT_LOG_FULL_PROMPT=1`。
- **畫面上的 token 用量**：執行時會即時顯示累計的輸入和輸出 token。結束後的「Token 用量」區塊列出累計、合計、
  最後一步的 prompt 長度和產生速度。每一步都重送整段對話，所以輸入 token 會隨步數快速增加。
  全部在手機上執行，不用付費。

## 9. 實測結果與限制

Mac（M3 Max，Release）上，每個模型跑 5 份隨機任務單，共 24 題。這是加上第 7 節防呆**之前**的結果：

| | Qwen3-VL 2B | Qwen3.5 0.8B |
| --- | --- | --- |
| 送出率 | 3/5 | 5/5 |
| 答案正確率 | 10/24（41.7%） | 4/24（16.7%） |
| 平均步數 | 27.6 | 7.2 |
| 平均時間 | 57.9 秒 | 4.5 秒 |

加上防呆後，固定任務單（種子 3）的結果：

| | 防呆前 | 防呆後 |
| --- | --- | --- |
| Qwen3-VL 2B | 2/4 | **3/4**（用錯工具讀圖表時被擋下並告知正確工具，改正後讀對） |
| Qwen3.5 0.8B | 1/4（全是猜的 `yes`，沒讀照片） | 0/4（不能再編答案；被告知要讀照片，但它仍然不呼叫辨識工具） |

限制：

- **Qwen3.5 0.8B 太小**，看不懂「先讀照片再填答」，只適合展示流程。
- **指針辨識工具**在很多任務照片上讀不到（老舊錶盤、刻度看不清），模型就會一直重讀，可能用完 40 步。
- 任務照片的正確答案是看圖標註的，還沒有全部人工確認。

## 10. 應用與延伸

這個展示說明：App 只要把既有功能包成 MCP 工具，內建的語言模型就能串起多個功能、完成整份工作，不用另外寫流程程式。

可以延伸的方向：

- **巡檢與抄表**：工廠、機房、大樓的每日巡檢單。拍下儀表後，模型自動讀值、判斷是否超出上下限、填好巡檢表。
- **接真正的任務系統**：把模擬的 `TaskListService` 換成公司的工單 API。工具介面不變，模型和代理流程都不用改。
- **開放給外部 AI**：把 `InMemoryTransport` 換成網路 transport（需要處理權限與加密），Mac 上的 Claude 等 MCP client 就能直接呼叫手機的辨識工具。
- **換更好的模型**：工具和防呆都在 server 端，換成更大、更會呼叫工具的模型，只需要改 `MLXToolCallingModel`。
- **加新功能**：例如讀條碼、讀水表、拍照存證。新增一個工具，模型下次 `tools/list` 時就會看到它。

## 11. 新增一個工具的步驟

1. 在 `GaugeToolName`（`GaugeMCPTools.swift`）加一個 case，寫好中英文 `description` 和 `inputSchema`。
2. 在 `GaugeMCPServer.call(_:_:)` 加上執行邏輯：驗證參數、呼叫辨識器、回傳 `Self.result(...)`；失敗時 `throw`。
3. 需要真辨識器的話，在 `GaugeRecognizing` 協定和 `CoreMLGaugeRecognizers` 加對應的方法。
4. 在 `GaugeMCPServerTests` 用 MCP client 測 `tools/list` 和 `tools/call`。
5. 想讓模型在今日任務裡用到它，就更新 `TaskAgent.systemPrompt` 的流程說明。

---

原始碼：[github.com/codebbkaf/AnalogGaugeReader](https://github.com/codebbkaf/AnalogGaugeReader)
