import Foundation
import MLXLMCommon
import Tokenizers

/// Loads a tokenizer from a local model folder, for use with mlx-swift-lm.
///
/// This is written by hand instead of using the `MLXHuggingFace` macros so that
/// the app needs neither macros nor the Hub downloader.
public struct LocalTokenizerLoader: MLXLMCommon.TokenizerLoader {
    public init() {}

    public func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerAdapter(upstream: try await AutoTokenizer.from(modelFolder: directory))
    }
}

/// Presents a swift-transformers tokenizer through the mlx-swift-lm protocol.
private struct TokenizerAdapter: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? {
        upstream.convertTokenToId(token)
    }

    func convertIdToToken(_ id: Int) -> String? {
        upstream.convertIdToToken(id)
    }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(
        messages: [[String: any Sendable]],
        tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(
                messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            // mlx-swift-lm checks for its own error type.
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
