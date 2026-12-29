import Foundation

/// Turns `AgentEvent`s into console text, so a run can be followed step by step in Xcode's
/// console: what the model was given, what it wrote, which MCP tool ran and what came back.
///
/// The full prompt (after the chat template, tool definitions included) is printed at step 1.
/// Later steps print only the messages added since the step before, because the model gets the
/// whole conversation again each step; set `fullPromptEveryStep` to print it every time.
public struct AgentConsoleLog: Sendable {
    public var fullPromptEveryStep: Bool
    /// Longer texts are cut to this many characters (`nil`: never cut).
    public var maxTextLength: Int?

    public init(fullPromptEveryStep: Bool = false, maxTextLength: Int? = nil) {
        self.fullPromptEveryStep = fullPromptEveryStep
        self.maxTextLength = maxTextLength
    }

    public static let prefix = "[今日任務]"

    /// The text for one event, or `nil` for events that add nothing to the log.
    public func text(for event: AgentEvent) -> String? {
        let p = Self.prefix
        switch event {
        case .modelInput(let step, let newMessages, let total):
            var lines = ["\(p) ── 第 \(step) 步 step \(step)：送給模型 \(total) 則訊息，其中新增 \(newMessages.count) 則 ──"]
            for message in newMessages {
                lines.append("\(p)   [\(label(of: message))] \(cut(message.content))")
                for call in message.toolCalls {
                    lines.append("\(p)     ↳ tool_call \(call.name) \(cut(call.argumentsJSON))")
                }
            }
            return lines.joined(separator: "\n")
        case .modelGeneration(let step, let raw, let prompt, let usage):
            var lines: [String] = []
            if let prompt, step == 1 || fullPromptEveryStep {
                lines.append("\(p)   ▼ 第 \(step) 步實際送給模型的 prompt（chat template 之後）rendered prompt:")
                lines.append(prompt)
                lines.append("\(p)   ▲ prompt 結束 end of prompt")
            }
            if let usage {
                var text = "\(p)   token：輸入 prompt \(usage.promptTokens)，輸出 generated \(usage.generatedTokens)"
                if let duration = usage.duration {
                    let seconds = Self.seconds(duration)
                    text += String(format: "，%.2f 秒", seconds)
                    if seconds > 0, usage.generatedTokens > 0 {
                        text += String(format: "（%.1f token/s）", Double(usage.generatedTokens) / seconds)
                    }
                }
                if usage.reachedTokenLimit { text += "，⚠️ 到達輸出上限，可能被截斷 cut off at the token limit" }
                lines.append(text)
            }
            if let raw {
                lines.append("\(p)   模型原始輸出 raw output:\n\(cut(raw))")
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        case .modelOutput:
            // The raw output above already contains the text.
            return nil
        case .toolCall(let step, let name, let arguments):
            return "\(p)   → [\(step)] MCP tools/call \(name) \(arguments)"
        case .toolResult(let step, let name, let result, let isError):
            return "\(p)   ← [\(step)] \(isError ? "❌ 錯誤 error" : "結果 result") \(name): \(cut(result))"
        case .answerFilled(let step, let taskID, let answer):
            return "\(p)   ✏️ [\(step)] 填答 filled \(taskID) = \(answer)"
        case .taskSkipped(let step, let taskID):
            return "\(p)   ⏭ [\(step)] 跳過 skipped \(taskID)（連續失敗）"
        case .error(let step, let message):
            return "\(p)   ⚠️ [\(step)] 代理流程提示 agent: \(cut(message))"
        case .finished(let outcome):
            return """
                \(p) ══ 結束 finished：\(outcome.reason)，\(outcome.steps) 步，\
                填了 \(outcome.filledAnswers.count) 題，跳過 \(outcome.skippedTaskIDs) ══
                """
        }
    }

    private func label(of message: AgentMessage) -> String {
        if message.role == .tool, let name = message.toolName { return "tool \(name)" }
        return message.role.rawValue
    }

    private func cut(_ text: String) -> String {
        guard let maxTextLength, text.count > maxTextLength else { return text }
        return text.prefix(maxTextLength) + "…（共 \(text.count) 字）"
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
