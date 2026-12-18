import Foundation
import GaugeMLX
import MLX
import MLXLMCommon
import Testing

/// `ModelAssets/` is git-ignored, so it may be missing; run `scripts/download_model.sh`.
let modelDirectory = URL(filePath: #filePath)
    .appending(path: "../../../../../ModelAssets/Qwen3-VL-2B-Instruct-4bit")
    .standardizedFileURL

private let hasModel = FileManager.default.fileExists(
    atPath: modelDirectory.appending(path: "tokenizer.json").path)

let hasModelWeights = FileManager.default.fileExists(
    atPath: modelDirectory.appending(path: "model.safetensors").path)

@Suite struct GaugeMLXTests {
    /// Fails if MLX's Metal shader library was not built or cannot be found.
    @Test func mlxComputesOnTheGPU() {
        let sum = (MLXArray([1, 2, 3] as [Float]) * 2).sum(stream: .gpu)
        #expect(sum.item(Float.self) == 12)
    }

    @Test(.enabled(if: hasModel, "Model missing: run scripts/download_model.sh"))
    func loadsTheLocalTokenizer() async throws {
        let tokenizer = try await LocalTokenizerLoader().load(from: modelDirectory)

        let text = "0–10 bar, 25 °C, kgf/cm²"
        let ids = tokenizer.encode(text: text, addSpecialTokens: false)
        #expect(!ids.isEmpty)
        #expect(tokenizer.decode(tokenIds: ids, skipSpecialTokens: false) == text)
        #expect(tokenizer.eosToken == "<|im_end|>")

        let prompt = try tokenizer.applyChatTemplate(messages: [["role": "user", "content": "Hi"]])
        #expect(
            tokenizer.decode(tokenIds: prompt, skipSpecialTokens: false)
                == "<|im_start|>user\nHi<|im_end|>\n<|im_start|>assistant\n")
    }

    @Test func missingFolderThrows() async {
        await #expect(throws: (any Error).self) {
            try await LocalTokenizerLoader().load(from: URL(filePath: "/nonexistent-model"))
        }
    }
}
