import CoreGraphics
import Foundation
import GaugeCore
import MCP

/// The app's MCP server: its recognition features as MCP tools, reachable only inside the app.
///
/// There is no network port. `connect()` starts a server on one end of the SDK's
/// `InMemoryTransport` pair and returns a client connected to the other end.
///
/// Tool failures (unknown `image_id`, bad arguments, a reader that throws) are returned as tool
/// results with `isError: true` and a readable bilingual message, so that a language model can see
/// them and retry. Only an unknown tool name is a protocol error.
public actor GaugeMCPServer {
    public static let name = "AnalogGaugeReader"
    public static let version = "1.0.0"

    public let images: GaugeImageLibrary
    private let recognizers: any GaugeRecognizing
    private let taskService: TaskListService?
    private var servers: [Server] = []
    /// The 今日任務 list being worked on, with its answer keys (never sent to clients).
    public private(set) var taskSheet: TaskSheet?
    /// When true, `fill_task_answer` refuses a task whose catalog photo no reading tool has been
    /// called on for the current list. Small models otherwise make answers up without reading.
    public let requiresReadingBeforeFill: Bool
    /// Catalog photos a reading tool was called on since the current list was fetched.
    private var readImageIDs: Set<String> = []
    /// Whether `submit_task_list` already refused once for unread tasks; the second try goes
    /// through, so a model that cannot read a photo is never stuck.
    private var warnedAboutUnreadTasks = false

    /// - Parameter tasks: The simulated 今日任務 API; without it the task tools return errors.
    public init(
        images: GaugeImageLibrary, recognizers: any GaugeRecognizing, tasks: TaskListService? = nil,
        requiresReadingBeforeFill: Bool = true
    ) {
        self.images = images
        self.recognizers = recognizers
        taskService = tasks
        self.requiresReadingBeforeFill = requiresReadingBeforeFill
    }

    /// Forgets the current task list, so that the next `get_today_tasks` fetches a new one.
    public func resetTasks() {
        taskSheet = nil
        readImageIDs = []
        warnedAboutUnreadTasks = false
    }

    /// The reading tool for each kind of catalog photo.
    public static func readingTool(for kind: SimulationImage.Kind) -> GaugeToolName {
        switch kind {
        case .gauge: .readAnalogGauge
        case .sevenSegment: .readSevenSegment
        case .chart: .readChartOrTable
        }
    }

    /// Refuses a reading tool that does not fit the catalog photo (user photos may use any).
    private func checkTool(_ tool: GaugeToolName, for id: String) async throws {
        guard let kind = await images.kind(for: id) else { return }
        let right = Self.readingTool(for: kind)
        guard right == tool else { throw GuardError.wrongTool(imageID: id, used: tool, right: right) }
        readImageIDs.insert(id)
    }

    /// Every tool, in the order of `tools/list`.
    public static var tools: [Tool] { GaugeToolName.allCases.map(\.tool) }

    /// Starts a server session on an in-memory transport and returns a client connected to it.
    /// Call `stop()` when done.
    public func connect(clientName: String = "AnalogGaugeReader-agent") async throws -> Client {
        let server = Server(name: Self.name, version: Self.version, capabilities: [.tools])
        await server.setHandler(for: ListTools.self) { _, _ in
            ListTools.Result(tools: GaugeMCPServer.tools)
        }
        await server.setHandler(for: CallTool.self) { [self] params, _ in
            guard let tool = GaugeToolName(rawValue: params.name) else {
                throw MCPError.invalidParams("Unknown tool: \(params.name)")
            }
            return await call(tool, params.arguments ?? [:])
        }
        let (clientTransport, serverTransport) = InMemoryTransport.makePair()
        try await server.start(transport: serverTransport)
        servers.append(server)
        let client = Client(name: clientName, version: Self.version)
        try await client.connect(transport: clientTransport)
        return client
    }

    /// Stops every server session started by `connect()`.
    public func stop() async {
        for server in servers { await server.stop() }
        servers = []
    }

    /// Runs a tool directly, the same way `tools/call` does.
    public func call(_ tool: GaugeToolName, _ arguments: [String: Value]) async -> CallTool.Result {
        do {
            switch tool {
            case .listRecognitionMethods:
                return try Self.result(MethodList(methods: RecognitionMethodInfo.all))
            case .readAnalogGauge:
                let id = try Self.imageID(arguments)
                try await checkTool(.readAnalogGauge, for: id)
                let method = try Self.needleMethod(arguments)
                let image = try await images.image(for: id)
                let reading = try await recognizers.readGauge(image, method: method)
                return try Self.result(GaugeResult(imageID: id, reading: reading))
            case .readSevenSegment:
                let id = try Self.imageID(arguments)
                try await checkTool(.readSevenSegment, for: id)
                let image = try await images.image(for: id)
                let reading = try await recognizers.readSevenSegment(image)
                return try Self.result(SevenSegmentResult(imageID: id, reading: reading))
            case .readChartOrTable:
                let id = try Self.imageID(arguments)
                try await checkTool(.readChartOrTable, for: id)
                let image = try await images.image(for: id)
                let reading = try await recognizers.readChartOrTable(image)
                return try Self.result(ChartResult(imageID: id, reading: reading))
            case .compareValue:
                let value = try Self.number("value", arguments)
                let threshold = try Self.number("threshold", arguments)
                let comparison = try Self.compareOperator(arguments)
                return .text(comparison.compare(value, threshold) ? "yes" : "no")
            case .getTodayTasks:
                return try Self.result(try await currentOrNewSheet().list)
            case .fillTaskAnswer:
                guard var sheet = taskSheet else { throw TaskToolError.noTaskList }
                let taskID = try Self.string("task_id", arguments)
                let answer = try Self.answer(arguments)
                try await checkRead(taskID, in: sheet)
                let normalized = try sheet.fill(taskID: taskID, answer: answer)
                taskSheet = sheet
                return try Self.result(FillResult(taskID: taskID, answer: normalized, submission: sheet.submission))
            case .submitTaskList:
                guard var sheet = taskSheet else { throw TaskToolError.noTaskList }
                guard !sheet.isSubmitted else { throw TaskSheetError.alreadySubmitted }
                try await checkUnreadBeforeSubmit(sheet)
                let submission = sheet.submit()
                taskSheet = sheet
                return try Self.result(SubmitResult(submission: submission))
            }
        } catch {
            return .error(Self.message(for: error))
        }
    }

    /// The unsubmitted list, or a new one from the simulated API.
    private func currentOrNewSheet() async throws -> TaskSheet {
        if let taskSheet, !taskSheet.isSubmitted { return taskSheet }
        guard let taskService else { throw TaskToolError.noTaskService }
        let sheet = try await taskService.fetchSheet()
        // Another call may have fetched a list while this one waited for the API.
        if let taskSheet, !taskSheet.isSubmitted { return taskSheet }
        taskSheet = sheet
        readImageIDs = []
        warnedAboutUnreadTasks = false
        return sheet
    }

    /// Refuses to fill a task whose catalog photo was not read yet (see `requiresReadingBeforeFill`).
    private func checkRead(_ taskID: String, in sheet: TaskSheet) async throws {
        guard requiresReadingBeforeFill, !sheet.isSubmitted,
            let task = sheet.list.tasks.first(where: { $0.taskID == taskID.trimmingCharacters(in: .whitespaces) }),
            !readImageIDs.contains(task.imageID),
            let kind = await images.kind(for: task.imageID)
        else { return }
        throw GuardError.notReadYet(taskID: task.taskID, imageID: task.imageID, tool: Self.readingTool(for: kind))
    }

    /// Refuses the first `submit_task_list` while unfilled tasks have photos nobody read.
    private func checkUnreadBeforeSubmit(_ sheet: TaskSheet) async throws {
        guard requiresReadingBeforeFill, !warnedAboutUnreadTasks else { return }
        var unread: [(task: String, image: String, tool: GaugeToolName)] = []
        for task in sheet.list.tasks where sheet.answers[task.taskID] == nil && !readImageIDs.contains(task.imageID) {
            guard let kind = await images.kind(for: task.imageID) else { continue }
            unread.append((task.taskID, task.imageID, Self.readingTool(for: kind)))
        }
        guard !unread.isEmpty else { return }
        warnedAboutUnreadTasks = true
        throw GuardError.unreadTasks(unread)
    }

    /// A call that is valid but not in the order or with the tool the task needs.
    enum GuardError: Error, CustomStringConvertible {
        case wrongTool(imageID: String, used: GaugeToolName, right: GaugeToolName)
        case notReadYet(taskID: String, imageID: String, tool: GaugeToolName)
        case unreadTasks([(task: String, image: String, tool: GaugeToolName)])

        var description: String {
            switch self {
            case .wrongTool(let id, let used, let right):
                return """
                照片 \(id) 不能用 \(used.rawValue)，請改用 \(right.rawValue)(image_id: "\(id)")。\
                \(id) cannot be read with \(used.rawValue); call \(right.rawValue) with image_id "\(id)" instead.
                """
            case .notReadYet(let task, let id, let tool):
                return """
                還沒讀過 \(task) 的照片，不能填答。請先呼叫 \(tool.rawValue)(image_id: "\(id)")，用讀到的結果再填。\
                The photo of \(task) has not been read: call \(tool.rawValue) with image_id "\(id)" first, \
                then fill in the answer from its result.
                """
            case .unreadTasks(let tasks):
                let steps = tasks.map { "\($0.task): \($0.tool.rawValue)(image_id: \"\($0.image)\")" }
                    .joined(separator: "; ")
                return """
                    還有 \(tasks.count) 題沒讀照片也沒填答，先不要送出。請依序讀照片再填答 Read these photos and fill \
                    the answers before submitting: \(steps)。下一個 Next: \(tasks[0].tool.rawValue)(image_id: "\(tasks[0].image)")。
                    """
            }
        }
    }

    enum TaskToolError: Error, CustomStringConvertible {
        case noTaskService
        case noTaskList

        var description: String {
            switch self {
            case .noTaskService: "今日任務服務未設定。The task list service is not available."
            case .noTaskList:
                "還沒有任務單：請先呼叫 get_today_tasks。There is no task list yet: call get_today_tasks first."
            }
        }
    }

    // MARK: Arguments

    /// A wrong or missing argument.
    struct ArgumentError: Error, CustomStringConvertible {
        var description: String
    }

    private static func imageID(_ arguments: [String: Value]) throws -> String {
        guard let id = arguments["image_id"]?.stringValue?.trimmingCharacters(in: .whitespaces),
            !id.isEmpty
        else {
            throw ArgumentError(description: "缺少參數 image_id（字串）。Missing argument image_id (string).")
        }
        return id
    }

    private static func string(_ key: String, _ arguments: [String: Value]) throws -> String {
        guard let text = arguments[key]?.stringValue?.trimmingCharacters(in: .whitespaces), !text.isEmpty
        else {
            throw ArgumentError(description: "缺少參數 \(key)（字串）。Missing argument \(key) (string).")
        }
        return text
    }

    /// Small models often send numbers or booleans unquoted, so those are accepted too.
    private static func answer(_ arguments: [String: Value]) throws -> String {
        switch arguments["answer"] {
        case .string(let text): return text
        case .int(let number): return String(number)
        case .double(let number): return TaskListGenerator.format(number)
        case .bool(let flag): return flag ? "yes" : "no"
        default:
            throw ArgumentError(description: "缺少參數 answer（字串）。Missing argument answer (string).")
        }
    }

    private static func needleMethod(_ arguments: [String: Value]) throws -> NeedleMethodID {
        guard let value = arguments["method"], !value.isNull else { return .default }
        let allowed = NeedleMethodID.allCases.map(\.rawValue).joined(separator: ", ")
        guard let text = value.stringValue, let method = NeedleMethodID(rawValue: text) else {
            throw ArgumentError(description: """
                method 只能是 \(allowed)（只允許 Core ML 指針做法）。\
                method must be one of \(allowed) (Core ML needle methods only).
                """)
        }
        return method
    }

    /// Numbers may also come as strings ("6.2"), which small models often send.
    private static func number(_ key: String, _ arguments: [String: Value]) throws -> Double {
        if let number = arguments[key]?.numberValue, number.isFinite { return number }
        if let text = arguments[key]?.stringValue,
            let number = Double(text.trimmingCharacters(in: .whitespaces)), number.isFinite
        {
            return number
        }
        throw ArgumentError(description: "參數 \(key) 必須是數字。Argument \(key) must be a number.")
    }

    private static func compareOperator(_ arguments: [String: Value]) throws -> CompareOperator {
        let allowed = CompareOperator.allCases.map(\.rawValue).joined(separator: " ")
        guard let text = arguments["operator"]?.stringValue?.trimmingCharacters(in: .whitespaces),
            let comparison = CompareOperator(rawValue: text)
        else {
            throw ArgumentError(description: """
                operator 只能是 \(allowed)。operator must be one of \(allowed).
                """)
        }
        return comparison
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case let error as ArgumentError: error.description
        case let error as GaugeImageLibrary.LibraryError: error.description
        case let error as GaugeRecognizerError: error.description
        case let error as TaskToolError: error.description
        case let error as TaskSheetError: error.description
        case let error as GuardError: error.description
        default: "辨識失敗。Recognition failed: \(error)"
        }
    }

    // MARK: Results

    /// The JSON as text (what a language model reads) plus the same as `structuredContent`.
    private static func result(_ payload: some Encodable) throws -> CallTool.Result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = String(decoding: try encoder.encode(payload), as: UTF8.self)
        return try .structured(payload, content: [.text(json)])
    }
}

