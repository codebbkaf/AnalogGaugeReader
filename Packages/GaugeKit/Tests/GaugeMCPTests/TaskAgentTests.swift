import CoreGraphics
import Foundation
import GaugeCore
import MCP
import Testing

@testable import GaugeMCP

private let catalogFolder = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../AnalogGaugeReader/SimulationImages").standardized

/// Instant answers, so that the agent tests do not run any real model.
private struct QuickRecognizers: GaugeRecognizing {
    func readGauge(_ image: CGImage, method: NeedleMethodID) async throws -> GaugeToolReading {
        GaugeToolReading(outcome: .value(12, unit: "bar", confidence: .high, isOutOfRange: false), method: method)
    }

    func readSevenSegment(_ image: CGImage) async throws -> SevenSegmentReading { .empty }

    func readChartOrTable(_ image: CGImage) async throws -> ChartTableReading {
        ChartTableReading(table: nil, pairs: [ChartPair(label: "A", value: 1, valueText: "1")], texts: [])
    }
}

/// A fake model that answers from a script: each step gets the conversation so far.
private actor ScriptedModel: ToolCallingModel {
    typealias Step = @Sendable ([AgentMessage]) async throws -> ModelResponse

    private let script: Step
    private(set) var calls = 0
    private(set) var received: [[AgentMessage]] = []
    private(set) var tools: [AgentToolDefinition] = []

    init(_ script: @escaping Step) { self.script = script }

    func generate(messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> ModelResponse {
        calls += 1
        received.append(messages)
        self.tools = tools
        return try await script(messages)
    }
}

/// Collects events from the agent's callback.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [AgentEvent] = []

    func append(_ event: AgentEvent) { lock.withLock { events.append(event) } }
    var all: [AgentEvent] { lock.withLock { events } }
}

/// The task list from the last `get_today_tasks` result in the conversation.
private func tasks(in messages: [AgentMessage]) -> [TodayTask] {
    for message in messages.reversed() where message.role == .tool && message.toolName == "get_today_tasks" {
        if let list = try? JSONDecoder().decode(TodayTaskList.self, from: Data(message.content.utf8)) {
            return list.tasks
        }
    }
    return []
}

private func json(_ arguments: [String: String]) -> String {
    String(decoding: try! JSONEncoder().encode(arguments), as: UTF8.self)
}

private func readingTool(for imageID: String) -> String {
    if imageID.hasPrefix("gauge") { return "read_analog_gauge" }
    if imageID.hasPrefix("sevenseg") { return "read_seven_segment" }
    return "read_chart_or_table"
}

private func answer(for task: TodayTask) -> String {
    switch task.answerType {
    case .number: "12"
    case .yesNo: "yes"
    case .text: "A"
    }
}

/// A well-behaved model: lists the tasks, reads and fills each one, then submits. Counts the
/// steps after `get_today_tasks` from the tool messages so it works after retries too.
private func wellBehavedStep(_ messages: [AgentMessage]) -> ModelResponse {
    let list = tasks(in: messages)
    guard !list.isEmpty else { return ModelResponse(toolCalls: [AgentToolCall(name: "get_today_tasks")]) }
    let filled = Set(
        messages.filter { $0.role == .tool && $0.toolName == "fill_task_answer" }.compactMap {
            (try? JSONDecoder().decode([String: Value].self, from: Data($0.content.utf8)))?["task_id"]?
                .stringValue
        })
    guard let next = list.first(where: { !filled.contains($0.taskID) }) else {
        return ModelResponse(text: "全部完成。", toolCalls: [AgentToolCall(name: "submit_task_list")])
    }
    let lastTool = messages.last { $0.role == .tool }?.toolName
    if lastTool == readingTool(for: next.imageID) {
        return ModelResponse(toolCalls: [
            AgentToolCall(name: "fill_task_answer", argumentsJSON: json(["task_id": next.taskID, "answer": answer(for: next)]))
        ])
    }
    return ModelResponse(
        text: "讀 \(next.imageID)",
        toolCalls: [AgentToolCall(name: readingTool(for: next.imageID), argumentsJSON: json(["image_id": next.imageID]))])
}

