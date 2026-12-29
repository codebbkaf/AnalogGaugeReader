import CoreGraphics
import CoreML
import Foundation
import GaugeCore
import MCP
import Testing

@testable import GaugeMCP

private let repository = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../..").standardized
private let catalogFolder = repository.appending(path: "AnalogGaugeReader/SimulationImages")
private let needleModels = repository.appending(path: "ModelAssets/NeedleModels")

/// The committed seven-segment model, compiled once per test process.
private actor CompiledModel {
    static let shared = CompiledModel()
    private var url: URL?

    func url() async throws -> URL {
        if let url { return url }
        let compiled = try await MLModel.compileModel(
            at: repository.appending(path: "ModelAssets/SevenSegment/SevenSegmentDetector.mlpackage"))
        url = compiled
        return compiled
    }
}

/// Answers without looking at the photo and remembers what it was asked.
private actor FakeRecognizers: GaugeRecognizing {
    private(set) var gaugeMethods: [NeedleMethodID] = []
    var gaugeOutcome = MethodOutcome.value(6.5, unit: "bar", confidence: .high, isOutOfRange: false)

    func setGaugeOutcome(_ outcome: MethodOutcome) { gaugeOutcome = outcome }

    func readGauge(_ image: CGImage, method: NeedleMethodID) async throws -> GaugeToolReading {
        gaugeMethods.append(method)
        return GaugeToolReading(outcome: gaugeOutcome, method: method)
    }

    func readSevenSegment(_ image: CGImage) async throws -> SevenSegmentReading {
        throw CancellationError()
    }

    func readChartOrTable(_ image: CGImage) async throws -> ChartTableReading {
        ChartTableReading(table: nil, pairs: [ChartPair(label: "A", value: 1, valueText: "1")], texts: [])
    }
}

private func text(of result: CallTool.Result) -> String {
    result.content.compactMap {
        if case .text(let text, _, _) = $0 { text } else { nil }
    }.joined()
}

private func json(of result: CallTool.Result) throws -> [String: Any] {
    try #require(
        try JSONSerialization.jsonObject(with: Data(text(of: result).utf8)) as? [String: Any])
}

@Suite(.serialized) struct GaugeMCPServerTests {
    /// `requiresReading` is off by default so tests of the answer format can fill directly;
    /// `readingIsRequiredBeforeFillingAndTheRightToolIsNamed` tests it on.
    private func connect(
        _ recognizers: any GaugeRecognizing, taskSeed: UInt64? = nil, requiresReading: Bool = false
    ) async throws -> (GaugeMCPServer, Client) {
        let tasks = try taskSeed.map {
            TaskListService(catalog: try SimulationCatalog.load(from: catalogFolder), seed: $0, delay: 0...0)
        }
        let server = GaugeMCPServer(
            images: try GaugeImageLibrary(catalogFolder: catalogFolder), recognizers: recognizers, tasks: tasks,
            requiresReadingBeforeFill: requiresReading)
        return (server, try await server.connect(clientName: "test-client"))
    }

    private func realRecognizers() async throws -> CoreMLGaugeRecognizers {
        CoreMLGaugeRecognizers(
            needleModelFolder: needleModels, sevenSegmentModel: try await CompiledModel.shared.url())
    }

