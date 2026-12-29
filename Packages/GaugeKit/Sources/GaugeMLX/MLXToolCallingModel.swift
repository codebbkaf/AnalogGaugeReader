import Foundation
import GaugeMCP
import MLX
import MLXLMCommon

/// Lets one of the bundled Qwen models drive `TaskAgent`: the conversation and the tool
/// definitions go through the model's own chat template (`tools`), and the tool calls it writes
/// are parsed by `ToolCallOutputParser`.
///
/// Only text is sent to the model; the MCP tools read the photos. The model is loaded on first
/// use through a `VisionModelService`, and `unload()` frees it the same way.
///
/// Does not work in the iOS Simulator (MLX needs Metal features it lacks); use
/// `ScriptedToolCallingModel` there.
public struct MLXToolCallingModel: ToolCallingModel {
    /// The bundled models that can call tools, by folder name.
    public enum Model: String, Sendable, CaseIterable {
        case qwen3VL2B = "Qwen3-VL-2B-Instruct-4bit"
        case qwen35_08B = "Qwen3.5-0.8B-4bit"

        public var displayName: String {
            switch self {
            case .qwen3VL2B: "Qwen3-VL 2B"
            case .qwen35_08B: "Qwen3.5 0.8B"
            }
        }
    }

    /// Statistics of the most recent generation, for measurements.
    public struct Generation: Sendable, Equatable {
        /// The decoded output, before parsing (special tokens skipped).
        public let rawText: String
        public let promptTokenCount: Int
        public let generatedTokenCount: Int
        public let reachedTokenLimit: Bool
        /// The prompt as the model saw it after the chat template, special tokens included.
        public let renderedPrompt: String
        /// Wall time of the generation, prompt processing included.
        public let duration: Duration
    }

    public let service: VisionModelService
    /// Upper limit of generated tokens per step. One tool call needs about 30-60.
    public var maxTokens: Int
    private let lastGeneration = GenerationBox()

    public init(service: VisionModelService, maxTokens: Int = 384) {
        precondition(maxTokens > 0)
        self.service = service
        self.maxTokens = maxTokens
    }

    public init(modelDirectory: URL, maxTokens: Int = 384) {
        self.init(service: VisionModelService(modelDirectory: modelDirectory), maxTokens: maxTokens)
    }

    public func load() async throws { try await service.load() }

    /// Cancels a running generation and frees the model's memory (`VisionModelService.unload`).
    public func unload() async { await service.unload() }

    /// The statistics of the last `generate` that finished.
    public var lastGenerationInfo: Generation? { lastGeneration.value }

    public func generate(messages: [AgentMessage], tools: [AgentToolDefinition]) async throws -> ModelResponse {
        let rawMessages = Self.templateMessages(messages)
        let specs = Self.toolSpecs(tools)
        let maxTokens = maxTokens
        let generation = try await service.perform { context in
            try await Self.run(messages: rawMessages, tools: specs, maxTokens: maxTokens, in: context)
        }
        lastGeneration.value = generation
        var response = ToolCallOutputParser.parse(generation.rawText, tools: specs)
        response.rawOutput = generation.rawText
        response.renderedPrompt = generation.renderedPrompt
        response.usage = TokenUsage(
            promptTokens: generation.promptTokenCount, generatedTokens: generation.generatedTokenCount,
            duration: generation.duration, reachedTokenLimit: generation.reachedTokenLimit)
        return response
    }

    // MARK: - Chat template input

    /// The messages as dictionaries for the Qwen chat templates: `tool_calls` with the
    /// arguments as an object (Qwen3.5's template iterates over them), `tool` messages with
    /// the tool's `name`.
    static func templateMessages(_ messages: [AgentMessage]) -> [[String: any Sendable]] {
        messages.map { message in
            var raw: [String: any Sendable] = ["role": message.role.rawValue, "content": message.content]
            if message.role == .assistant, !message.toolCalls.isEmpty {
                raw["tool_calls"] = message.toolCalls.map { call -> [String: any Sendable] in
                    [
                        "type": "function",
                        "function": [
                            "name": call.name, "arguments": templateArguments(call.argumentsJSON),
                        ] as [String: any Sendable],
                    ]
                }
            }
            if message.role == .tool, let name = message.toolName {
                raw["name"] = name
            }
            return raw
        }
    }

