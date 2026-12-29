import Foundation
import GaugeCore

/// A fake language model that follows the task-list flow by rules, for the iOS Simulator (where
/// MLX cannot run) and for tests. It uses the real tool results: get_today_tasks, then for each
/// task the reading tool, compare_value for 大於/小於 questions, fill_task_answer, and finally
/// submit_task_list.
public struct ScriptedToolCallingModel: ToolCallingModel {
    public enum Behavior: Sendable, Equatable {
        /// Works through the list as described above.
        case wellBehaved
        /// Every generation throws `ScriptedModelError` (to show a failing model).
        case failing
        /// Only answers with text, never with a tool call (to show the agent's guards).
        case textOnly
    }

    public var behavior: Behavior
    /// Waited before each answer, like a real model's generation time.
    public var stepDelay: Duration

    public init(behavior: Behavior = .wellBehaved, stepDelay: Duration = .zero) {
        self.behavior = behavior
        self.stepDelay = stepDelay
    }

    /// The behaviour for the `GAUGE_STUB` environment value used by the app in the Simulator:
    /// `error` -> `.failing`, `unclear` -> `.textOnly`, anything else -> `.wellBehaved`.
    public static func behavior(forStub value: String?) -> Behavior {
        switch value {
        case "error": .failing
        case "unclear": .textOnly
        default: .wellBehaved
        }
    }

    public func generate(messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> ModelResponse {
        if stepDelay > .zero { try await Task.sleep(for: stepDelay) }
        try Task.checkCancellation()
        switch behavior {
        case .failing: throw ScriptedModelError()
        case .textOnly: return ModelResponse(text: "我看不出照片裡的數值。I cannot tell.")
        case .wellBehaved: return Self.nextStep(messages)
        }
    }

    // MARK: - Rules

    static func nextStep(_ messages: [AgentMessage]) -> ModelResponse {
        guard let list = lastToolResult("get_today_tasks", in: messages).flatMap(decodeList) else {
            return ModelResponse(toolCalls: [AgentToolCall(name: "get_today_tasks")])
        }
        let done = Set(
            messages.filter { $0.role == .tool && $0.toolName == "fill_task_answer" }
                .compactMap { object($0.content)?["task_id"] as? String }
                + skippedTaskIDs(in: messages))
        guard let task = list.tasks.first(where: { !done.contains($0.taskID) }) else {
            return ModelResponse(text: "全部完成。", toolCalls: [AgentToolCall(name: "submit_task_list")])
        }

        let readingTool = readingTool(for: task.imageID)
        // Tool messages since the last fill (or since the list), newest last.
        let recent = messages.reversed().prefix { $0.toolName != "fill_task_answer" && $0.toolName != "get_today_tasks" }
            .filter { $0.role == .tool }.reversed()
        if let comparison = recent.last(where: { $0.toolName == "compare_value" }) {
            return fill(task, comparison.content.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let reading = recent.last(where: { $0.toolName == readingTool }) else {
            return ModelResponse(
                text: "讀取 \(task.imageID)。",
                toolCalls: [AgentToolCall(name: readingTool, argumentsJSON: json(["image_id": task.imageID]))])
        }

        let result = object(reading.content) ?? [:]
        switch task.answerType {
        case .text:
            return fill(task, largestLabel(in: result) ?? "")
        case .number:
            return fill(task, value(for: task, in: result).map(format) ?? "0")
        case .yesNo:
            guard let value = value(for: task, in: result), let (op, threshold) = comparison(in: task.question) else {
                return fill(task, "no")
            }
            return ModelResponse(toolCalls: [
                AgentToolCall(
                    name: "compare_value",
                    argumentsJSON: json(["value": value, "operator": op, "threshold": threshold]))
            ])
        }
    }

    private static func fill(_ task: TodayTask, _ answer: String) -> ModelResponse {
        ModelResponse(toolCalls: [
            AgentToolCall(name: "fill_task_answer", argumentsJSON: json(["task_id": task.taskID, "answer": answer]))
        ])
    }

    private static func readingTool(for imageID: String) -> String {
        if imageID.hasPrefix("gauge") { return GaugeToolName.readAnalogGauge.rawValue }
        if imageID.hasPrefix("sevenseg") { return GaugeToolName.readSevenSegment.rawValue }
        return GaugeToolName.readChartOrTable.rawValue
    }

    /// Tasks the agent gave up on (it says so in a user message naming the task id).
    private static func skippedTaskIDs(in messages: [AgentMessage]) -> [String] {
        messages.filter { $0.role == .user }.flatMap { message in
            message.content.matches(of: /task-[0-9]+/).map { String($0.0) }
        }
    }

    private static func value(for task: TodayTask, in result: [String: Any]) -> Double? {
        if let value = number(result["value"]) { return value }
        guard let pairs = result["pairs"] as? [[String: Any]] else { return nil }
        let wanted = task.question.firstMatch(of: /「(.+?)」/).map { normalized(String($0.1)) }
        let pair = pairs.first { pair in
            guard let wanted, let label = pair["label"] as? String else { return false }
            let label2 = normalized(label)
            return !label2.isEmpty && (label2 == wanted || label2.contains(wanted) || wanted.contains(label2))
        }
        return number((pair ?? pairs.first)?["value"])
    }

    private static func largestLabel(in result: [String: Any]) -> String? {
        let pairs = (result["pairs"] as? [[String: Any]]) ?? []
        return pairs.max { (number($0["value"]) ?? -.infinity) < (number($1["value"]) ?? -.infinity) }?["label"]
            as? String
    }

    /// `(operator, threshold)` from "…是否大於 6 bar？…".
    static func comparison(in question: String) -> (String, Double)? {
        guard let match = question.firstMatch(of: /(大於|小於)\s*(-?[0-9]+(?:\.[0-9]+)?)/), let threshold = Double(match.2)
        else { return nil }
        return (match.1 == "大於" ? ">" : "<", threshold)
    }

    // MARK: - JSON helpers

    private static func lastToolResult(_ name: String, in messages: [AgentMessage]) -> String? {
        messages.last { $0.role == .tool && $0.toolName == name }?.content
    }

    private static func decodeList(_ text: String) -> TodayTaskList? {
        try? JSONDecoder().decode(TodayTaskList.self, from: Data(text.utf8))
    }

    private static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() { return value.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
    }

    private static func format(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Thrown by `ScriptedToolCallingModel` in its `.failing` behaviour.
public struct ScriptedModelError: LocalizedError, Equatable {
    public init() {}
    public var errorDescription: String? { "模擬模型故障（GAUGE_STUB=error）。Simulated model failure." }
}
