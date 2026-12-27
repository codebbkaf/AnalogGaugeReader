import GaugeCore
import GaugeMCP
import SwiftUI

/// 今日任務模擬（MCP 展示）: a built-in model completes a random task list only through the app's
/// MCP tools, and every call is shown as it happens.
struct TaskSimulationView: View {
    @State private var simulation = TaskSimulationModel()
    @State private var wasInterrupted = false

    var body: some View {
        List {
            Section {
                ForEach(AgentModel.allCases) { model in
                    Button {
                        simulation.start(with: model)
                    } label: {
                        Label("用 \(model.name) 完成今日任務", systemImage: "play.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(simulation.phase.isBusy)
                }
                if simulation.phase.isBusy {
                    Button("取消", role: .cancel) { simulation.cancel() }
                        .frame(maxWidth: .infinity)
                }
                if AgentModel.qwen3VL.isDemo {
                    Text("模擬器無法執行 MLX，這裡用照劇本的假模型示範流程；工具與任務 API 都是真的。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                NavigationLink("照片出處") { PhotoCreditsView() }
            } footer: {
                Text("每次按下都會向模擬 API 取得一份新的隨機任務單。模型只能透過 App 內的 MCP 工具讀取照片和填寫答案。")
            }

            if simulation.phase != .idle {
                Section {
                    statusRow
                    if simulation.tokens.totalTokens > 0 {
                        Label(
                            "token：輸入 \(simulation.tokens.promptTokens.formatted()) · 輸出 \(simulation.tokens.generatedTokens.formatted())",
                            systemImage: "number"
                        )
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("tokenCounter")
                    }
                    if wasInterrupted { InterruptedNote() }
                }
            }

            if let summary = simulation.summary {
                Section("總結") {
                    LabeledContent("正確", value: "\(summary.correct) / \(summary.total)")
                    LabeledContent("總時間", value: Self.seconds(summary.duration))
                    LabeledContent("步數", value: "\(summary.steps)")
                    LabeledContent("MCP 呼叫次數", value: "\(summary.callCount)")
                }
                .accessibilityIdentifier("summary")

                Section {
                    let tokens = simulation.tokens
                    if tokens.totalTokens > 0 {
                        LabeledContent("輸入 token（累計）", value: tokens.promptTokens.formatted())
                        LabeledContent("輸出 token（累計）", value: tokens.generatedTokens.formatted())
                        LabeledContent("合計", value: tokens.totalTokens.formatted())
                        LabeledContent("最後一步的 prompt 長度", value: "\(tokens.lastPromptTokens.formatted()) token")
                        if let speed = tokens.tokensPerSecond {
                            LabeledContent("產生速度", value: speed.formatted(.number.precision(.fractionLength(1))) + " token/s")
                        }
                    } else {
                        Text("模擬器的假模型不產生 token，實機才會顯示。").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Token 用量")
                } footer: {
                    Text("每一步都會把系統提示、工具定義和到目前為止的整段對話重新送給模型，所以輸入 token 會隨步數快速增加。全部在 iPhone 上執行，不用付費。")
                }
                .accessibilityIdentifier("tokenUsage")
            }

            if !simulation.tasks.isEmpty {
                Section("今日任務") {
                    ForEach(simulation.tasks) { task in
                        TaskRow(
                            task: task, thumbnail: simulation.thumbnails[task.imageID],
                            answer: simulation.answers[task.taskID],
                            isSkipped: simulation.skipped.contains(task.taskID),
                            result: simulation.results[task.taskID])
                    }
                }
            }

            if !simulation.calls.isEmpty {
                Section("MCP 呼叫紀錄（\(simulation.calls.count)）") {
                    ForEach(simulation.calls.reversed()) { call in
                        CallRow(call: call)
                    }
                }
            }

            if !simulation.agentMessages.isEmpty {
                Section("代理流程提示") {
                    ForEach(Array(simulation.agentMessages.enumerated().reversed()), id: \.offset) { _, message in
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("今日任務模擬")
        .navigationBarTitleDisplayMode(.inline)
        // Leaving the screen stops the run, which also releases the model.
        .onDisappear { simulation.cancel() }
        .runsModelsInForegroundOnly(
            isRunning: simulation.phase.isBusy, wasInterrupted: $wasInterrupted
        ) { simulation.cancel() }
    }

    @ViewBuilder private var statusRow: some View {
        let name = simulation.agentModel?.name ?? ""
        switch simulation.phase {
        case .idle:
            EmptyView()
        case .fetchingTasks:
            busy("正在向任務 API 取得今日任務…")
        case .loadingModel:
            busy("載入模型中（\(name)）…")
        case .running:
            busy("\(name) 正在透過 MCP 完成任務…")
        case .finished(let reason):
            Label(Self.text(for: reason), systemImage: reason == .submitted ? "checkmark.seal" : "exclamationmark.triangle")
                .foregroundStyle(reason == .submitted ? .green : .orange)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon").foregroundStyle(.red)
        }
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text)
        }
    }

    private static func text(for reason: AgentStopReason) -> String {
        switch reason {
        case .submitted: "已送出任務單，模型已釋放"
        case .stepLimit: "達到步數上限，未送出任務單"
        case .cancelled: "已取消，模型已釋放"
        case .failed(let message): "模型失敗：\(message)"
        }
    }

    static func seconds(_ duration: Duration) -> String {
        let value = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return value.formatted(.number.precision(.fractionLength(value < 10 ? 2 : 1))) + " 秒"
    }
}

private struct TaskRow: View {
    let task: TodayTask
    let thumbnail: UIImage?
    let answer: String?
    let isSkipped: Bool
    let result: TaskResult?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Color.secondary.opacity(0.2)
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(.rect(cornerRadius: 8))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text(task.question).font(.subheadline)
                HStack {
                    Text("答案").foregroundStyle(.secondary)
                    Text(answer ?? (isSkipped ? "（已跳過）" : " "))
                        .monospaced()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .frame(minWidth: 72, alignment: .leading)
                        .background(.quaternary, in: .rect(cornerRadius: 6))
                        .accessibilityIdentifier("answer-\(task.taskID)")
                    if let result {
                        Image(systemName: result.isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(result.isCorrect ? .green : .red)
                            .accessibilityLabel(result.isCorrect ? "正確" : "錯誤")
                    }
                }
                .font(.callout)
                if let result {
                    Text("正確答案：\(result.expected.displayText)\(task.answerType == .number && !task.unit.isEmpty ? " \(task.unit)" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct CallRow: View {
    let call: MCPCallRecord
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("參數").font(.caption.bold())
                Text(Self.pretty(call.arguments)).font(.caption.monospaced()).textSelection(.enabled)
                Text("結果").font(.caption.bold())
                Text(call.result.map(Self.pretty) ?? "（等待中）").font(.caption.monospaced()).textSelection(.enabled)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("#\(call.step)").foregroundStyle(.secondary)
                    Text(call.name).font(.callout.monospaced().bold())
                        .foregroundStyle(call.isError ? .red : .primary)
                    Spacer()
                    if let duration = call.duration {
                        Text(TaskSimulationView.seconds(duration)).font(.caption).foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                Text(Self.oneLine(call.arguments)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1)
                if let result = call.result {
                    Text("→ " + Self.oneLine(result)).font(.caption).lineLimit(2)
                        .foregroundStyle(call.isError ? .red : .secondary)
                }
            }
        }
    }

    private nonisolated static func oneLine(_ text: String) -> String {
        text.replacing("\n", with: " ")
    }

    /// Indented JSON, or the text itself if it is not JSON.
    private nonisolated static func pretty(_ text: String) -> String {
        guard let data = text.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
            !(object is String),
            let pretty = try? JSONSerialization.data(
                withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return text }
        return String(decoding: pretty, as: UTF8.self)
    }
}

/// 照片出處: author, licence and source of every task photo (required for CC BY / BY-SA).
struct PhotoCreditsView: View {
    private let images: [SimulationImage] = {
        guard let folder = TaskSimulationModel.catalogFolder,
            let catalog = try? SimulationCatalog.load(from: folder)
        else { return [] }
        return catalog.images
    }()

    var body: some View {
        List {
            Section {
                ForEach(images) { image in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(image.title ?? image.file).font(.subheadline.bold())
                        Text("作者：\(image.author)").font(.caption)
                        Text("授權：\(image.license)").font(.caption)
                        if let url = URL(string: image.sourceURL), url.scheme != nil {
                            Link(image.sourceURL, destination: url).font(.caption)
                        } else {
                            Text("來源：\(image.sourceURL)").font(.caption)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("任務照片取自 Wikimedia Commons 等公開授權來源，依各自的授權條款使用；標示「合成」者為本專案自行繪製（CC0）。")
            }
        }
        .navigationTitle("照片出處")
        .overlay {
            if images.isEmpty { ContentUnavailableView("找不到照片目錄", systemImage: "photo") }
        }
    }
}

#Preview {
    NavigationStack { TaskSimulationView() }
}