// MARK: - Payloads

struct FillResult: Encodable {
    var taskID: String
    /// The answer as stored (normalized).
    var answer: String
    var status = "filled"
    var filled: Int
    var unfilled: Int
    var unfilledTaskIDs: [String]

    enum CodingKeys: String, CodingKey {
        case taskID = "task_id", answer, status, filled, unfilled, unfilledTaskIDs = "unfilled_task_ids"
    }

    init(taskID: String, answer: String, submission: TaskSubmission) {
        self.taskID = taskID
        self.answer = answer
        filled = submission.filled
        unfilled = submission.unfilled
        unfilledTaskIDs = submission.unfilledTaskIDs
    }
}

struct SubmitResult: Encodable {
    var submitted = true
    var filled: Int
    var unfilled: Int
    var unfilledTaskIDs: [String]

    enum CodingKeys: String, CodingKey {
        case submitted, filled, unfilled, unfilledTaskIDs = "unfilled_task_ids"
    }

    init(submission: TaskSubmission) {
        filled = submission.filled
        unfilled = submission.unfilled
        unfilledTaskIDs = submission.unfilledTaskIDs
    }
}

struct MethodList: Encodable {
    var methods: [RecognitionMethodInfo]
}

struct GaugeResult: Encodable {
    var imageID: String
    var method: String
    /// `value`, `no_reading` or `unclear`.
    var status: String
    var value: Double?
    var unit: String?
    /// `high`, `medium`, `low`, or absent.
    var confidence: String?
    var outOfRange: Bool?
    var explanation: String