@Suite(.serialized) struct TaskAgentTests {
    private func connect(seed: UInt64 = 3) async throws -> (GaugeMCPServer, Client) {
        let tasks = TaskListService(catalog: try SimulationCatalog.load(from: catalogFolder), seed: seed, delay: 0...0)
        let server = GaugeMCPServer(
            images: try GaugeImageLibrary(catalogFolder: catalogFolder), recognizers: QuickRecognizers(), tasks: tasks)
        return (server, try await server.connect(clientName: "agent-test"))
    }

    @Test func systemPromptDescribesTheFlowWithToolNames() {
        let prompt = TaskAgent.systemPrompt
        for name in [
            "get_today_tasks", "read_analog_gauge", "read_seven_segment", "read_chart_or_table", "compare_value",
            "fill_task_answer", "submit_task_list",
        ] {
            #expect(prompt.contains(name), "\(name)")
        }
        #expect(prompt.contains("今日任務"))
        // The order of the flow.
        let order = ["get_today_tasks", "compare_value", "fill_task_answer", "submit_task_list"].map {
            prompt.range(of: $0)!.lowerBound
        }
        #expect(order == order.sorted())
    }

    @Test func completesTheTaskListAndEmitsEvents() async throws {
        let (server, client) = try await connect()
        let model = ScriptedModel { wellBehavedStep($0) }
        let log = EventLog()
        let outcome = await TaskAgent(model: model, client: client).run { log.append($0) }

        #expect(outcome.reason == .submitted)
        let sheet = try #require(await server.taskSheet)
        #expect(sheet.isSubmitted)
        #expect(sheet.submission.unfilled == 0)
        #expect(outcome.filledAnswers.count == sheet.list.tasks.count)
        #expect(outcome.skippedTaskIDs.isEmpty)
        // get_today_tasks + (read + fill) per task + submit.
        #expect(outcome.steps == 2 + 2 * sheet.list.tasks.count)

        // The model got the system prompt and the MCP tools converted.
        let first = try #require(await model.received.first)
        #expect(first.first == AgentMessage(role: .system, content: TaskAgent.systemPrompt))
        let tools = await model.tools
        #expect(tools.map(\.name) == GaugeToolName.allCases.map(\.rawValue))
        let readGauge = try #require(tools.first { $0.name == "read_analog_gauge" })
        #expect(readGauge.parametersJSON.contains("\"image_id\""))
        #expect(readGauge.description.contains("Reads an analog dial gauge"))
        let function = try JSONSerialization.jsonObject(with: Data(readGauge.functionJSON.utf8)) as? [String: Any]
        #expect((function?["function"] as? [String: Any])?["name"] as? String == "read_analog_gauge")

        let events = log.all
        #expect(events.last == .finished(outcome))
        #expect(events.contains(.modelOutput(step: 1, text: "")))
        #expect(events.contains(.toolCall(step: 1, name: "get_today_tasks", arguments: "{}")))
        #expect(events.contains { if case .toolResult(1, "get_today_tasks", _, false) = $0 { true } else { false } })
        let filledEvents = events.compactMap { if case .answerFilled(_, let id, let answer) = $0 { (id, answer) } else { nil } }
        #expect(filledEvents.map(\.0) == sheet.list.tasks.map(\.taskID))
        #expect(!events.contains { if case .error = $0 { true } else { false } })
        await server.stop()
    }

