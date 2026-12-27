import CoreML
import Foundation
import GaugeCore
import GaugeMCP
import MLX
import MLXLMCommon
import Testing

@testable import GaugeMLX

private let repository = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../..").standardized
private let models = repository.appending(path: "ModelAssets")

private func folder(_ model: MLXToolCallingModel.Model) -> URL {
    models.appending(path: model.rawValue)
}

private func hasWeights(_ model: MLXToolCallingModel.Model) -> Bool {
    FileManager.default.fileExists(atPath: folder(model).appending(path: "model.safetensors").path)
}

/// The tools exactly as `TaskAgent` gives them to a model.
private let agentTools = TaskAgent.definitions(of: GaugeMCPServer.tools)
private let toolSpecs = MLXToolCallingModel.toolSpecs(agentTools)

/// Parsing of model output; needs no model.
@Suite struct ToolCallOutputParserTests {
    @Test func parsesTheQwen3VLJSONForm() {
        let output = """
            讀取第一張。
            <tool_call>
            {"name": "read_analog_gauge", "arguments": {"image_id": "gauge-05"}}
            </tool_call>
            """
        let response = ToolCallOutputParser.parse(output, tools: toolSpecs)
        #expect(response.text == "讀取第一張。")
        #expect(response.toolCalls == [AgentToolCall(name: "read_analog_gauge", argumentsJSON: #"{"image_id":"gauge-05"}"#)])
        #expect(response.malformedToolCalls.isEmpty)
    }

    @Test func parsesTheQwen35XMLFormWithTypedValues() {
        let output = """
            <tool_call>
            <function=compare_value>
            <parameter=value>
            6.5
            </parameter>
            <parameter=operator>
            >
            </parameter>
            <parameter=threshold>
            6
            </parameter>
            </function>
            </tool_call>
            """
        let response = ToolCallOutputParser.parse(output, tools: toolSpecs)
        #expect(response.text.isEmpty)
        let call = try! #require(response.toolCalls.first)
        #expect(call.name == "compare_value")
        let arguments = try! JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8)) as! [String: Any]
        // The schema says number, so the values are numbers, not text.
        #expect(arguments["value"] as? Double == 6.5)
        #expect(arguments["threshold"] as? Double == 6)
        #expect(arguments["operator"] as? String == ">")
    }

    @Test func parsesSeveralCallsAndBareFunctionBlocks() {
        let output = """
            <tool_call>{"name": "get_today_tasks", "arguments": {}}</tool_call>
            <tool_call>
            <function=read_seven_segment>
            <parameter=image_id>
            sevenseg-09
            </parameter>
            </function>
            </tool_call>
            <function=submit_task_list>
            </function>
            """
        let response = ToolCallOutputParser.parse(output, tools: toolSpecs)
        #expect(response.toolCalls.map(\.name) == ["get_today_tasks", "read_seven_segment", "submit_task_list"])
        #expect(response.toolCalls[1].argumentsJSON == #"{"image_id":"sevenseg-09"}"#)
        #expect(response.toolCalls[2].argumentsJSON == "{}")
        #expect(response.text.isEmpty)
    }

    @Test func removesThinking() {
        let output = """
            <think>
            The user wants <tool_call>{"name": "submit_task_list"}</tool_call> maybe.
            </think>

            <tool_call>{"name": "get_today_tasks", "arguments": {}}</tool_call>
            """
        let response = ToolCallOutputParser.parse(output, tools: toolSpecs)
        #expect(response.toolCalls.map(\.name) == ["get_today_tasks"])
        #expect(response.text.isEmpty)
        // The template already opened the block: only the closing tag is in the output.
        #expect(ToolCallOutputParser.removingThinking(from: "reasoning\n</think>\n\nok") == "\n\nok")
        // Cut off while thinking: nothing of it is an answer.
        #expect(ToolCallOutputParser.removingThinking(from: "a <think> b") == "a ")
    }

    @Test func passesBrokenCallsOnForTheAgentToReport() {
        // Broken JSON with a name: passed as a call with the raw arguments, which TaskAgent rejects.
        let broken = ToolCallOutputParser.parse(
            #"<tool_call>{"name": "fill_task_answer", "arguments": {"task_id": "task-1", "answer": }}</tool_call>"#,
            tools: toolSpecs)
        let call = try! #require(broken.toolCalls.first)
        #expect(call.name == "fill_task_answer")
        #expect(call.argumentsJSON == #"{"task_id": "task-1", "answer": }"#)
        #expect((try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) == nil)

        // An undeclared tool keeps its name, so that the agent can say "unknown tool".
        let unknown = ToolCallOutputParser.parse(
            #"<tool_call>{"name": "read_gauge", "arguments": {"image_id": "gauge-01"}}</tool_call>"#,
            tools: toolSpecs)
        #expect(unknown.toolCalls == [AgentToolCall(name: "read_gauge", argumentsJSON: #"{"image_id":"gauge-01"}"#)])

        // No name at all: malformed markup, as written.
        let nameless = ToolCallOutputParser.parse("<tool_call>{name: get_today_tasks</tool_call>", tools: toolSpecs)
        #expect(nameless.toolCalls.isEmpty)
        #expect(nameless.malformedToolCalls == ["<tool_call>{name: get_today_tasks</tool_call>"])
    }

    @Test func usesAnUnterminatedCallAtTheEnd() {
        let response = ToolCallOutputParser.parse(
            #"<tool_call>{"name": "read_chart_or_table", "arguments": {"image_id": "chart-09"}}"#, tools: toolSpecs)
        #expect(response.toolCalls == [AgentToolCall(name: "read_chart_or_table", argumentsJSON: #"{"image_id":"chart-09"}"#)])
    }

    @Test func plainTextHasNoCalls() {
        let response = ToolCallOutputParser.parse("我無法讀取這張照片。", tools: toolSpecs)
        #expect(response == ModelResponse(text: "我無法讀取這張照片。"))
    }
}