    enum CodingKeys: String, CodingKey {
        case imageID = "image_id", method, status, value, unit, confidence
        case outOfRange = "out_of_range", explanation
    }

    init(imageID: String, reading: GaugeToolReading) {
        self.imageID = imageID
        method = reading.method.rawValue
        switch reading.outcome {
        case .value(let value, let unit, let confidence, let isOutOfRange):
            status = "value"
            self.value = (value * 1000).rounded() / 1000
            // The printed scale may have no readable unit.
            self.unit = unit.isEmpty ? nil : unit
            self.confidence = confidence?.rawValue
            outOfRange = isOutOfRange
            explanation = "指針與刻度數字推算出讀值 \(Self.format(value))"
                + (unit.isEmpty ? "（刻度上讀不到單位）" : " \(unit)")
                // "Out of range" alone made a small model read the same photo again and again.
                + (isOutOfRange ? "，指針停在刻度端點外，讀值取最近的端點（例如停在 0 以下即為 0）" : "")
                + (confidence == .low ? "；信心低，請謹慎使用" : "")
                + "。再讀一次也是同樣結果。The value was computed from the needle and the printed scale"
                + (isOutOfRange ? "; the needle rests beyond the end of the scale, so the end's value is given" : "")
                + ". Reading the photo again gives the same result."
        case .noReading(let reason):
            status = "no_reading"
            explanation = Self.explanation(for: reason)
        case .unclearAnswer(let answer):
            status = "unclear"
            explanation = "辨識結果不是數值。The method did not give a value: \(answer)"
        }
    }

