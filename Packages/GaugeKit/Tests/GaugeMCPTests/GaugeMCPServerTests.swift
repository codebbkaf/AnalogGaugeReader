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
    private func connect(_ recognizers: any GaugeRecognizing) async throws -> (GaugeMCPServer, Client) {
        let server = GaugeMCPServer(
            images: try GaugeImageLibrary(catalogFolder: catalogFolder), recognizers: recognizers)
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
            "read_chart_or_table", "compare_value",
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
        // No dial found: a normal result with an explanation, not a tool error.
        let none = try await read("gauge-01", "mv2npp")
        #expect(none["status"] as? String == "no_reading" && none["value"] == nil)
        #expect((none["explanation"] as? String)?.isEmpty == false)
        await client.disconnect()
        await server.stop()
    }
}
