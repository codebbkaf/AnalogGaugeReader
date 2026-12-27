/// One entry of `list_recognition_methods`.
///
/// The texts and figures are the app's: `ReadingMethod` (needle methods) and
/// `SevenSegmentModelInfo`. Keep them in step when either changes.
public struct RecognitionMethodInfo: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var technique: String
    public var memory: String
    public var disk: String
    /// The MCP tool that uses it.
    public var tool: String

    public static let all: [RecognitionMethodInfo] = [
        RecognitionMethodInfo(
            id: NeedleMethodID.gaugelensMv2npp.rawValue, name: "gaugelens + mv2npp-gauge-pose",
            technique: "先用 gaugelens；讀不到數值時改用 mv2npp-gauge-pose（read_analog_gauge 的預設做法）",
            memory: "約 0.4 GB（一次只載入一個模型）", disk: "70 MB",
            tool: GaugeToolName.readAnalogGauge.rawValue),
        RecognitionMethodInfo(
            id: NeedleMethodID.gaugelens.rawValue, name: "gaugelens",
            technique: "關鍵點熱圖（Core ML）：ResNet-18 卷積網路找出指針軸心與尖端，刻度由 Apple Vision 文字辨識讀取",
            memory: "約 0.3 GB", disk: "31 MB", tool: GaugeToolName.readAnalogGauge.rawValue),
        RecognitionMethodInfo(
            id: NeedleMethodID.mv2npp.rawValue, name: "mv2npp-gauge-pose",
            technique: "YOLO11s-pose（Core ML）：YOLO 物件偵測加關鍵點，找出指針軸心與尖端，刻度由 Apple Vision 文字辨識讀取",
            memory: "約 0.4 GB", disk: "39 MB", tool: GaugeToolName.readAnalogGauge.rawValue),
        RecognitionMethodInfo(
            id: "sevenseg", name: "七段顯示器偵測（自訓練）",
            technique: "單階段物件偵測（Core ML）：小型卷積網路找出每個字元（0–9、小數點、負號）的位置，再依位置組成數值",
            memory: "約 0.1 GB", disk: "5.0 MB", tool: GaugeToolName.readSevenSegment.rawValue),
        RecognitionMethodInfo(
            id: "vision_chart_table", name: "Apple Vision 表格與文字辨識",
            technique: "Apple Vision 文件辨識（表格）與文字辨識，再依文字位置配對「項目 → 數值」",
            memory: "未另外量測（系統內建模型）", disk: "0 MB（系統內建）", tool: GaugeToolName.readChartOrTable.rawValue),
    ]
}