    /// The arguments as an object. Broken JSON is kept as text under `arguments`, because the
    /// templates need an object.
    static func templateArguments(_ json: String) -> [String: any Sendable] {
        let text = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return [:] }
        guard let object = try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)) else {
            return ["arguments": json]
        }
        return object.mapValues(templateValue)
    }

    /// The `functionJSON` of each tool as a dictionary of plain Swift values.
    static func toolSpecs(_ tools: [AgentToolDefinition]) -> [ToolSpec] {
        tools.compactMap { tool in
            guard
                let object = try? JSONDecoder().decode(
                    [String: JSONValue].self, from: Data(tool.functionJSON.utf8))
            else { return nil }
            return object.mapValues(templateValue)
        }
    }

    /// Plain Swift values for swift-jinja: `null` must be `Optional.none`, not `NSNull`.
    static func templateValue(_ value: JSONValue) -> any Sendable {
        switch value {
        case .null: (any Sendable)?.none
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .array(let values): values.map(templateValue)
        case .object(let values): values.mapValues(templateValue)
        }
    }

    // MARK: - Generation

    private static func run(
        messages: [[String: any Sendable]], tools: [ToolSpec], maxTokens: Int, in context: ModelContext
    ) async throws -> Generation {
        let start = ContinuousClock.now
        var input = UserInput(prompt: "")
        input.prompt = .messages(messages)
        input.tools = tools.isEmpty ? nil : tools
        // Qwen3.5: an empty <think></think> block instead of reasoning. Qwen3-VL ignores it.
        input.additionalContext = ["enable_thinking": false]
        let prepared = try await context.processor.prepare(input: input)
        try Task.checkCancellation()
        // The exact text the model gets, for the app's log (a few thousand tokens: cheap to decode).
        let renderedPrompt = context.tokenizer.decode(
            tokenIds: prepared.text.tokens.asArray(Int.self), skipSpecialTokens: false)

        let (stream, generation) = try generateTokensTask(
            input: prepared,
            parameters: GenerateParameters(maxTokens: maxTokens, temperature: 0),
            context: context)
        var tokens: [Int] = []
        var info: GenerateCompletionInfo?
        for await event in stream {
            switch event {
            case .token(let token): tokens.append(token)
            case .info(let completion): info = completion
            }
        }
        // Cancelling ends the stream at once, while the GPU may still be using the model.
        await generation.value
        try Task.checkCancellation()

        return Generation(
            // <tool_call> and <think> are not special tokens in either tokenizer, so they stay.
            rawText: context.tokenizer.decode(tokenIds: tokens, skipSpecialTokens: true),
            promptTokenCount: prepared.text.tokens.size,
            generatedTokenCount: tokens.count,
            reachedTokenLimit: info?.stopReason == .length,
            renderedPrompt: renderedPrompt,
            duration: ContinuousClock.now - start)
    }
}

/// Holds the last generation's statistics; `MLXToolCallingModel` is a struct shared across tasks.
private final class GenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: MLXToolCallingModel.Generation?

    var value: MLXToolCallingModel.Generation? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

// MARK: - Output parsing

