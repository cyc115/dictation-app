import Foundation
import HuggingFace
import MLX

/// Experimental (Settings › Experimental › "Cohere Transcribe Nano for On-device"): the On-device
/// setup's speech model swapped from Qwen3-ASR 1.7B to Cohere Transcribe 2 Nano (450M, Apache 2.0).
/// About as fast as Python mlx-audio (0.09 s typical on the bench's clips, M1 Max) in a quarter of
/// the memory (0.6 GB), but worse on Chinese and mixed speech, and it takes no context words.
/// To remove it: delete this folder and `CohereNanoTests.swift`, then the lines that name
/// `CohereNano`/`cohereNano` (the setting and `AppSettings.localModel`, the Experimental toggle,
/// `LocalSpeechModel.named`, `LocalModelRow`'s sizes, `AppDelegate`'s switch) and the MLXNN
/// product in Package.swift.
enum CohereNano {
    static let repo = "mlx-community/cohere-transcribe-2.0-nano-8bit"

    /// The speech model to use for a setup's `localModelID`: Nano in place of the On-device setup's
    /// Qwen 1.7B when the toggle is on (also in a custom setup that names that same repo); any other
    /// model as it is.
    static func repo(for id: String, on: Bool) -> String {
        on && id == DictationSetup.onDevice.localModelID ? repo : id
    }

    static func isNano(_ repo: String) -> Bool { repo == Self.repo }

    /// The download and memory sizes Settings shows, in place of Qwen's.
    static let downloadSize = "570 MB"
    static let memorySize = "0.6 GB"

    /// Enough for fast speech three times over, as `LocalSpeechModel.maxTokens` is for Qwen, per
    /// 35 s piece: a model stuck repeating itself stops there.
    static func maxTokens(samples: Int) -> Int { LocalSpeechModel.maxTokens(seconds: Double(samples) / 16_000) }
}

/// Nano through the app's own port (`CohereNanoModel`): downloaded like Qwen (same cache, same
/// progress), one transcription at a time. The context words Qwen gets are not used.
final class CohereNanoRuntime: SpeechRuntime {
    /// Downloads and finds the files exactly as for Qwen.
    private let files: MLXSpeechRuntime
    private let worker = Worker()

    init(cache: HubCache = .default) { files = MLXSpeechRuntime(cache: cache) }

    var takesContext: Bool { false }

    func downloaded(_ repo: String) -> URL? { files.downloaded(repo) }

    func download(_ repo: String, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        try await files.download(repo, progress: progress)
    }

    func load(_ directory: URL) async throws { try await worker.load(directory) }

    /// `maxTokens` is ignored: the cap is per 35 s piece (`CohereNano.maxTokens`).
    func transcribe(_ samples: [Float], maxTokens _: Int, context _: String) async throws -> String {
        try await worker.transcribe(samples)
    }

    func unload() async { await worker.unload() }

    private actor Worker {
        private var transcriber: CohereNanoTranscriber?

        func load(_ directory: URL) throws {
            guard transcriber == nil else { return }
            let transcriber = try CohereNanoTranscriber(directory: directory)
            MLX.Memory.cacheLimit = 256 * 1024 * 1024  // as for Qwen: don't hold freed buffers between dictations
            // The first decode compiles the GPU kernels: pay that while loading, not on the first dictation.
            _ = transcriber.transcribe([Float](repeating: 0, count: 8_000))
            self.transcriber = transcriber
        }

        func transcribe(_ samples: [Float]) throws -> String {
            guard let transcriber else { throw LocalSpeechError.notLoaded }
            return transcriber.transcribe(samples)
        }

        func unload() {
            transcriber = nil
            MLX.Memory.clearCache()
        }
    }
}

/// Audio in, text out: features, encoder, then greedy decoding from the prompt
/// `<|startofcontext|><|startoftranscript|><|pnc|><|clean|><|unklang|>` (punctuation, clean
/// transcript, language detected: you speak English, Chinese or both) until end of text.
final class CohereNanoTranscriber {
    let model: CohereNanoModel
    let tokenizer: CohereNanoTokenizer
    private let features = CohereNanoFeatures()
    let prompt: [Int]

    init(directory: URL) throws {
        model = try CohereNanoModel.load(directory)
        tokenizer = try CohereNanoTokenizer(directory: directory)
        let names = ["<|startofcontext|>", "<|startoftranscript|>", "<|pnc|>", "<|clean|>", "<|unklang|>"]
        let ids = names.compactMap(tokenizer.id)
        guard ids.count == names.count else { throw LocalSpeechError.notLoaded }
        prompt = [model.config.decoderStartTokenId] + ids
    }

    func transcribe(_ samples: [Float]) -> String {
        guard !samples.isEmpty else { return "" }
        var texts: [String] = []
        var position = 0
        for end in CohereNanoChunks.ends(samples) {
            texts.append(transcribePiece(Array(samples[position..<end])))
            position = end
        }
        return CohereNanoChunks.join(texts)
    }

    /// Up to 35 s of audio.
    func transcribePiece(_ samples: [Float]) -> String {
        guard samples.count >= 160 else { return "" }  // not one 10 ms frame: nothing to hear
        let (features, length) = features(MLXArray(samples))
        let (memory, valid) = model.encode(features.asType(model.dtype), length: length)
        let cache = model.makeCache()
        let budget = min(CohereNano.maxTokens(samples: samples.count),
                         model.config.decoderConfig.maxPositionEmbeddings - prompt.count)
        var ids = MLXArray(prompt.map(Int32.init))[.newAxis]
        var tokens: [Int] = []
        for _ in 0..<budget {
            let logits = model.decode(ids, memory: memory, valid: valid, cache: cache)
            let next = argMax(logits[0..., -1], axis: -1)
            let token = next.item(Int.self)
            if token == model.config.eosTokenId { break }
            tokens.append(token)
            ids = next[0..., .newAxis]
        }
        return tokenizer.decode(tokens).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