    @Test func scriptedModelForTheSimulatorCompletesTheList() async throws {
        let (server, client) = try await connect()
        let outcome = await TaskAgent(model: ScriptedToolCallingModel(), client: client).run()
        #expect(outcome.reason == .submitted)
        let sheet = try #require(await server.taskSheet)
        #expect(sheet.isSubmitted && sheet.submission.unfilled == 0)
        #expect(outcome.skippedTaskIDs.isEmpty)
        // QuickRecognizers read 12 bar and the pair A = 1: the scripted model fills those.
        for task in sheet.list.tasks {
            let answer = try #require(outcome.filledAnswers[task.taskID])
            switch task.answerType {
            case .number: #expect(answer == (task.imageID.hasPrefix("chart") ? "1" : "12"), "\(task.question)")
            case .yesNo: #expect(answer == "yes" || answer == "no")
            case .text: #expect(answer == "A")
            }
        }
        await server.stop()

        let comparison = ScriptedToolCallingModel.comparison(in: "照片中壓力錶的讀數是否小於 60 psi？請填 yes 或 no。")
        #expect(comparison?.0 == "<" && comparison?.1 == 60)

        // GAUGE_STUB=error: the model fails and the agent reports it.
        let (server2, client2) = try await connect()
        let failed = await TaskAgent(model: ScriptedToolCallingModel(behavior: .failing), client: client2).run()
        if case .failed = failed.reason {
            #expect(failed.steps == 1)
        } else {
            Issue.record("expected .failed, got \(failed.reason)")
        }
        await server2.stop()
    }

    @Test func returnsBrokenJSONToTheModelAndContinuesAfterTheRetry() async throws {
        let (server, client) = try await connect()
        let model = ScriptedModel { messages in
            // Step 1: broken arguments. Step 2: markup the model implementation could not parse.
            switch messages.filter({ $0.role == .assistant }).count {
            case 0:
                return ModelResponse(toolCalls: [AgentToolCall(name: "get_today_tasks", argumentsJSON: "{\"x\": ")])
            case 1: return ModelResponse(malformedToolCalls: ["<tool_call>{name: get_today_tasks</tool_call>"])
            default: return wellBehavedStep(messages)
            }
        }
        let log = EventLog()
        let outcome = await TaskAgent(model: model, client: client).run { log.append($0) }

        #expect(outcome.reason == .submitted)
        let received = await model.received
        // After step 1 the model saw a tool message explaining the bad JSON.
        let afterFirst = try #require(received.dropFirst().first?.last)
        #expect(afterFirst.role == .tool)
        #expect(afterFirst.toolName == "get_today_tasks")
        #expect(afterFirst.content.contains("JSON"))
        let afterSecond = try #require(received.dropFirst(2).first?.last)
        #expect(afterSecond.role == .tool)
        #expect(afterSecond.content.contains("<tool_call>{name: get_today_tasks</tool_call>"))
        let errors = log.all.compactMap { if case .error(let step, _) = $0 { step } else { nil } }
        #expect(errors == [1, 2])
        #expect(try #require(await server.taskSheet).isSubmitted)
        await server.stop()
    }