/// The chat template input: tokenizers only, no weights.
@Suite struct ToolCallingTemplateTests {
    private let conversation: [AgentMessage] = [
        AgentMessage(role: .system, content: TaskAgent.systemPrompt),
        AgentMessage(role: .user, content: TaskAgent.startMessage),
        AgentMessage(role: .assistant, content: "", toolCalls: [AgentToolCall(name: "get_today_tasks")]),
        AgentMessage(role: .tool, content: #"{"date":"2026-12-27","tasks":[]}"#, toolName: "get_today_tasks"),
        AgentMessage(
            role: .assistant, content: "讀取",
            toolCalls: [AgentToolCall(name: "read_analog_gauge", argumentsJSON: #"{"image_id": "gauge-05"}"#)]),
        AgentMessage(role: .tool, content: #"{"status":"value","value":44.6}"#, toolName: "read_analog_gauge"),
    ]

    private func prompt(_ model: MLXToolCallingModel.Model) async throws -> String {
        let tokenizer = try await LocalTokenizerLoader().load(from: folder(model))
        let tokens = try tokenizer.applyChatTemplate(
            messages: MLXToolCallingModel.templateMessages(conversation), tools: toolSpecs,
            additionalContext: ["enable_thinking": false])
        return tokenizer.decode(tokenIds: tokens, skipSpecialTokens: false)
    }

    @Test(arguments: MLXToolCallingModel.Model.allCases)
    func rendersToolsCallsAndResults(_ model: MLXToolCallingModel.Model) async throws {
        try #require(FileManager.default.fileExists(atPath: folder(model).appending(path: "tokenizer.json").path))
        let text = try await prompt(model)
        #expect(text.contains("<tools>"))
        for tool in GaugeToolName.allCases { #expect(text.contains("\"\(tool.rawValue)\"")) }
        #expect(text.contains("讀取"))
        #expect(text.contains("<tool_response>\n{\"status\":\"value\",\"value\":44.6}\n</tool_response>"))
        #expect(text.contains("gauge-05"))
        #expect(text.hasSuffix("<|im_start|>assistant\n") || text.hasSuffix("<think>\n\n</think>\n\n"))
        switch model {
        case .qwen3VL2B:
            #expect(text.contains(#"<tool_call>"#) && text.contains(#""name": "read_analog_gauge""#))
        case .qwen35_08B:
            #expect(text.contains("<function=read_analog_gauge>\n<parameter=image_id>\ngauge-05\n</parameter>"))
            // Thinking off: the generation prompt ends with an empty block.
            #expect(text.hasSuffix("<|im_start|>assistant\n<think>\n\n</think>\n\n"))
        }
        print("[template] \(model.rawValue): \(text.count) characters")
    }

    @Test func brokenArgumentsStayAnObjectForTheTemplate() {
        #expect(MLXToolCallingModel.templateArguments("").isEmpty)
        #expect(MLXToolCallingModel.templateArguments("{bad")["arguments"] as? String == "{bad")
        #expect(MLXToolCallingModel.templateArguments(#"{"n": 2}"#)["n"] as? Int == 2)
    }
}

/// The scripted model the Simulator uses (the GAUGE_STUB approach).
@Suite struct ScriptedToolCallingModelTests {
    @Test func stubValuesChooseTheBehavior() {
        #expect(ScriptedToolCallingModel.behavior(forStub: nil) == .wellBehaved)
        #expect(ScriptedToolCallingModel.behavior(forStub: "error") == .failing)
        #expect(ScriptedToolCallingModel.behavior(forStub: "unclear") == .textOnly)
    }
}

// MARK: - Real models

private actor CompiledSevenSegmentModel {
    static let shared = CompiledSevenSegmentModel()
    private var url: URL?

    func url() async throws -> URL {
        if let url { return url }
        let compiled = try await MLModel.compileModel(
            at: models.appending(path: "SevenSegment/SevenSegmentDetector.mlpackage"))
        url = compiled
        return compiled
    }
}

private final class AgentLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ event: AgentEvent) {
        let line: String? =
            switch event {
            case .modelOutput(let step, let text): text.isEmpty ? nil : "  [\(step)] text: \(text.prefix(160))"
            case .toolCall(let step, let name, let arguments): "  [\(step)] call \(name) \(arguments)"
            case .toolResult(let step, let name, let result, let isError):
                "  [\(step)] \(isError ? "ERROR " : "")result \(name): \(result.prefix(160))"
            case .answerFilled(let step, let taskID, let answer): "  [\(step)] filled \(taskID) = \(answer)"
            case .taskSkipped(let step, let taskID): "  [\(step)] skipped \(taskID)"
            case .error(let step, let message): "  [\(step)] agent error: \(message.prefix(160))"
            case .finished(let outcome): "  finished: \(outcome.reason), \(outcome.steps) steps"
            case .modelInput: nil
            case .modelGeneration(let step, _, _, let usage):
                usage.map { "  [\(step)] tokens: prompt \($0.promptTokens), generated \($0.generatedTokens)" }
            }
        if let line { lock.withLock { lines.append(line) } }
    }

    var text: String { lock.withLock { lines.joined(separator: "\n") } }
}

/// Passes generations through and keeps each raw output, to see the format the model used.
private final class RecordingModel: ToolCallingModel, @unchecked Sendable {
    let model: MLXToolCallingModel
    private let lock = NSLock()
    private var outputs: [String] = []

    init(_ model: MLXToolCallingModel) { self.model = model }

    func generate(messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> ModelResponse {
        let response = try await model.generate(messages: messages, tools: tools)
        let raw = model.lastGenerationInfo?.rawText ?? ""
        lock.withLock { outputs.append(raw) }
        return response
    }

    var rawOutputs: [String] { lock.withLock { outputs } }
}

extension VisionModelIntegrationTests {
    /// One fixed-seed task list per model, with the real MCP server and the real Core ML /
    /// Vision recognizers. The list must be submitted; the accuracy is printed, not required.
    /// `TEST_RUNNER_GAUGE_AGENT_REPORT=/tmp/x.txt` saves every step;
    /// `TEST_RUNNER_GAUGE_AGENT_CONSOLE=1` prints the app's console log (prompt, raw output, tokens).
    @Test(arguments: MLXToolCallingModel.Model.allCases)
    func completesATaskListWithTheRealModel(_ kind: MLXToolCallingModel.Model) async throws {
        try #require(hasWeights(kind), "Run scripts/download_model.sh")
        let catalogFolder = repository.appending(path: "AnalogGaugeReader/SimulationImages")
        let tasks = TaskListService(catalog: try SimulationCatalog.load(from: catalogFolder), seed: 3, delay: 0...0)
        let server = GaugeMCPServer(
            images: try GaugeImageLibrary(catalogFolder: catalogFolder),
            recognizers: CoreMLGaugeRecognizers(
                needleModelFolder: models.appending(path: "NeedleModels"),
                sevenSegmentModel: try await CompiledSevenSegmentModel.shared.url()),
            tasks: tasks)
        let client = try await server.connect(clientName: "mlx-agent-test")

        let model = MLXToolCallingModel(modelDirectory: folder(kind))
        let before = Memory.activeMemory
        let log = AgentLog()
        let start = ContinuousClock.now
        let recorder = RecordingModel(model)
        // TEST_RUNNER_GAUGE_AGENT_CONSOLE=1 prints the same step log as the app's console.
        let console = ProcessInfo.processInfo.environment["GAUGE_AGENT_CONSOLE"] == "1" ? AgentConsoleLog() : nil
        let outcome = await TaskAgent(model: recorder, client: client).run { event in
            log.append(event)
            if let text = console?.text(for: event) { print(text) }
        }
        let elapsed = ContinuousClock.now - start
        let loadedMemory = Memory.activeMemory - before

        await model.unload()
        let afterUnload = Memory.activeMemory - before

        let sheet = await server.taskSheet
        let score = sheet?.score()
        var report = "[agent] \(kind.displayName): \(outcome.reason), \(outcome.steps) steps, "
        report += "\(elapsed.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))), "
        report += "score \(score?.correct ?? 0)/\(score?.total ?? 0), skipped \(outcome.skippedTaskIDs), "
        report += "memory loaded \(loadedMemory / 1_000_000) MB, after unload \(afterUnload / 1_000_000) MB\n"
        for result in score?.results ?? [] {
            report += "  \(result.task.taskID) \(result.task.imageID) \(result.task.answerType): "
            report += "\(result.answer ?? "-") vs \(result.expected) -> \(result.isCorrect ? "correct" : "wrong")\n"
            report += "    \(result.task.question)\n"
        }
        let raw = recorder.rawOutputs
        let xml = raw.filter { $0.contains("<function=") }.count
        let json = raw.filter { $0.contains("<tool_call>") && !$0.contains("<function=") }.count
        report += "  formats: \(xml) XML <function=>, \(json) JSON <tool_call>, "
        report += "\(raw.count - xml - json) other, \(raw.filter { $0.contains("<think>") || $0.contains("</think>") }.count) with think\n"
        report += "  first raw output: \(raw.first ?? "")\n"
        report += log.text + "\n"
        print(report)
        if let path = ProcessInfo.processInfo.environment["GAUGE_AGENT_REPORT"] {
            let url = URL(filePath: path)
            let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            try (existing + report).write(to: url, atomically: true, encoding: .utf8)
        }

        #expect(outcome.reason == .submitted)
        #expect(sheet?.isSubmitted == true)
        // The model's memory is freed after use.
        #expect(afterUnload < 300_000_000, "\(afterUnload) bytes still in use")
        await server.stop()
    }
}

/// Collects every agent event of one run, for the measurement.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [AgentEvent] = []

    func append(_ event: AgentEvent) { lock.withLock { stored.append(event) } }
    var events: [AgentEvent] { lock.withLock { stored } }
}

/// What one measured run produced.
struct AgentRunMeasurement: Sendable {
    var model: String
    var seed: UInt64
    var submitted: Bool
    var reason: String
    var correct: Int
    var total: Int
    var steps: Int
    var seconds: Double
    /// Tool calls whose markup or argument JSON could not be parsed.
    var brokenJSON: Int
    /// Error type -> count (agent errors, tool errors, wrong answers).
    var errors: [String: Int]
    var details: String

    /// The error type of an agent `.error` message, from its fixed opening words.
    static func agentErrorType(_ message: String) -> String {
        if message.hasPrefix("工具呼叫格式錯誤") { return "壞掉的工具呼叫標記 malformed tool-call markup" }
        if message.hasPrefix("參數不是正確的 JSON") { return "參數 JSON 壞掉 broken argument JSON" }
        if message.hasPrefix("沒有收到工具呼叫") { return "只回文字沒有呼叫工具 text without a tool call" }
        if message.hasPrefix("沒有工具") { return "不存在的工具 unknown tool" }
        if message.hasPrefix("任務") && message.contains("已跳過") { return "處理已跳過的任務 call for a skipped task" }
        if message.hasPrefix("模型失敗") { return "模型失敗 model failed" }
        if message.hasPrefix("工具呼叫失敗") { return "工具呼叫失敗 tool call threw" }
        return "其他 other: \(message.prefix(30))"
    }

    static func readingStatus(_ result: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
            let status = object["status"] as? String
        else { return nil }
        return status
    }
}

extension VisionModelIntegrationTests {
    /// Measures both tool-calling models on several task lists (US-013). Opt-in, slow, run in
    /// Release: `TEST_RUNNER_GAUGE_AGENT_MEASURE=all` (or a model folder name), seeds from
    /// `TEST_RUNNER_GAUGE_AGENT_SEEDS` (default `1,2,3,4,5`). Every run is appended to
    /// `TEST_RUNNER_GAUGE_AGENT_MEASURE_REPORT` (if set) as one tab-separated line plus details,
    /// so split runs can be combined.
    @Test func measuresTaskAgents() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let selection = environment["GAUGE_AGENT_MEASURE"] else { return }
        let kinds = MLXToolCallingModel.Model.allCases.filter {
            selection == "all" || selection.split(separator: ",").contains(Substring($0.rawValue))
        }
        let seeds = (environment["GAUGE_AGENT_SEEDS"] ?? "1,2,3,4,5")
            .split(separator: ",").compactMap { UInt64($0.trimmingCharacters(in: .whitespaces)) }
        let catalogFolder = repository.appending(path: "AnalogGaugeReader/SimulationImages")
        let catalog = try SimulationCatalog.load(from: catalogFolder)
        let sevenSegment = try await CompiledSevenSegmentModel.shared.url()

        var runs: [AgentRunMeasurement] = []
        for kind in kinds {
            try #require(hasWeights(kind), "Run scripts/download_model.sh")
            let model = MLXToolCallingModel(modelDirectory: folder(kind))
            for seed in seeds {
                let server = GaugeMCPServer(
                    images: try GaugeImageLibrary(catalogFolder: catalogFolder),
                    recognizers: CoreMLGaugeRecognizers(
                        needleModelFolder: models.appending(path: "NeedleModels"),
                        sevenSegmentModel: sevenSegment),
                    tasks: TaskListService(catalog: catalog, seed: seed, delay: 0...0))
                let client = try await server.connect(clientName: "mlx-agent-measure")
                let log = EventLog()
                let start = ContinuousClock.now
                let outcome = await TaskAgent(model: model, client: client).run { log.append($0) }
                let elapsed = ContinuousClock.now - start
                let score = await server.taskSheet?.score()
                await server.stop()
                runs.append(Self.measurement(
                    kind: kind, seed: seed, outcome: outcome, elapsed: elapsed, score: score, events: log.events))
                let run = runs[runs.count - 1]
                print("[measure] \(run.model) seed \(seed): \(run.reason) \(run.correct)/\(run.total), \(run.steps) steps, \(String(format: "%.1f", run.seconds)) s, broken JSON \(run.brokenJSON)")
                if let path = environment["GAUGE_AGENT_MEASURE_REPORT"] {
                    let url = URL(filePath: path)
                    let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    let errors = run.errors.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                        .joined(separator: "; ")
                    let line = [
                        "RUN", run.model, "\(seed)", run.submitted ? "submitted" : run.reason,
                        "\(run.correct)", "\(run.total)", "\(run.steps)", String(format: "%.1f", run.seconds),
                        "\(run.brokenJSON)", errors,
                    ].joined(separator: "\t")
                    try (existing + line + "\n" + run.details).write(to: url, atomically: true, encoding: .utf8)
                }
            }
            await model.unload()
        }
        #expect(runs.count == kinds.count * seeds.count)
    }

    fileprivate static func measurement(
        kind: MLXToolCallingModel.Model, seed: UInt64, outcome: AgentOutcome, elapsed: Duration,
        score: TaskScore?, events: [AgentEvent]
    ) -> AgentRunMeasurement {
        var errors: [String: Int] = [:]
        var brokenJSON = 0
        var lastAgentError: String?
        var readImages = Set<String>()
        var details = ""
        for event in events {
            switch event {
            case .error(let step, let message):
                let type = AgentRunMeasurement.agentErrorType(message)
                errors[type, default: 0] += 1
                if message.hasPrefix("工具呼叫格式錯誤") || message.hasPrefix("參數不是正確的 JSON") { brokenJSON += 1 }
                lastAgentError = message
                details += "  [\(step)] agent error: \(message.prefix(140))\n"
            case .toolCall(let step, let name, let arguments):
                if name.hasPrefix("read_"),
                    let object = try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any],
                    let image = object["image_id"] as? String
                {
                    readImages.insert(image)
                }
                details += "  [\(step)] call \(name) \(arguments)\n"
            case .toolResult(let step, let name, let result, let isError):
                if isError, result != lastAgentError {
                    errors["工具回傳錯誤 tool error: \(name)", default: 0] += 1
                } else if !isError, let status = AgentRunMeasurement.readingStatus(result),
                    status == "no_reading" || status == "unclear"
                {
                    errors["辨識工具讀不到 reader \(status): \(name)", default: 0] += 1
                }
                lastAgentError = nil
                details += "  [\(step)] \(isError ? "ERROR " : "")result \(name): \(result.prefix(140))\n"
            case .answerFilled(let step, let taskID, let answer):
                details += "  [\(step)] filled \(taskID) = \(answer)\n"
            case .taskSkipped(let step, let taskID):
                errors["跳過任務（連續失敗 3 次）task skipped", default: 0] += 1
                details += "  [\(step)] skipped \(taskID)\n"
            case .modelOutput(let step, let text):
                if !text.isEmpty { details += "  [\(step)] text: \(text.prefix(140))\n" }
            case .finished, .modelInput, .modelGeneration: break
            }
        }
        for result in score?.results ?? [] where !result.isCorrect {
            let type: String
            if result.answer == nil {
                type = "答案錯：沒有填 wrong: unfilled"
            } else if !readImages.contains(result.task.imageID) {
                type = "答案錯：沒呼叫辨識工具就填 wrong: filled without reading its image"
            } else {
                type = "答案錯：有呼叫辨識工具 wrong: filled after reading"
            }
            errors[type, default: 0] += 1
        }
        var header = ""
        for result in score?.results ?? [] {
            header += "  \(result.task.taskID) \(result.task.imageID) \(result.task.answerType): "
            header += "\(result.answer ?? "-") vs \(result.expected) -> \(result.isCorrect ? "correct" : "wrong") | \(result.task.question)\n"
        }
        let reason: String =
            switch outcome.reason {
            case .submitted: "submitted"
            case .stepLimit: "stepLimit"
            case .cancelled: "cancelled"
            case .failed: "failed"
            }
        return AgentRunMeasurement(
            model: kind.displayName, seed: seed, submitted: outcome.reason == .submitted, reason: reason,
            correct: score?.correct ?? 0, total: score?.total ?? 0, steps: outcome.steps,
            seconds: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18,
            brokenJSON: brokenJSON, errors: errors, details: header + details)
    }
}