    private static func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
    }

    private static func explanation(for reason: PartialGaugeAnalysis.Reason) -> String {
        switch reason {
        case .dialNotFound: "找不到錶盤，讀不出數值。The dial was not found."
        case .tooFewMarks:
            "刻度數字太少或彼此不一致，讀不出數值。Too few printed scale numbers were read, or they disagree."
        case .needleNotFound: "找不到指針，讀不出數值。The needle was not found."
        case .needleBeyondMarks:
            "指針超出可讀到的刻度，讀不出數值。The needle is beyond the readable scale numbers."
        }
    }
}

struct SevenSegmentResult: Encodable {
    var imageID: String
    /// The main line exactly as displayed, `""` if nothing was found.
    var text: String
    var value: Double?
    var confidence: Double
    /// Every line, if the display shows more than one.
    var lines: [String]

    enum CodingKeys: String, CodingKey {
        case imageID = "image_id", text, value, confidence, lines
    }

    init(imageID: String, reading: SevenSegmentReading) {
        self.imageID = imageID
        let main = reading.mainLineIndex.map { reading.lines[$0] }
        text = main?.text ?? ""
        value = main?.value ?? reading.value
        confidence = (reading.confidence * 100).rounded() / 100
        lines = reading.lines.map(\.text)
    }
}

struct ChartResult: Encodable {
    struct Pair: Encodable {
        var label: String
        var value: Double
        var valueText: String

        enum CodingKeys: String, CodingKey {
            case label, value, valueText = "value_text"
        }
    }

    struct Text: Encodable {
        var text: String
        /// x, y, width, height in photo pixels, origin top-left, rounded.
        var box: [Int]
    }

    var imageID: String
    var table: [[String]]?
    var pairs: [Pair]
    var texts: [Text]

    enum CodingKeys: String, CodingKey {
        case imageID = "image_id", table, pairs, texts
    }

    init(imageID: String, reading: ChartTableReading) {
        self.imageID = imageID
        table = reading.table
        pairs = reading.pairs.map { Pair(label: $0.label, value: $0.value, valueText: $0.valueText) }
        texts = reading.texts.map {
            Text(
                text: $0.text,
                box: [$0.box.minX, $0.box.minY, $0.box.width, $0.box.height].map {
                    Int($0.rounded())
                })
        }
    }
}
