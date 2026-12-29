import Foundation

// MARK: - The task list (what the "API" returns)

/// The kind of answer a task wants.
public enum TaskAnswerType: String, Codable, Sendable, CaseIterable {
    /// A number, without unit, for example `20.5`.
    case number
    /// `yes` or `no`.
    case yesNo = "yes_no"
    /// Free text, for example a chart item's label.
    case text
}

/// One 今日任務: a photo and the field to fill in. It never contains the correct answer.
public struct TodayTask: Codable, Sendable, Equatable, Identifiable {
    public var taskID: String
    public var imageID: String
    public var question: String
    public var answerType: TaskAnswerType
    /// The unit the answer is in (or the question's threshold is in); `""` if none.
    public var unit: String

    public var id: String { taskID }

    public init(taskID: String, imageID: String, question: String, answerType: TaskAnswerType, unit: String) {
        self.taskID = taskID
        self.imageID = imageID
        self.question = question
        self.answerType = answerType
        self.unit = unit
    }

    enum CodingKeys: String, CodingKey {
        case taskID = "task_id", imageID = "image_id", question, answerType = "answer_type", unit
    }
}

/// The JSON body of the simulated API: `{"date": "2026-12-27", "tasks": [...]}`.
public struct TodayTaskList: Codable, Sendable, Equatable {
    /// `yyyy-MM-dd`.
    public var date: String
    public var tasks: [TodayTask]

    public init(date: String, tasks: [TodayTask]) {
        self.date = date
        self.tasks = tasks
    }
}

/// The correct answer of one task. It stays on the server side (`TaskListService`, `TaskSheet`).
public struct TaskAnswerKey: Sendable, Equatable {
    public enum Expected: Sendable, Equatable {
        case number(Double)
        /// Also used for `yes_no` (`"yes"` / `"no"`).
        case text(String)
    }

    public var taskID: String
    public var answerType: TaskAnswerType
    public var expected: Expected
    /// Accepted absolute error of a number: 3 % of the full scale, 0 for seven-segment displays.
    public var tolerance: Double

    public init(taskID: String, answerType: TaskAnswerType, expected: Expected, tolerance: Double = 0) {
        self.taskID = taskID
        self.answerType = answerType
        self.expected = expected
        self.tolerance = tolerance
    }
}

public enum TaskListError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The catalog needs usable photos of at least two kinds.
    case notEnoughPhotos

    public var description: String {
        "照片目錄裡可出題的照片不足兩種。The catalog needs usable photos of at least two kinds."
    }
}

// MARK: - The simulated API