    @Test func listsEveryToolWithBilingualDescriptionAndSchema() async throws {
        let (server, client) = try await connect(FakeRecognizers())
        let tools = try await client.listTools().tools
        #expect(tools.map(\.name) == [
            "list_recognition_methods", "read_analog_gauge", "read_seven_segment",
            "read_chart_or_table", "compare_value", "get_today_tasks", "fill_task_answer", "submit_task_list",
        ])
        for tool in tools {
            let description = try #require(tool.description)
            #expect(description.contains { $0.unicodeScalars.first!.value > 0x4E00 }, "\(tool.name)")
            #expect(description.range(of: "[A-Za-z]{4,} [a-z]+", options: .regularExpression) != nil)
            #expect(tool.inputSchema.objectValue?["type"] == "object", "\(tool.name)")
        }
        let gauge = try #require(tools.first { $0.name == "read_analog_gauge" })
        let schema = try #require(gauge.inputSchema.objectValue)
        #expect(schema["required"] == ["image_id"])
        let method = try #require(schema["properties"]?.objectValue?["method"]?.objectValue)
        #expect(method["default"] == "gaugelens_mv2npp")
        #expect(method["enum"] == ["gaugelens_mv2npp", "gaugelens", "mv2npp"])
        let compare = try #require(tools.first { $0.name == "compare_value" }?.inputSchema.objectValue)
        #expect(compare["required"] == ["value", "operator", "threshold"])
        let fill = try #require(tools.first { $0.name == "fill_task_answer" }?.inputSchema.objectValue)
        #expect(fill["required"] == ["task_id", "answer"])
        await client.disconnect()
        await server.stop()
    }

    @Test func listsRecognitionMethods() async throws {
        let (server, client) = try await connect(FakeRecognizers())
        let result = try await client.callTool(name: "list_recognition_methods")
        #expect(!result.isError)
        let methods = try #require(try json(of: result)["methods"] as? [[String: Any]])
        #expect(methods.compactMap { $0["id"] as? String } == [
            "gaugelens_mv2npp", "gaugelens", "mv2npp", "sevenseg", "vision_chart_table",
        ])
        for method in methods {
            for key in ["name", "technique", "memory", "disk", "tool"] {
                #expect(!((method[key] as? String) ?? "").isEmpty, "\(method) \(key)")
            }
        }
        #expect(result.structuredContent?.objectValue?["methods"]?.arrayValue?.count == 5)
        await client.disconnect()
        await server.stop()
    }

    @Test(arguments: [
        (6.5, ">", 6.0, "yes"), (6.5, ">", 6.5, "no"), (6.5, ">=", 6.5, "yes"),
        (6.5, "<", 7.0, "yes"), (6.5, "<=", 6.0, "no"), (0.3, "==", 0.1 + 0.2, "yes"),
        (-1.0, "==", 1.0, "no"),
    ])
    func comparesValues(value: Double, comparison: String, threshold: Double, expected: String)
        async throws
    {
        let (server, client) = try await connect(FakeRecognizers())
        let result = try await client.callTool(
            name: "compare_value",
            arguments: ["value": .double(value), "operator": .string(comparison), "threshold": .double(threshold)])
        #expect(!result.isError)
        #expect(text(of: result) == expected)
        await client.disconnect()
        await server.stop()
    }

    @Test func compareValueAcceptsNumbersAsStringsAndRejectsBadArguments() async throws {
        let (server, client) = try await connect(FakeRecognizers())
        let strings = try await client.callTool(
            name: "compare_value", arguments: ["value": "6.2", "operator": ">", "threshold": 6])
        #expect(!strings.isError && text(of: strings) == "yes")
        let badOperator = try await client.callTool(
            name: "compare_value", arguments: ["value": 1, "operator": "gt", "threshold": 0])
        #expect(badOperator.isError && text(of: badOperator).contains("operator"))
        let missing = try await client.callTool(
            name: "compare_value", arguments: ["operator": ">", "threshold": 0])
        #expect(missing.isError && text(of: missing).contains("value"))
        await client.disconnect()
        await server.stop()
    }

    @Test func unknownImagesAndBadArgumentsAreToolErrors() async throws {
        let (server, client) = try await connect(FakeRecognizers())
        for name in ["read_analog_gauge", "read_seven_segment", "read_chart_or_table"] {
            let unknown = try await client.callTool(name: name, arguments: ["image_id": "gauge-99"])
            #expect(unknown.isError, "\(name)")
            #expect(text(of: unknown).contains("gauge-99") && text(of: unknown).contains("找不到"))
            let missing = try await client.callTool(name: name, arguments: [:])
            #expect(missing.isError && text(of: missing).contains("image_id"), "\(name)")
        }
        let mlxMethod = try await client.callTool(
            name: "read_analog_gauge", arguments: ["image_id": "gauge-01", "method": "qwen3VL"])
        #expect(mlxMethod.isError && text(of: mlxMethod).contains("Core ML"))
        // A reader that throws is a tool error too, not a crash.
        let failing = try await client.callTool(
            name: "read_seven_segment", arguments: ["image_id": "sevenseg-01"])
        #expect(failing.isError && text(of: failing).contains("辨識失敗"))
        await #expect(throws: (any Error).self) {
            try await client.callTool(name: "read_everything", arguments: [:])
        }
        await client.disconnect()
        await server.stop()
    }

    @Test func readAnalogGaugeUsesTheDefaultMethodAndReportsTheOutcome() async throws {
        let fake = FakeRecognizers()
        let (server, client) = try await connect(fake)
        let reading = try await client.callTool(name: "read_analog_gauge", arguments: ["image_id": "gauge-01"])
        #expect(!reading.isError)
        let object = try json(of: reading)
        #expect(object["image_id"] as? String == "gauge-01")
        #expect(object["method"] as? String == "gaugelens_mv2npp")
        #expect(object["status"] as? String == "value")
        #expect(object["value"] as? Double == 6.5)
        #expect(object["unit"] as? String == "bar")
        #expect(object["confidence"] as? String == "high")
        #expect((object["explanation"] as? String)?.isEmpty == false)

        await fake.setGaugeOutcome(.noReading(.needleNotFound))
        let none = try await client.callTool(
            name: "read_analog_gauge", arguments: ["image_id": "gauge-02", "method": "mv2npp"])
        #expect(!none.isError)
        #expect(try json(of: none)["status"] as? String == "no_reading")
        #expect((try json(of: none)["explanation"] as? String)?.contains("指針") == true)
        #expect(await fake.gaugeMethods == [.gaugelensMv2npp, .mv2npp])
        await client.disconnect()
        await server.stop()
    }

    @Test func readsSevenSegmentDisplaysWithTheRealModel() async throws {
        let (server, client) = try await connect(try await realRecognizers())
        let result = try await client.callTool(name: "read_seven_segment", arguments: ["image_id": "sevenseg-09"])
        #expect(!result.isError, "\(text(of: result))")
        let catalog = try SimulationCatalog.load(from: catalogFolder)
        let answer = try #require(catalog.images.first { $0.id == "sevenseg-09" }?.answers.text)
        let object = try json(of: result)
        #expect(object["text"] as? String == answer)
        #expect((object["confidence"] as? Double ?? 0) > 0.5)

        // A photo the user picked gets its own id.
        let data = try Data(contentsOf: catalogFolder.appending(path: "sevenseg-09.jpg"))
        let id = await server.images.addUserPhoto(data)
        #expect(id == "user-1")
        let user = try await client.callTool(name: "read_seven_segment", arguments: ["image_id": .string(id)])
        #expect(!user.isError)
        #expect(try json(of: user)["text"] as? String == answer)
        await client.disconnect()
        await server.stop()
    }

    @available(macOS 26, *)
    @Test func readsChartsAndTablesWithVision() async throws {
        let (server, client) = try await connect(try await realRecognizers())
        let result = try await client.callTool(name: "read_chart_or_table", arguments: ["image_id": "chart-09"])
        #expect(!result.isError, "\(text(of: result))")
        let object = try json(of: result)
        let pairs = try #require(object["pairs"] as? [[String: Any]])
        let catalog = try SimulationCatalog.load(from: catalogFolder)
        let items = try #require(catalog.images.first { $0.id == "chart-09" }?.answers.items)
        for item in items {
            #expect(
                pairs.contains {
                    // Vision may drop the space in "A 線".
                    ($0["label"] as? String)?.filter { $0 != " " } == item.label.filter { $0 != " " }
                        && $0["value"] as? Double == item.value
                }, "\(item) in \(pairs)")
        }
        #expect(!((object["texts"] as? [[String: Any]]) ?? []).isEmpty)
        await client.disconnect()
        await server.stop()
    }

    /// Needs the git-ignored files made by `scripts/convert_needle_models.sh`. The expected
    /// outcomes are what the existing pipeline gives on these photos (see progress.txt, US-008).
    @Test(.enabled(if: FileManager.default.fileExists(atPath: needleModels.path)))
    func readsAnalogGaugesWithTheRealNeedleModels() async throws {
        let (server, client) = try await connect(try await realRecognizers())
        func read(_ id: String, _ method: String?) async throws -> [String: Any] {
            var arguments: [String: Value] = ["image_id": .string(id)]
            if let method { arguments["method"] = .string(method) }
            let result = try await client.callTool(name: "read_analog_gauge", arguments: arguments)
            #expect(!result.isError, "\(text(of: result))")
            print("read_analog_gauge \(id) \(method ?? "default"): \(text(of: result))")
            return try json(of: result)
        }
        // gaugelens reads gauge-05 (44 psi, tolerance 4).
        let gaugelens = try await read("gauge-05", "gaugelens")
        #expect(gaugelens["status"] as? String == "value" && gaugelens["method"] as? String == "gaugelens")
        #expect(abs((gaugelens["value"] as? Double ?? .infinity) - 44) <= 4)
        // gaugelens finds no needle on gauge-11, so the default falls back to mv2npp.
        let fallback = try await read("gauge-11", nil)
        #expect(fallback["status"] as? String == "value" && fallback["method"] as? String == "mv2npp")
        // mv2npp's pivot and scale points read gauge-01 (20.5 bar, tolerance 1).
        let pivot = try await read("gauge-01", "mv2npp")
        #expect(abs((pivot["value"] as? Double ?? .infinity) - 20.5) <= 1)
        // No dial found: a normal result with an explanation, not a tool error.
        let none = try await read("gauge-04", "mv2npp")
        #expect(none["status"] as? String == "no_reading" && none["value"] == nil)
        #expect((none["explanation"] as? String)?.isEmpty == false)
        await client.disconnect()
        await server.stop()
    }
    @Test func taskToolsHandOutFillAndSubmitTheList() async throws {
        let (server, client) = try await connect(FakeRecognizers(), taskSeed: 7)
        let early = try await client.callTool(name: "fill_task_answer", arguments: ["task_id": "task-1", "answer": "1"])
        #expect(early.isError && text(of: early).contains("get_today_tasks"))

        let got = try await client.callTool(name: "get_today_tasks")
        #expect(!got.isError, "\(text(of: got))")
        let object = try json(of: got)
        #expect(Set(object.keys) == ["date", "tasks"])
        let tasks = try #require(object["tasks"] as? [[String: Any]])
        #expect((4...6).contains(tasks.count))
        for word in ["expected", "tolerance", "scaleMax", "answers"] {
            #expect(!text(of: got).contains(word), "the list leaks \(word)")
        }
        #expect(got.structuredContent?.objectValue?["tasks"]?.arrayValue?.count == tasks.count)
        // Until it is submitted, asking again gives the same list.
        #expect(text(of: try await client.callTool(name: "get_today_tasks")) == text(of: got))

        let sheet = try #require(await server.taskSheet)
        let ids = tasks.compactMap { $0["task_id"] as? String }
        #expect(ids == sheet.list.tasks.map(\.taskID))

        // Format errors and unknown tasks are tool errors with an explanation.
        let numberTask = sheet.list.tasks.first { $0.answerType == .number }
        if let numberTask {
            let bad = try await client.callTool(
                name: "fill_task_answer", arguments: ["task_id": .string(numberTask.taskID), "answer": "about 20 bar"])
            #expect(bad.isError && text(of: bad).contains("digits only"), "\(text(of: bad))")
        }
        let unknown = try await client.callTool(name: "fill_task_answer", arguments: ["task_id": "task-99", "answer": "1"])
        #expect(unknown.isError && text(of: unknown).contains("task-99") && text(of: unknown).contains("task-1"))
        let missing = try await client.callTool(name: "fill_task_answer", arguments: ["task_id": "task-1"])
        #expect(missing.isError && text(of: missing).contains("answer"))

        // Fill every task with its correct answer (numbers unquoted, as small models send them).
        for (index, task) in sheet.list.tasks.enumerated() {
            let answer: Value = switch sheet.keys[task.taskID]!.expected {
            case .number(let value): .double(value)
            case .text(let text): .string(text.uppercased())
            }
            let filled = try await client.callTool(
                name: "fill_task_answer", arguments: ["task_id": .string(task.taskID), "answer": answer])
            #expect(!filled.isError, "\(text(of: filled))")
            let result = try json(of: filled)
            #expect(result["status"] as? String == "filled")
            #expect(result["filled"] as? Int == index + 1)
            #expect(result["unfilled"] as? Int == sheet.list.tasks.count - index - 1)
        }

        let submitted = try await client.callTool(name: "submit_task_list")
        #expect(!submitted.isError, "\(text(of: submitted))")
        let counts = try json(of: submitted)
        #expect(counts["submitted"] as? Bool == true)
        #expect(counts["filled"] as? Int == tasks.count && counts["unfilled"] as? Int == 0)
        let score = try #require(await server.taskSheet).score()
        #expect(score.correct == score.total && score.total == tasks.count)

        let late = try await client.callTool(name: "fill_task_answer", arguments: ["task_id": "task-1", "answer": "1"])
        #expect(late.isError && text(of: late).contains("送出"))
        let again = try await client.callTool(name: "submit_task_list")
        #expect(again.isError)
        // After submitting, the next get_today_tasks starts a new list.
        let next = try await client.callTool(name: "get_today_tasks")
        #expect(!next.isError && text(of: next) != text(of: got))
        #expect(await server.taskSheet?.isSubmitted == false)
        await client.disconnect()
        await server.stop()
    }

    @Test func readingIsRequiredBeforeFillingAndTheRightToolIsNamed() async throws {
        let (server, client) = try await connect(FakeRecognizers(), taskSeed: 7, requiresReading: true)
        _ = try await client.callTool(name: "get_today_tasks")
        let sheet = try #require(await server.taskSheet)
        let task = sheet.list.tasks[0]
        let kind = try #require(await server.images.kind(for: task.imageID))
        let right = GaugeMCPServer.readingTool(for: kind).rawValue
        let answer: Value = task.answerType == .yesNo ? "no" : task.answerType == .number ? "1" : "x"

        // Not read yet: refused, and the message names the tool and the image to read.
        let early = try await client.callTool(
            name: "fill_task_answer", arguments: ["task_id": .string(task.taskID), "answer": answer])
        #expect(early.isError && text(of: early).contains(right) && text(of: early).contains(task.imageID))

        // The wrong reading tool is refused and the right one named; it does not count as read.
        let wrong = GaugeToolName.allCases.first {
            [.readAnalogGauge, .readSevenSegment, .readChartOrTable].contains($0) && $0.rawValue != right
        }!
        let misread = try await client.callTool(name: wrong.rawValue, arguments: ["image_id": .string(task.imageID)])
        #expect(misread.isError && text(of: misread).contains(right), "\(text(of: misread))")
        let stillEarly = try await client.callTool(
            name: "fill_task_answer", arguments: ["task_id": .string(task.taskID), "answer": answer])
        #expect(stillEarly.isError)

        // After the right tool, filling works.
        _ = try await client.callTool(name: right, arguments: ["image_id": .string(task.imageID)])
        let filled = try await client.callTool(
            name: "fill_task_answer", arguments: ["task_id": .string(task.taskID), "answer": answer])
        #expect(!filled.isError, "\(text(of: filled))")
        await client.disconnect()
        await server.stop()
    }

    @Test func firstSubmitWithUnreadTasksIsRefusedButTheSecondGoesThrough() async throws {
        let (server, client) = try await connect(FakeRecognizers(), taskSeed: 7, requiresReading: true)
        _ = try await client.callTool(name: "get_today_tasks")
        let sheet = try #require(await server.taskSheet)
        let first = try await client.callTool(name: "submit_task_list")
        #expect(first.isError && text(of: first).contains(sheet.list.tasks[0].imageID), "\(text(of: first))")
        #expect(await server.taskSheet?.isSubmitted == false)
        let second = try await client.callTool(name: "submit_task_list")
        #expect(!second.isError, "\(text(of: second))")
        #expect(await server.taskSheet?.isSubmitted == true)
        await client.disconnect()
        await server.stop()
    }

    @Test func submittingWithUnfilledTasksReportsThem() async throws {
        let (server, client) = try await connect(FakeRecognizers(), taskSeed: 11)
        _ = try await client.callTool(name: "get_today_tasks")
        let sheet = try #require(await server.taskSheet)
        let first = sheet.list.tasks[0]
        let answer = first.answerType == .yesNo ? "no" : first.answerType == .number ? "1" : "x"
        let filled = try await client.callTool(
            name: "fill_task_answer", arguments: ["task_id": .string(first.taskID), "answer": .string(answer)])
        #expect(!filled.isError, "\(text(of: filled))")
        let submitted = try json(of: try await client.callTool(name: "submit_task_list"))
        #expect(submitted["filled"] as? Int == 1)
        #expect(submitted["unfilled"] as? Int == sheet.list.tasks.count - 1)
        #expect(submitted["unfilled_task_ids"] as? [String] == sheet.list.tasks.dropFirst().map(\.taskID))
        await client.disconnect()
        await server.stop()
    }

    @Test func taskToolsWithoutAServiceAreToolErrors() async throws {
        let (server, client) = try await connect(FakeRecognizers())
        let result = try await client.callTool(name: "get_today_tasks")
        #expect(result.isError && text(of: result).contains("任務"))
        await client.disconnect()
        await server.stop()
    }
}
