import Foundation
import GaugeMCP
import GaugeMLX

/// The built-in language models that can complete 今日任務 through the app's MCP tools.
enum AgentModel: String, CaseIterable, Identifiable {
    case qwen3VL, qwen35

    var id: String { rawValue }

    var mlxModel: MLXToolCallingModel.Model {
        switch self {
        case .qwen3VL: .qwen3VL2B
        case .qwen35: .qwen35_08B
        }
    }

    var name: String { mlxModel.displayName }

    /// MLX cannot run in the simulator, so a scripted model works through the list there.
    var isDemo: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// A model for `TaskAgent` and the function that frees its memory afterwards. Nothing is
    /// loaded until the first generation.
    func make() -> (model: any ToolCallingModel, release: @Sendable () async -> Void) {
        #if targetEnvironment(simulator)
        // GAUGE_STUB=error: the model fails; =unclear: it never calls a tool.
        let behavior = ScriptedToolCallingModel.behavior(
            forStub: ProcessInfo.processInfo.environment["GAUGE_STUB"])
        return (ScriptedToolCallingModel(behavior: behavior, stepDelay: .milliseconds(600)), {})
        #else
        let model = MLXToolCallingModel(
            modelDirectory: Bundle.main.bundleURL.appending(path: mlxModel.rawValue))
        return (model, { await model.unload() })
        #endif
    }
}