    @Test func stopsAtTheStepLimit() async throws {
        let (server, client) = try await connect()
        let model = ScriptedModel { _ in
            ModelResponse(toolCalls: [
                AgentToolCall(name: "compare_value", argumentsJSON: #"{"value": 1, "operator": ">", "threshold": 0}"#)
            ])
        }
        let log = EventLog()
        let outcome = await TaskAgent(model: model, client: client).run { log.append($0) }

        #expect(TaskAgent.defaultMaxSteps == 40)
        #expect(outcome.reason == .stepLimit)
        #expect(outcome.steps == 40)
        #expect(await model.calls == 40)
        #expect(log.all.last == .finished(outcome))
        #expect(await server.taskSheet == nil)
        await server.stop()
    }

    @Test func stopsWhenCancelled() async throws {
        let (server, client) = try await connect()
        let (reachedStep3, signal) = AsyncStream.makeStream(of: Void.self)
        let model = ScriptedModel { messages in
            if messages.filter({ $0.role == .assistant }).count == 2 {
                signal.yield()
                try await Task.sleep(for: .seconds(600))
            }
            return wellBehavedStep(messages)
        }
        let log = EventLog()
        let agent = TaskAgent(model: model, client: client)
        let run = Task { await agent.run { log.append($0) } }
        for await _ in reachedStep3 { break }
        run.cancel()
        let outcome = await run.value

        #expect(outcome.reason == .cancelled)
        #expect(outcome.steps == 3)
        #expect(await model.calls == 3)
        #expect(log.all.last == .finished(outcome))
        #expect(try #require(await server.taskSheet).isSubmitted == false)
        await server.stop()
    }

    @Test func skipsATaskAfterThreeConsecutiveFailures() async throws {
        let (server, client) = try await connect()
        let model = ScriptedModel { messages in
            let list = tasks(in: messages)
            guard let first = list.first else {
                return ModelResponse(toolCalls: [AgentToolCall(name: "get_today_tasks")])
            }
            let attempts = messages.filter { message in
                message.role == .assistant && message.toolCalls.contains { $0.argumentsJSON.contains(first.taskID) }
            }.count
            // Four bad answers to the first task (the fourth is refused), then submit.
            if attempts < 4 {
                return ModelResponse(toolCalls: [
                    AgentToolCall(name: "fill_task_answer", argumentsJSON: json(["task_id": first.taskID, "answer": "大約十二"]))
                ])
            }
            return ModelResponse(toolCalls: [AgentToolCall(name: "submit_task_list")])
        }
        let log = EventLog()
        let outcome = await TaskAgent(model: model, client: client).run { log.append($0) }

        let sheet = try #require(await server.taskSheet)
        let first = try #require(sheet.list.tasks.first)
        #expect(outcome.reason == .submitted)
        #expect(outcome.skippedTaskIDs == [first.taskID])
        #expect(log.all.contains(.taskSkipped(step: 4, taskID: first.taskID)))
        let received = await model.received
        #expect(received[4].contains { $0.role == .user && $0.content.contains("\(first.taskID) 連續失敗 3 次") })
        // The fourth attempt was refused without calling the server.
        let refusal = try #require(received[5].last)
        #expect(refusal.content.contains("已跳過"))
        #expect(outcome.filledAnswers.isEmpty)
        #expect(sheet.submission.filled == 0)
        await server.stop()
    }

    @Test func aRepeatedCallIsAnsweredWithoutTheToolAndEventuallySkipped() async throws {
        let (server, client) = try await connect()
        let model = ScriptedModel { messages in
            let list = tasks(in: messages)
            guard let first = list.first else {
                return ModelResponse(toolCalls: [AgentToolCall(name: "get_today_tasks")])
            }
            // Reads the first photo again and again, as Qwen3.5 0.8B did.
            let reads = messages.filter { $0.role == .assistant && !$0.toolCalls.isEmpty }.count - 1
            if reads < 5 {
                return ModelResponse(toolCalls: [
                    AgentToolCall(
                        name: readingTool(for: first.imageID), argumentsJSON: json(["image_id": first.imageID]))
                ])
            }
            return ModelResponse(toolCalls: [AgentToolCall(name: "submit_task_list")])
        }
        let log = EventLog()
        let outcome = await TaskAgent(model: model, client: client).run { log.append($0) }

        let sheet = try #require(await server.taskSheet)
        let first = try #require(sheet.list.tasks.first)
        let received = await model.received
        // The second read is answered with the first one's result and a hint to fill the task.
        let repeated = try #require(received[3].last)
        #expect(repeated.role == .tool && repeated.content.contains("和上一次完全一樣"))
        #expect(repeated.content.contains("fill_task_answer(task_id: \"\(first.taskID)\""))
        // Repeats 2 to 4 are three failures in a row, so the task is skipped.
        #expect(outcome.skippedTaskIDs == [first.taskID])
        #expect(outcome.reason == .submitted)
        await server.stop()
    }

    @Test func reportsUnknownToolsAndPlainTextToTheModel() async throws {
        let (server, client) = try await connect()
        let model = ScriptedModel { messages in
            switch messages.filter({ $0.role == .assistant }).count {
            case 0: return ModelResponse(text: "我先想一下。")
            case 1: return ModelResponse(toolCalls: [AgentToolCall(name: "read_gauge")])
            default: return wellBehavedStep(messages)
            }
        }
        let outcome = await TaskAgent(model: model, client: client).run()
        #expect(outcome.reason == .submitted)
        let received = await model.received
        #expect(received[1].last?.role == .user)
        #expect(received[1].last?.content.contains("submit_task_list") == true)
        #expect(received[2].last?.content.contains("沒有工具 read_gauge") == true)
        await server.stop()
    }
}
