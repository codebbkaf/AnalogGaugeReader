import Foundation
import GaugeCore
import MCP

// MARK: - Model interface

/// One message of the conversation between `TaskAgent` and a language model.
public struct AgentMessage: Sendable, Equatable {
    public enum Role: String, Sendable {
        case system, user, assistant, tool
    }

    public var role: Role
    public var content: String
    /// The tool calls of an `assistant` message, in the order the model wrote them.
    public var toolCalls: [AgentToolCall]
    /// For a `tool` message: the name of the tool whose result `content` is.
    public var toolName: String?

    public init(role: Role, content: String, toolCalls: [AgentToolCall] = [], toolName: String? = nil) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolName = toolName
    }
}

/// A tool call as written by the model. `argumentsJSON` is checked by `TaskAgent`, so a model
/// implementation passes on what the model wrote even if it is not valid JSON.
public struct AgentToolCall: Sendable, Equatable {
    public var name: String
    /// A JSON object, e.g. `{"image_id": "gauge-01"}`. Empty means no arguments.
    public var argumentsJSON: String

    public init(name: String, argumentsJSON: String = "{}") {
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

/// A tool as offered to the model, converted from MCP `tools/list`.
public struct AgentToolDefinition: Sendable, Equatable {
    public var name: String
    public var description: String
    /// The tool's input JSON Schema as JSON text.
    public var parametersJSON: String

    public init(name: String, description: String, parametersJSON: String) {
        self.name = name
        self.description = description
        self.parametersJSON = parametersJSON
    }

    /// The OpenAI-style function definition that chat templates expect in `tools`:
    /// `{"type": "function", "function": {"name", "description", "parameters"}}`, as JSON text.
    public var functionJSON: String {
        let name = Self.jsonString(name)
        let description = Self.jsonString(description)
        return """
            {"type":"function","function":{"name":\(name),"description":\(description),\
            "parameters":\(parametersJSON)}}
            """
    }

    private static func jsonString(_ text: String) -> String {
        let data = (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Tokens of one generation step.
public struct TokenUsage: Sendable, Equatable {
    /// Tokens of the whole prompt: system prompt, tool definitions and the conversation so far.
    public var promptTokens: Int
    public var generatedTokens: Int
    /// Wall time of the generation, prompt processing included.
    public var duration: Duration?
    /// True when generation stopped at the token limit, so the output may be cut off.
    public var reachedTokenLimit: Bool

    public init(promptTokens: Int, generatedTokens: Int, duration: Duration? = nil, reachedTokenLimit: Bool = false) {
        self.promptTokens = promptTokens
        self.generatedTokens = generatedTokens
        self.duration = duration
        self.reachedTokenLimit = reachedTokenLimit
    }
}

/// What the model produced in one generation step.
public struct ModelResponse: Sendable, Equatable {
    /// The visible text (without tool-call markup or hidden reasoning).
    public var text: String
    public var toolCalls: [AgentToolCall]
    /// Tool-call markup the model implementation could not turn into a call at all (e.g. a
    /// `<tool_call>` block whose JSON has no name), as written.
    public var malformedToolCalls: [String]
    /// The model's output before parsing, for logs. `nil` when the model does not give it.
    public var rawOutput: String?
    /// The exact prompt text after the chat template (tool definitions included), for logs.
    public var renderedPrompt: String?
    public var usage: TokenUsage?

    public init(
        text: String = "", toolCalls: [AgentToolCall] = [], malformedToolCalls: [String] = [],
        rawOutput: String? = nil, renderedPrompt: String? = nil, usage: TokenUsage? = nil
    ) {
        self.text = text
        self.toolCalls = toolCalls
        self.malformedToolCalls = malformedToolCalls
        self.rawOutput = rawOutput
        self.renderedPrompt = renderedPrompt
        self.usage = usage
    }
}

/// A language model that can answer with tool calls.
public protocol ToolCallingModel: Sendable {
    /// Continues the conversation: returns text, tool calls, or both. Throws `CancellationError`
    /// when the surrounding task is cancelled.
    func generate(messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> ModelResponse
}

// MARK: - Events and outcome

/// Why `TaskAgent.run` stopped.
public enum AgentStopReason: Sendable, Equatable {
    /// `submit_task_list` succeeded.
    case submitted
    /// The step limit was reached before the list was submitted.
    case stepLimit
    case cancelled
    /// The tool list could not be fetched, or the model failed.
    case failed(String)
}

public struct AgentOutcome: Sendable, Equatable {
    public var reason: AgentStopReason
    /// Model generations used.
    public var steps: Int
    /// task_id -> answer as stored by the server, for every successful `fill_task_answer`.
    public var filledAnswers: [String: String]
    /// Tasks given up after too many consecutive failures, in order.
    public var skippedTaskIDs: [String]
}

/// Something that happened during a run, for showing the progress live.
public enum AgentEvent: Sendable, Equatable {
    /// Sent before each generation: the messages added to the conversation since the previous
    /// step (all of them at step 1) and how many messages the model gets in total.
    case modelInput(step: Int, newMessages: [AgentMessage], totalMessages: Int)
    /// Sent after each generation, before `modelOutput`: what the model wrote before parsing,
    /// the exact prompt text it got, and the tokens used (each `nil` if the model gives none).
    case modelGeneration(step: Int, rawOutput: String?, renderedPrompt: String?, usage: TokenUsage?)
    /// The model's text of a step (may be empty when it only called tools).
    case modelOutput(step: Int, text: String)
    case toolCall(step: Int, name: String, arguments: String)
    case toolResult(step: Int, name: String, result: String, isError: Bool)
    case answerFilled(step: Int, taskID: String, answer: String)
    /// A task failed `maxConsecutiveFailures` times in a row and is no longer worked on.
    case taskSkipped(step: Int, taskID: String)
    /// A problem the model is told about (broken tool call, unknown tool, missing call ...).
    case error(step: Int, message: String)
    case finished(AgentOutcome)
}

// MARK: - Agent

/// Lets a tool-calling language model work through the 今日任務 list with the MCP tools.
///
/// The tools come from the MCP client's `tools/list`. Each step the model gets the whole
/// conversation; its tool calls are run with MCP `tools/call` and the results are sent back as
/// `tool` messages, until `submit_task_list` succeeds.
///
/// Guards: at most `maxSteps` model generations; a task whose tool calls fail
/// `maxConsecutiveFailures` times in a row is skipped (its further calls are refused); tool calls
/// with broken JSON are answered with an error so the model can retry; a call that repeats the
/// previous successful one is answered with its result again, without calling the tool, and counts
/// as a failure; cancelling the task that
/// runs `run` stops it (outcome `.cancelled`).
public struct TaskAgent: Sendable {
    public static let defaultMaxSteps = 40
    public static let defaultMaxConsecutiveFailures = 3

    public static let systemPrompt = """
        你是儀表讀取助理，只能透過工具完成「今日任務單」。You complete today's task list using tools only.
        流程 Steps:
        1. 先呼叫 get_today_tasks 取得任務單。First call get_today_tasks.
        2. 每個任務依照片代號 image_id 呼叫對應的辨識工具 For each task call the reading tool for its image_id:
           gauge-* → read_analog_gauge；sevenseg-* → read_seven_segment；chart-* → read_chart_or_table。
        3. 題目要比較大小（大於、小於）時，用 compare_value(value, operator, threshold) 得到 yes 或 no。\
        For 大於/小於 questions use compare_value and answer with its yes/no.
        4. 用 fill_task_answer(task_id, answer) 填答：number 只填數字（不含單位），yes_no 填 yes 或 no，\
        text 填文字。Fill each answer with fill_task_answer: number = digits only, yes_no = yes/no, text = the text.
        5. 全部任務處理完後呼叫 submit_task_list。Finally call submit_task_list.
        每次回覆都要呼叫工具，一次處理一個任務。Always answer with a tool call, one task at a time.
        工具回傳錯誤時，修正參數再試。If a tool returns an error, fix the arguments and retry.
        """

    public static let startMessage = "請完成今日任務單。Please complete today's task list."

    private let model: any ToolCallingModel
    private let client: Client
    public var maxSteps: Int
    public var maxConsecutiveFailures: Int

    public init(
        model: any ToolCallingModel, client: Client, maxSteps: Int = defaultMaxSteps,
        maxConsecutiveFailures: Int = defaultMaxConsecutiveFailures
    ) {
        self.model = model
        self.client = client
        self.maxSteps = maxSteps
        self.maxConsecutiveFailures = maxConsecutiveFailures
    }

    /// Converts MCP tool definitions for the model.
    public static func definitions(of tools: [Tool]) -> [AgentToolDefinition] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return tools.map { tool in
            let schema = (try? encoder.encode(tool.inputSchema)).map { String(decoding: $0, as: UTF8.self) }
            return AgentToolDefinition(
                name: tool.name, description: tool.description ?? tool.title ?? "",
                parametersJSON: schema ?? #"{"type":"object"}"#)
        }
    }

    /// Runs until the list is submitted, the step limit is reached, the task is cancelled, or the
    /// model fails. Every event is passed to `onEvent` as it happens; the last one is `.finished`.
    @discardableResult
    public func run(onEvent: @escaping @Sendable (AgentEvent) -> Void = { _ in }) async -> AgentOutcome {
        var run = Run(maxConsecutiveFailures: maxConsecutiveFailures, onEvent: onEvent)
        let reason = await loop(&run)
        let outcome = AgentOutcome(
            reason: reason, steps: run.step, filledAnswers: run.filled, skippedTaskIDs: run.skipped)
        onEvent(.finished(outcome))
        return outcome
    }

    private func loop(_ run: inout Run) async -> AgentStopReason {
        let tools: [AgentToolDefinition]
        do {
            tools = Self.definitions(of: try await client.listTools().tools)
        } catch {
            if Self.isCancellation(error) { return .cancelled }
            return .failed("無法取得工具清單。Could not list the tools: \(error)")
        }
        let toolNames = Set(tools.map(\.name))
        run.messages = [
            AgentMessage(role: .system, content: Self.systemPrompt),
            AgentMessage(role: .user, content: Self.startMessage),
        ]

        var sentMessageCount = 0
        while run.step < maxSteps {
            if Task.isCancelled { return .cancelled }
            run.step += 1
            run.emit(
                .modelInput(
                    step: run.step, newMessages: Array(run.messages[sentMessageCount...]),
                    totalMessages: run.messages.count))
            sentMessageCount = run.messages.count
            let response: ModelResponse
            do {
                response = try await model.generate(messages: run.messages, tools: tools)
            } catch {
                if Self.isCancellation(error) { return .cancelled }
                run.emit(.error(step: run.step, message: "模型失敗。The model failed: \(error)"))
                return .failed("模型失敗。The model failed: \(error)")
            }
            if Task.isCancelled { return .cancelled }
            run.emit(
                .modelGeneration(
                    step: run.step, rawOutput: response.rawOutput, renderedPrompt: response.renderedPrompt,
                    usage: response.usage))
            run.emit(.modelOutput(step: run.step, text: response.text))
            run.messages.append(
                AgentMessage(role: .assistant, content: response.text, toolCalls: response.toolCalls))

            for raw in response.malformedToolCalls {
                let message = """
                    工具呼叫格式錯誤，請用正確的 JSON 重新呼叫：{"name": 工具名稱, "arguments": {...}}。\
                    The tool call is malformed; call again with valid JSON {"name": ..., "arguments": {...}}: \(raw)
                    """
                run.emit(.error(step: run.step, message: message))
                run.messages.append(AgentMessage(role: .tool, content: message))
                run.recordFailure(of: run.currentTaskID)
            }
            if response.toolCalls.isEmpty && response.malformedToolCalls.isEmpty {
                let message = """
                    沒有收到工具呼叫。請呼叫工具繼續；全部完成後呼叫 submit_task_list。\
                    No tool call received. Continue with a tool call; call submit_task_list when done.
                    """
                run.emit(.error(step: run.step, message: message))
                run.messages.append(AgentMessage(role: .user, content: message))
                continue
            }

            for call in response.toolCalls {
                if await execute(call, toolNames: toolNames, run: &run) { return .submitted }
                if Task.isCancelled { return .cancelled }
            }
        }
        return .stepLimit
    }

    /// Runs one tool call and records its result. Returns true when the list was submitted.
    private func execute(_ call: AgentToolCall, toolNames: Set<String>, run: inout Run) async -> Bool {
        let step = run.step
        run.emit(.toolCall(step: step, name: call.name, arguments: call.argumentsJSON))

        func fail(_ message: String, task: String?) {
            run.emit(.error(step: step, message: message))
            run.emit(.toolResult(step: step, name: call.name, result: message, isError: true))
            run.messages.append(AgentMessage(role: .tool, content: message, toolName: call.name))
            run.recordFailure(of: task)
        }

        let arguments: [String: Value]
        do {
            arguments = try Self.parseArguments(call.argumentsJSON)
        } catch {
            fail(
                """
                參數不是正確的 JSON 物件，請修正後重試。The arguments are not a valid JSON object; \
                fix them and retry: \(call.argumentsJSON)
                """, task: run.currentTaskID)
            return false
        }
        let task = run.taskID(for: arguments)
        if let task { run.currentTaskID = task }

        guard toolNames.contains(call.name) else {
            fail(
                """
                沒有工具 \(call.name)。可用的工具：\(toolNames.sorted().joined(separator: ", "))。\
                There is no tool \(call.name).
                """, task: task)
            return false
        }
        if let task, run.skipped.contains(task) {
            let message = """
                任務 \(task) 已跳過，不要再處理它。Task \(task) was skipped; do not work on it again. \
                \(run.nextStepHint())
                """
            run.emit(.error(step: step, message: message))
            run.emit(.toolResult(step: step, name: call.name, result: message, isError: true))
            run.messages.append(AgentMessage(role: .tool, content: message, toolName: call.name))
            return false
        }

        // A small model at temperature 0 can repeat the same call until the step limit. The
        // result would be the same, so it is not asked for again, and repeats count as failures.
        if let last = run.lastSuccess, last.name == call.name, last.arguments == arguments {
            let next = if let task, run.filled[task] == nil {
                "請用這個結果填答：fill_task_answer(task_id: \"\(task)\", answer: …)。Use it to fill \(task)."
            } else {
                run.nextStepHint()
            }
            fail(
                """
                這個呼叫和上一次完全一樣，結果不會改變：\(last.result)
                This call repeats the previous one and gives the same result. \(next)
                """, task: task)
            return false
        }

        let result: CallTool.Result
        do {
            result = try await client.callTool(name: call.name, arguments: arguments)
        } catch {
            if Self.isCancellation(error) { return false }
            fail("工具呼叫失敗。The tool call failed: \(error)", task: task)
            return false
        }
        let text = Self.text(of: result)
        let isError = result.isError
        run.emit(.toolResult(step: step, name: call.name, result: text, isError: isError))
        run.messages.append(AgentMessage(role: .tool, content: text, toolName: call.name))

        if isError || Self.isUnreadable(text) {
            run.lastSuccess = nil
            run.recordFailure(of: task)
            return false
        }
        if let task { run.failures[task] = 0 }
        run.lastSuccess = (call.name, arguments, text)

        switch GaugeToolName(rawValue: call.name) {
        case .getTodayTasks:
            if let list = try? JSONDecoder().decode(TodayTaskList.self, from: Data(text.utf8)) {
                run.tasks = list.tasks
            }
        case .fillTaskAnswer:
            if let task, let answer = Self.storedAnswer(text) {
                run.filled[task] = answer
                run.emit(.answerFilled(step: step, taskID: task, answer: answer))
            }
        case .submitTaskList:
            return true
        default:
            break
        }
        return false
    }

    // MARK: Helpers

    /// The per-run state.
    private struct Run {
        let maxConsecutiveFailures: Int
        let onEvent: @Sendable (AgentEvent) -> Void
        var messages: [AgentMessage] = []
        var step = 0
        var tasks: [TodayTask] = []
        /// The task the latest call was about, blamed for failures that name no task.
        var currentTaskID: String?
        var failures: [String: Int] = [:]
        var filled: [String: String] = [:]
        var skipped: [String] = []
        /// The latest call that succeeded, with its result.
        var lastSuccess: (name: String, arguments: [String: Value], result: String)?

        func emit(_ event: AgentEvent) { onEvent(event) }

        /// The task a call is about: its `task_id`, or the task of its `image_id`.
        func taskID(for arguments: [String: Value]) -> String? {
            if let id = arguments["task_id"]?.stringValue?.trimmingCharacters(in: .whitespaces),
                tasks.contains(where: { $0.taskID == id })
            {
                return id
            }
            if let image = arguments["image_id"]?.stringValue?.trimmingCharacters(in: .whitespaces) {
                return tasks.first { $0.imageID == image }?.taskID
            }
            return nil
        }

        /// What the model should do now: the next open task, or submitting the list. Small models
        /// otherwise keep retrying a skipped task until the step limit.
        func nextStepHint() -> String {
            let open = tasks.filter { filled[$0.taskID] == nil && !skipped.contains($0.taskID) }
            guard let next = open.first else {
                return "其他任務都已處理完，現在請呼叫 submit_task_list。All other tasks are done: call submit_task_list now."
            }
            let ids = open.map(\.taskID).joined(separator: ", ")
            return """
                還沒填的任務 Open tasks: \(ids)。下一個 Next: \(next.taskID)（image_id \(next.imageID)）。\
                全部處理完後呼叫 submit_task_list。Then call submit_task_list.
                """
        }

        mutating func recordFailure(of task: String?) {
            guard let task, !skipped.contains(task) else { return }
            let count = failures[task, default: 0] + 1
            failures[task] = count
            guard count >= maxConsecutiveFailures else { return }
            skipped.append(task)
            emit(.taskSkipped(step: step, taskID: task))
            messages.append(
                AgentMessage(
                    role: .user,
                    content: """
                        任務 \(task) 連續失敗 \(count) 次，已跳過。Task \(task) failed \(count) times in a row \
                        and is skipped. \(nextStepHint())
                        """))
        }
    }

    /// Empty text means no arguments. Anything else must be a JSON object.
    static func parseArguments(_ json: String) throws -> [String: Value] {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        return try JSONDecoder().decode([String: Value].self, from: Data(trimmed.utf8))
    }

    static func text(of result: CallTool.Result) -> String {
        result.content.compactMap {
            if case .text(let text, _, _) = $0 { text } else { nil }
        }.joined(separator: "\n")
    }

    /// A reading tool that answered but read nothing (`status` `no_reading` or `unclear`).
    private static func isUnreadable(_ text: String) -> Bool {
        guard let object = try? JSONDecoder().decode([String: Value].self, from: Data(text.utf8)),
            let status = object["status"]?.stringValue
        else { return false }
        return status == "no_reading" || status == "unclear"
    }

    private static func storedAnswer(_ text: String) -> String? {
        let object = try? JSONDecoder().decode([String: Value].self, from: Data(text.utf8))
        return object?["answer"]?.stringValue
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || Task.isCancelled
    }
}