/// Turns a Qwen model's output into a `ModelResponse`.
///
/// Formats: Qwen3-VL writes `<tool_call>{"name": ..., "arguments": {...}}</tool_call>`, Qwen3.5
/// `<tool_call><function=name><parameter=key>value</parameter></function></tool_call>` (and
/// sometimes the JSON form). Each block is parsed by mlx-swift-lm's built-in
/// `ToolCallFormat.qwen35` parser, which accepts both; parameter values are typed with the tool
/// schemas. A block it rejects is still passed on, so that `TaskAgent` can tell the model what
/// was wrong: as a call with its raw arguments when a name can be found, otherwise in
/// `malformedToolCalls`. `<think>…</think>` content is removed and never used.
public enum ToolCallOutputParser {
    public static func parse(_ output: String, tools: [ToolSpec]? = nil) -> ModelResponse {
        var rest = Substring(removingThinking(from: output))
        var text = ""
        var calls: [AgentToolCall] = []
        var malformed: [String] = []

        while let start = nextBlockStart(in: rest) {
            text += rest[..<start.range.lowerBound]
            let afterStart = rest[start.range.upperBound...]
            let body: Substring
            if let end = afterStart.range(of: start.endTag) {
                body = afterStart[..<end.lowerBound]
                rest = afterStart[end.upperBound...]
            } else {
                // Cut off at the token limit or end of generation: use what is there.
                body = afterStart
                rest = ""
            }
            let block = start.isBareFunction ? "<function=" + body + "</function>" : String(body)
            switch call(in: block, tools: tools) {
            case .some(let call): calls.append(call)
            case nil: malformed.append(start.isBareFunction ? block : "<tool_call>" + block + "</tool_call>")
            }
        }
        text += rest
        return ModelResponse(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines), toolCalls: calls,
            malformedToolCalls: malformed)
    }

    /// Removes `<think>…</think>` blocks, a stray `</think>` with everything before it, and an
    /// unclosed `<think>` with everything after it.
    static func removingThinking(from output: String) -> String {
        var text = output
        if let close = text.range(of: "</think>", options: .backwards),
            text.range(of: "<think>", range: text.startIndex..<close.lowerBound) == nil
        {
            text = String(text[close.upperBound...])
        }
        while let open = text.range(of: "<think>") {
            if let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                text.removeSubrange(open.lowerBound..<text.endIndex)
            }
        }
        return text
    }

    private struct BlockStart {
        let range: Range<Substring.Index>
        let endTag: String
        /// `<function=…>` written without the `<tool_call>` frame.
        let isBareFunction: Bool
    }

    private static func nextBlockStart(in text: Substring) -> BlockStart? {
        let framed = text.range(of: "<tool_call>")
        let bare = text.range(of: "<function=")
        switch (framed, bare) {
        case (let framed?, let bare?) where bare.lowerBound < framed.lowerBound:
            return BlockStart(range: bare, endTag: "</function>", isBareFunction: true)
        case (let framed?, _):
            return BlockStart(range: framed, endTag: "</tool_call>", isBareFunction: false)
        case (nil, let bare?):
            return BlockStart(range: bare, endTag: "</function>", isBareFunction: true)
        case (nil, nil):
            return nil
        }
    }

    private static func call(in block: String, tools: [ToolSpec]?) -> AgentToolCall? {
        let parser = ToolCallFormat.qwen35.createParser()
        let framed = "<tool_call>\n" + block.trimmingCharacters(in: .whitespacesAndNewlines) + "\n</tool_call>"
        // With the schemas first (typed values); without them for names the tools do not
        // declare, so that TaskAgent can answer "unknown tool".
        if let parsed = parser.parse(content: framed, tools: tools) ?? parser.parse(content: framed, tools: nil) {
            return AgentToolCall(name: parsed.function.name, argumentsJSON: json(parsed.function.arguments))
        }
        guard let name = looseName(in: block) else { return nil }
        return AgentToolCall(name: name, argumentsJSON: looseArguments(in: block))
    }

    private static func json(_ arguments: [String: JSONValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(arguments)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The function name of a block the built-in parser rejected.
    private static func looseName(in block: String) -> String? {
        if let match = block.firstMatch(of: /<function=([^>\s]+)>/) {
            return String(match.1)
        }
        if let match = block.firstMatch(of: /"name"\s*:\s*"([^"]+)"/) {
            return String(match.1)
        }
        return nil
    }

    /// The arguments of a rejected block as written (usually not valid JSON, which is the point:
    /// `TaskAgent` reports it to the model).
    private static func looseArguments(in block: String) -> String {
        let trimmed = block.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = trimmed.firstMatch(of: /"(?:arguments|parameters)"\s*:\s*/) {
            var arguments = String(trimmed[match.range.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Drop the closing brace of the outer object.
            if arguments.hasSuffix("}") { arguments.removeLast() }
            return arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }
}
