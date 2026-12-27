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
    /// `TEST_RUNNER_GAUGE_AGENT_REPORT=/tmp/x.txt` saves every step.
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
        let outcome = await TaskAgent(model: recorder, client: client).run { log.append($0) }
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
