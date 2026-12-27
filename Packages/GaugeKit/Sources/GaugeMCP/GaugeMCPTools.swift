import MCP

/// The names and definitions of the recognition tools of `GaugeMCPServer`.
///
/// Descriptions are bilingual (Traditional Chinese first, then English), because the built-in
/// language models follow English instructions more reliably and the app shows the Chinese.
public enum GaugeToolName: String, CaseIterable, Sendable {
    case listRecognitionMethods = "list_recognition_methods"
    case readAnalogGauge = "read_analog_gauge"
    case readSevenSegment = "read_seven_segment"
    case readChartOrTable = "read_chart_or_table"
    case compareValue = "compare_value"
}

/// The operators of `compare_value`.
public enum CompareOperator: String, CaseIterable, Sendable {
    case greater = ">"
    case greaterOrEqual = ">="
    case less = "<"
    case lessOrEqual = "<="
    case equal = "=="

    /// `==` allows a relative difference of 1e-9, so that 0.1 + 0.2 == 0.3.
    public func compare(_ value: Double, _ threshold: Double) -> Bool {
        switch self {
        case .greater: value > threshold
        case .greaterOrEqual: value >= threshold
        case .less: value < threshold
        case .lessOrEqual: value <= threshold
        case .equal: abs(value - threshold) <= 1e-9 * max(1, abs(value), abs(threshold))
        }
    }
}

extension GaugeToolName {
    private static let imageID: Value = [
        "type": "string",
        "description": .string(
            "照片代號，例如任務單裡的 gauge-01、sevenseg-03、chart-02，或使用者選的 user-1。"
                + " Photo id, e.g. gauge-01, sevenseg-03, chart-02 from the task list, or user-1 for a photo the user picked."),
    ]

    public var tool: Tool {
        switch self {
        case .listRecognitionMethods:
            Tool(
                name: rawValue,
                description: "列出 App 的辨識做法：名稱、技術、記憶體、模型大小，以及用哪個工具呼叫。"
                    + " Lists the app's recognition methods with technique, memory, model size and the tool that uses each.",
                inputSchema: ["type": "object", "properties": [:]],
                title: "辨識做法清單 / Recognition methods",
                annotations: [.readOnly])
        case .readAnalogGauge:
            Tool(
                name: rawValue,
                description: "讀指針式儀表（壓力錶、溫度錶等）：回傳讀值、單位、信心與說明。只能用 Core ML 指針做法。"
                    + " Reads an analog dial gauge (pressure, temperature ...): returns value, unit, confidence and an explanation."
                    + " Only the Core ML needle methods are allowed.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "image_id": Self.imageID,
                        "method": [
                            "type": "string",
                            "enum": .array(NeedleMethodID.allCases.map { .string($0.rawValue) }),
                            "default": .string(NeedleMethodID.default.rawValue),
                            "description": .string(
                                "指針做法，預設 gaugelens_mv2npp（先 gaugelens，讀不到再用 mv2npp）。"
                                    + " Needle method; default gaugelens_mv2npp (gaugelens first, mv2npp if it finds no value)."),
                        ],
                    ],
                    "required": ["image_id"],
                ],
                title: "讀指針錶頭 / Read analog gauge",
                annotations: [.readOnly])
        case .readSevenSegment:
            Tool(
                name: rawValue,
                description: "讀七段顯示器（數位電表、溫度計等 LED/LCD 數字）：回傳顯示的文字、數值與信心。"
                    + " Reads a seven-segment display (LED/LCD digits): returns the displayed text, its numeric value and a confidence.",
                inputSchema: [
                    "type": "object",
                    "properties": ["image_id": Self.imageID],
                    "required": ["image_id"],
                ],
                title: "讀七段顯示器 / Read seven-segment display",
                annotations: [.readOnly])
        case .readChartOrTable:
            Tool(
                name: rawValue,
                description: "讀表格或圖表（Excel 樣式的長條圖、折線圖、表格）：回傳表格、「項目 → 數值」配對與原始文字。"
                    + " Reads a table or chart (Excel-style bar/line chart, spreadsheet): returns the table, label -> value pairs and the raw text.",
                inputSchema: [
                    "type": "object",
                    "properties": ["image_id": Self.imageID],
                    "required": ["image_id"],
                ],
                title: "讀表格與圖表 / Read chart or table",
                annotations: [.readOnly])
        case .compareValue:
            Tool(
                name: rawValue,
                description: "比較數值：value operator threshold 成立回傳 yes，否則 no。用來回答「是否大於 X」這類問題。"
                    + " Compares numbers: returns yes if `value operator threshold` holds, otherwise no."
                    + " Use it for questions like 'is it above X?'.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "value": ["type": "number", "description": "讀到的數值 / The value that was read"],
                        "operator": [
                            "type": "string",
                            "enum": .array(CompareOperator.allCases.map { .string($0.rawValue) }),
                            "description": "比較方式 / Comparison operator",
                        ],
                        "threshold": ["type": "number", "description": "比較的門檻 / The threshold"],
                    ],
                    "required": ["value", "operator", "threshold"],
                ],
                title: "比較數值 / Compare value",
                annotations: [.readOnly])
        }
    }
}
