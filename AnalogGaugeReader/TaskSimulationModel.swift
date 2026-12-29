import Foundation
import GaugeCore
import GaugeMCP
import Observation
import UIKit

/// One MCP tool call of the agent, as shown in 「MCP 呼叫紀錄」.
struct MCPCallRecord: Identifiable {
    let id: Int
    let step: Int
    let name: String
    let arguments: String
    var result: String?
    var isError = false
    var duration: Duration?
}

/// 今日任務模擬: fetches a list from the simulated API, then lets a built-in model fill it in
/// through the app's MCP server, and scores it at the end.
@MainActor @Observable final class TaskSimulationModel {
    enum Phase: Equatable {
        case idle
        case fetchingTasks
        case loadingModel
        case running
        case finished(AgentStopReason)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .fetchingTasks, .loadingModel, .running: true
            default: false
            }
        }
    }

    /// Tokens used by the language model in the current or latest run.
    struct TokenStats: Equatable {
        /// Sum over every step. Each step sends the whole conversation again, so this grows fast.
        var promptTokens = 0
        var generatedTokens = 0
        /// Prompt length of the latest step: how full the model's context is.
        var lastPromptTokens = 0
        /// Time the model spent generating, summed over every step.
        var generationTime = Duration.zero

        var totalTokens: Int { promptTokens + generatedTokens }

        /// Generated tokens per second of generation time, or nil before any generation.
        var tokensPerSecond: Double? {
            let seconds = Double(generationTime.components.seconds) + Double(generationTime.components.attoseconds) / 1e18
            return seconds > 0 && generatedTokens > 0 ? Double(generatedTokens) / seconds : nil
        }
    }

    struct Summary {
        var correct: Int
        var total: Int
        var duration: Duration
        var steps: Int
        var callCount: Int
    }

    private(set) var phase = Phase.idle
    /// The model of the current or latest run.
    private(set) var agentModel: AgentModel?
    private(set) var tasks: [TodayTask] = []
    /// task_id -> answer, filled live on `fill_task_answer`.
    private(set) var answers: [String: String] = [:]
    private(set) var skipped: Set<String> = []
    /// task_id -> result; set only after the run, so the correct answers stay hidden until then.
    private(set) var results: [String: TaskResult] = [:]
    private(set) var calls: [MCPCallRecord] = []
    private(set) var summary: Summary?
    /// image_id -> thumbnail.
    private(set) var thumbnails: [String: UIImage] = [:]
    /// Errors that the model made (bad JSON, no tool call ...), newest last.
    private(set) var agentMessages: [String] = []
    private(set) var tokens = TokenStats()

    /// The whole run (main actor). Cancelled only before the agent has started.
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The agent, off the main actor. Cancelling it ends the run with `.finished(.cancelled)`.
    @ObservationIgnored private var agentTask: Task<Void, Never>?
    @ObservationIgnored private var isCancelRequested = false
    @ObservationIgnored private var started: [Int: ContinuousClock.Instant] = [:]
    /// Prints each step to the console (Xcode). AGENT_LOG_FULL_PROMPT=1 in the scheme's
    /// environment prints the whole prompt at every step instead of only at step 1.
    @ObservationIgnored private let consoleLog = AgentConsoleLog(
        fullPromptEveryStep: ProcessInfo.processInfo.environment["AGENT_LOG_FULL_PROMPT"] == "1")

    static var catalogFolder: URL? {
        Bundle.main.url(forResource: "SimulationImages", withExtension: nil)
    }

    /// Starts a new run with a new random list. Does nothing while a run is going on.
    func start(with model: AgentModel) {
        guard !phase.isBusy else { return }
        agentModel = model
        tasks = []
        answers = [:]
        skipped = []
        results = [:]
        calls = []
        summary = nil
        agentMessages = []
        tokens = TokenStats()
        started = [:]
        isCancelRequested = false
        phase = .fetchingTasks
        task = Task { await run(model) }
    }

    /// Stops the run; the model is released when the agent has stopped.
    func cancel() {
        guard phase.isBusy else { return }
        isCancelRequested = true
        // Once the agent runs, only the agent is cancelled: cancelling the run task would also end
        // the event stream before the agent's `.finished` event arrives.
        if let agentTask { agentTask.cancel() } else { task?.cancel() }
    }

    private func run(_ agentModel: AgentModel) async {
        let clock = ContinuousClock()
        let start = clock.now
        let server: GaugeMCPServer
        let recognizers: CoreMLGaugeRecognizers
        do {
            guard let folder = Self.catalogFolder else { throw SimulationError.missingImages }
            let catalog = try SimulationCatalog.load(from: folder)
            let bundle = Bundle.main.bundleURL
            recognizers = CoreMLGaugeRecognizers(
                needleModelFolder: bundle.appending(path: "NeedleModels"),
                sevenSegmentModel: bundle.appending(path: "SevenSegmentDetector.mlmodelc"))
            server = GaugeMCPServer(
                images: try GaugeImageLibrary(catalogFolder: folder), recognizers: recognizers,
                // No seed: every run gets a new random list.
                tasks: TaskListService(catalog: catalog))
        } catch {
            phase = .failed("無法準備任務：\(error)")
            return
        }

        // 1. The list from the simulated API. The agent's get_today_tasks returns the same one.
        _ = await server.call(.getTodayTasks, [:])
        guard !isCancelRequested else {
            phase = .finished(.cancelled)
            return
        }
        guard let sheet = await server.taskSheet else {
            phase = .failed("無法取得今日任務。")
            return
        }
        tasks = sheet.list.tasks
        Self.log("════ 今日任務模擬開始：\(agentModel.name)\(agentModel.isDemo ? "（模擬器假模型）" : "") ════")
        for task in sheet.list.tasks {
            Self.log("任務 \(task.taskID)｜\(task.imageID)｜\(task.answerType.rawValue)｜\(task.question)")
        }
        await loadThumbnails(sheet.list.tasks, from: server.images)

        // 2. The model; it loads during its first generation.
        phase = .loadingModel
        let (model, release) = agentModel.make()
        #if targetEnvironment(simulator)
        // The scripted model loads nothing; pause so the demo shows this step like a device does.
        try? await Task.sleep(for: .seconds(1.5))
        #endif
        var outcome: (reason: AgentStopReason, steps: Int)?
        do {
            let client = try await server.connect()
            if isCancelRequested {
                outcome = (.cancelled, 0)
            } else {
                // No suspension between the check above and storing the agent task, so `cancel()`
                // always reaches one of the two.
                let (events, continuation) = AsyncStream.makeStream(of: (AgentEvent, ContinuousClock.Instant).self)
                agentTask = Self.runAgent(TaskAgent(model: model, client: client), into: continuation)
                for await (event, time) in events {
                    handle(event, at: time)
                    if case .finished(let result) = event { outcome = (result.reason, result.steps) }
                }
                agentTask = nil
            }
        } catch {
            phase = .failed("無法連線到 MCP server：\(error)")
        }

        // 3. Release everything, then score.
        await release()
        await server.stop()
        await recognizers.unload()
        if let outcome {
            let score = await server.taskSheet?.score()
            results = Dictionary(uniqueKeysWithValues: (score?.results ?? []).map { ($0.id, $0) })
            summary = Summary(
                correct: score?.correct ?? 0, total: score?.total ?? tasks.count,
                duration: clock.now - start, steps: outcome.steps, callCount: calls.count)
            phase = .finished(outcome.reason)
            for result in score?.results ?? [] {
                Self.log(
                    "評分 \(result.task.taskID) \(result.task.imageID)：填 \(result.answer ?? "（未填）")，"
                        + "正確答案 \(result.expected.displayText) → \(result.isCorrect ? "✓" : "✗")")
            }
            Self.log(
                "════ 結果：正確 \(score?.correct ?? 0)/\(score?.total ?? tasks.count)，\(outcome.steps) 步，"
                    + "MCP 呼叫 \(calls.count) 次，token 輸入 \(tokens.promptTokens)、輸出 \(tokens.generatedTokens) ════")
        }
        task = nil
    }

    /// Runs the agent off the main actor; its events arrive in order with the time they happened,
    /// and the stream ends after `.finished`.
    private nonisolated static func runAgent(
        _ agent: TaskAgent, into continuation: AsyncStream<(AgentEvent, ContinuousClock.Instant)>.Continuation
    ) -> Task<Void, Never> {
        Task.detached {
            await agent.run { continuation.yield(($0, ContinuousClock.now)) }
            continuation.finish()
        }
    }

    private static func log(_ text: String) {
        print("\(AgentConsoleLog.prefix) \(text)")
    }

    private func handle(_ event: AgentEvent, at time: ContinuousClock.Instant) {
        if let text = consoleLog.text(for: event) { print(text) }
        switch event {
        case .modelInput:
            break
        case .modelGeneration(_, _, _, let usage):
            guard let usage else { break }
            tokens.promptTokens += usage.promptTokens
            tokens.generatedTokens += usage.generatedTokens
            tokens.lastPromptTokens = usage.promptTokens
            if let duration = usage.duration { tokens.generationTime += duration }
        case .modelOutput:
            if phase == .loadingModel { phase = .running }
        case .toolCall(let step, let name, let arguments):
            if phase == .loadingModel { phase = .running }
            let id = calls.count
            started[id] = time
            calls.append(MCPCallRecord(id: id, step: step, name: name, arguments: arguments))
        case .toolResult(_, let name, let result, let isError):
            // The result belongs to the latest call of that tool still waiting for one.
            guard let index = calls.lastIndex(where: { $0.name == name && $0.result == nil }) else { return }
            calls[index].result = result
            calls[index].isError = isError
            if let begin = started[calls[index].id] { calls[index].duration = time - begin }
        case .answerFilled(_, let taskID, let answer):
            answers[taskID] = answer
        case .taskSkipped(_, let taskID):
            skipped.insert(taskID)
        case .error(_, let message):
            agentMessages.append(message)
        case .finished:
            break
        }
    }

    private func loadThumbnails(_ tasks: [TodayTask], from images: GaugeImageLibrary) async {
        for imageID in Set(tasks.map(\.imageID)) where thumbnails[imageID] == nil {
            guard let data = try? await images.data(for: imageID),
                let image = await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: 160, height: 160))
            else { continue }
            thumbnails[imageID] = image
        }
    }

    enum SimulationError: Error, CustomStringConvertible {
        case missingImages
        var description: String { "App 內找不到 SimulationImages。" }
    }
}

extension TaskAnswerKey.Expected {
    /// The correct answer as text, the way answers are written.
    var displayText: String {
        switch self {
        case .number(let value): TaskListGenerator.format(value)
        case .text(let text): text
        }
    }
}