/// The simulated company API that hands out the 今日任務 list.
///
/// It behaves like a slow HTTP endpoint: every request waits a random 0.3–1.0 s and returns JSON.
/// Each request generates a new random list of 4–6 tasks from `catalog.json`; with a `seed` the
/// sequence of lists is reproducible. The correct answers never appear in the JSON: the server
/// side gets them together with the list from `fetchSheet()`.
///
/// Rules (see `TaskListGenerator`):
/// - Gauge and seven-segment photos: "read the value" (number) or "is it above/below X"
///   (yes_no). X is at least 5 % of the full scale away from the true value.
/// - Chart photos: "the value of item L" (number) or "which item is largest" (text).
/// - Full scale: a gauge's `scaleMax - scaleMin`; a seven-segment display's next power of ten
///   above |value|; a chart's largest |value|.
public actor TaskListService {
    /// What an HTTP client would get.
    public struct Response: Sendable {
        public var statusCode: Int
        public var body: Data
    }

    public static let path = "/api/v1/today-tasks"

    private let catalog: SimulationCatalog
    private let delay: ClosedRange<Double>
    private let now: @Sendable () -> Date
    private var random: SplitMix64
    /// The simulated network delay of the latest request, in seconds.
    public private(set) var lastDelay: Double?

    /// - Parameters:
    ///   - seed: Makes the lists reproducible; `nil` gives a different sequence every time.
    ///   - delay: The simulated network delay in seconds.
    ///   - now: The clock for the list's `date`.
    public init(
        catalog: SimulationCatalog, seed: UInt64? = nil, delay: ClosedRange<Double> = 0.3...1.0,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.catalog = catalog
        self.delay = delay
        self.now = now
        random = SplitMix64(seed: seed ?? UInt64.random(in: .min ... .max))
    }

    /// A simulated `GET`: 200 with the task list JSON for `TaskListService.path`, 404 otherwise.
    public func get(_ path: String = TaskListService.path) async throws -> Response {
        guard path == Self.path else {
            try await Task.sleep(for: .seconds(delay.lowerBound))
            return Response(statusCode: 404, body: Data(#"{"error":"not found"}"#.utf8))
        }
        let (list, _) = try await generate()
        return Response(statusCode: 200, body: try Self.encode(list))
    }

    /// `GET` + decoding: the task list as a client sees it.
    public func fetchTodayTasks() async throws -> TodayTaskList {
        let response = try await get()
        return try JSONDecoder().decode(TodayTaskList.self, from: response.body)
    }

    /// Server side: a new list together with its answer keys, ready to be filled in.
    public func fetchSheet() async throws -> TaskSheet {
        let (list, keys) = try await generate()
        return TaskSheet(list: list, keys: keys)
    }

    public static func encode(_ list: TodayTaskList) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(list)
    }

    private func generate() async throws -> (TodayTaskList, [String: TaskAnswerKey]) {
        // Draw everything before suspending, so that concurrent requests cannot interleave.
        let seconds = delay.lowerBound == delay.upperBound
            ? delay.lowerBound : Double.random(in: delay, using: &random)
        let result = try TaskListGenerator.make(catalog: catalog, date: Self.dateString(now()), using: &random)
        lastDelay = seconds
        if seconds > 0 { try await Task.sleep(for: .seconds(seconds)) }
        return result
    }

    static func dateString(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

// MARK: - Generation

/// Builds one random task list from the catalog. Pure apart from the random generator.
public enum TaskListGenerator {
    /// How far a yes_no threshold is from the true value, as a fraction of the full scale.
    public static let thresholdDistance: ClosedRange<Double> = 0.05...0.35
    /// The minimum distance required by the PRD.
    public static let minimumThresholdDistance = 0.05
    /// Number answers may be off by this fraction of the full scale (charts and gauges).
    public static let numberTolerance = 0.03

    public static func make(
        catalog: SimulationCatalog, date: String, using random: inout some RandomNumberGenerator
    ) throws -> (TodayTaskList, [String: TaskAnswerKey]) {
        var pools: [SimulationImage.Kind: [SimulationImage]] = [:]
        for image in catalog.images where isUsable(image) {
            pools[image.kind, default: []].append(image)
        }
        let kinds = SimulationImage.Kind.allCases.filter { pools[$0]?.isEmpty == false }
        guard kinds.count >= 2 else { throw TaskListError.notEnoughPhotos }

        let count = Int.random(in: 4...6, using: &random)
        // The first two tasks use two different kinds, so every list covers at least two.
        var plan = Array(kinds.shuffled(using: &random).prefix(2))
        while plan.count < count {
            plan.append(kinds.randomElement(using: &random)!)
        }
        plan.shuffle(using: &random)

        var tasks: [TodayTask] = []
        var keys: [String: TaskAnswerKey] = [:]
        for var kind in plan {
            if pools[kind]?.isEmpty != false {
                guard let other = kinds.first(where: { pools[$0]?.isEmpty == false }) else { break }
                kind = other
            }
            let index = Int.random(in: 0..<pools[kind]!.count, using: &random)
            let image = pools[kind]!.remove(at: index)
            let taskID = "task-\(tasks.count + 1)"
            let (task, key) = makeTask(taskID: taskID, image: image, using: &random)
            tasks.append(task)
            keys[taskID] = key
        }
        return (TodayTaskList(date: date, tasks: tasks), keys)
    }

    /// Whether a photo can be a question. Seven-segment displays showing more than one group
    /// (for example "-1.234567 -89") have no single number to type.
    static func isUsable(_ image: SimulationImage) -> Bool {
        switch image.kind {
        case .gauge:
            guard let value = image.answers.value, let low = image.answers.scaleMin,
                let high = image.answers.scaleMax
            else { return false }
            return low < high && (low...high).contains(value)
        case .sevenSegment:
            guard let text = image.answers.text, image.answers.value != nil else { return false }
            return !text.contains(" ") && Double(text.hasSuffix(".") ? String(text.dropLast()) : text) != nil
        case .chart:
            return (image.answers.items?.count ?? 0) >= 2
        }
    }

    /// The full scale of a photo (see `TaskListService`).
    public static func fullScale(of image: SimulationImage) -> Double? {
        switch image.kind {
        case .gauge:
            guard let low = image.answers.scaleMin, let high = image.answers.scaleMax else { return nil }
            return high - low
        case .sevenSegment:
            guard let value = image.answers.value else { return nil }
            return pow(10, (log10(abs(value) + 1)).rounded(.up))
        case .chart:
            return image.answers.items?.map { abs($0.value) }.max()
        }
    }

    private static func makeTask(
        taskID: String, image: SimulationImage, using random: inout some RandomNumberGenerator
    ) -> (TodayTask, TaskAnswerKey) {
        let unit = image.answers.unit ?? ""
        let scale = fullScale(of: image) ?? 1
        let unitText = unit.isEmpty ? "" : " \(unit)"
        switch image.kind {
        case .gauge, .sevenSegment:
            let value = image.answers.value!
            let what = image.kind == .gauge ? "這個指針式儀表" : "這個七段顯示器"
            if Bool.random(using: &random) {
                let question = "讀出照片中\(what)的數值" + (unit.isEmpty ? "。" : "（單位 \(unit)）。") + "請只填數字。"
                let tolerance = image.kind == .gauge ? numberTolerance * scale : 0
                return (
                    TodayTask(taskID: taskID, imageID: image.id, question: question, answerType: .number, unit: unit),
                    TaskAnswerKey(taskID: taskID, answerType: .number, expected: .number(value), tolerance: tolerance)
                )
            }
            let range = image.kind == .gauge ? image.answers.scaleMin!...image.answers.scaleMax! : nil
            let threshold = threshold(near: value, scale: scale, within: range, using: &random)
            let above = Bool.random(using: &random)
            let question = "照片中\(what)的讀數是否\(above ? "大於" : "小於") \(format(threshold))\(unitText)？請填 yes 或 no。"
            let answer = above ? value > threshold : value < threshold
            return (
                TodayTask(taskID: taskID, imageID: image.id, question: question, answerType: .yesNo, unit: unit),
                TaskAnswerKey(taskID: taskID, answerType: .yesNo, expected: .text(answer ? "yes" : "no"))
            )
        case .chart:
            let items = image.answers.items!
            let largest = items.map(\.value).max()!
            let hasSingleLargest = items.filter { $0.value == largest }.count == 1
            if hasSingleLargest && Bool.random(using: &random) {
                let label = items.first { $0.value == largest }!.label
                return (
                    TodayTask(
                        taskID: taskID, imageID: image.id,
                        question: "照片中的圖表（或表格）裡，哪個項目的數值最大？請填項目名稱。",
                        answerType: .text, unit: ""),
                    TaskAnswerKey(taskID: taskID, answerType: .text, expected: .text(label))
                )
            }
            let item = items.randomElement(using: &random)!
            let question = "照片中的圖表（或表格）裡，「\(item.label)」的數值是多少"
                + (unit.isEmpty ? "？" : "（單位 \(unit)）？") + "請只填數字。"
            return (
                TodayTask(taskID: taskID, imageID: image.id, question: question, answerType: .number, unit: unit),
                TaskAnswerKey(
                    taskID: taskID, answerType: .number, expected: .number(item.value),
                    tolerance: numberTolerance * scale)
            )
        }
    }

    /// A round threshold at least 5 % of `scale` away from `value`, inside `range` if possible.
    static func threshold(
        near value: Double, scale: Double, within range: ClosedRange<Double>?,
        using random: inout some RandomNumberGenerator
    ) -> Double {
        let step = niceStep(below: scale / 40)
        let minimum = minimumThresholdDistance * scale
        var direction: Double = Bool.random(using: &random) ? 1 : -1
        let distance = Double.random(in: thresholdDistance, using: &random) * scale
        if let range, !range.contains(value + direction * distance) { direction = -direction }
        var candidate = rounded(value + direction * distance, step: step)
        // Rounding may have moved it too close; move it out by whole steps.
        while abs(candidate - value) < minimum - 1e-9 * scale {
            candidate = rounded(candidate + direction * step, step: step)
        }
        return candidate
    }

    /// The largest 1, 2 or 5 × 10ⁿ that is at most `limit`.
    static func niceStep(below limit: Double) -> Double {
        guard limit > 0, limit.isFinite else { return 1 }
        let power = pow(10, log10(limit).rounded(.down))
        for factor in [5.0, 2.0, 1.0] where factor * power <= limit * (1 + 1e-9) {
            return factor * power
        }
        return power
    }

    private static func rounded(_ value: Double, step: Double) -> Double {
        let decimals = max(0, Int(-log10(step).rounded(.down)))
        let raw = (value / step).rounded() * step
        return Double(String(format: "%.\(decimals)f", raw)) ?? raw
    }

    /// A number as a person writes it: no grouping, no trailing zeros, always a "." decimal point.
    public static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(value)
    }
}

/// A small reproducible generator (SplitMix64).
struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
