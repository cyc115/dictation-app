import Foundation
import MLX
import MLXAudioCore  // stft

/// Cohere Transcribe's log-mel features, as Python mlx-audio's `CohereAudioFrontend` makes them:
/// a little seeded dither, pre-emphasis, a 512-point STFT of a 400-sample Hann window every 10 ms,
/// 128 Slaney mel bands, log, then each band normalized over the clip's real frames (padding zeroed).
struct CohereNanoFeatures {
    static let sampleRate = 16_000
    private let nFFT = 512
    private let hop = 160
    private let dither: Float = 1e-5
    private let preemphasis: Float = 0.97
    private let window: MLXArray
    private let filters: MLXArray  // [257, 128]

    init() {
        // Both computed as Python mlx-audio does (`dsp.hanning`, `dsp.mel_filters`), down to the
        // float precision of each step: the features then match its to about 1e-6.
        let hann = (0..<400).map { n in Float(0.5 * (1 - cos(2 * Double.pi * Double(n) / 399))) }
        let pad = (nFFT - 400) / 2
        window = MLXArray([Float](repeating: 0, count: pad) + hann + [Float](repeating: 0, count: nFFT - 400 - pad))
        filters = Self.melFilters(sampleRate: Self.sampleRate, nFFT: nFFT, mels: 128)
    }

    /// Slaney-scale, Slaney-normalized triangular filters, `[nFFT / 2 + 1, mels]`.
    static func melFilters(sampleRate: Int, nFFT: Int, mels: Int) -> MLXArray {
        let fSp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / fSp, logStep = log(6.4) / 27
        let maxHz = Double(sampleRate) / 2
        let maxMel = maxHz >= minLogHz ? minLogMel + log(maxHz / minLogHz) / logStep : maxHz / fSp
        let freqs = linspace(0, Float(sampleRate / 2), count: nFFT / 2 + 1)
        let melPoints = linspace(0, Float(maxMel), count: mels + 2)
        let points = which(melPoints .>= Float(minLogMel), Float(minLogHz) * exp(Float(logStep) * (melPoints - Float(minLogMel))),
                           Float(fSp) * melPoints)
        let gaps = points[1...] - points[..<(mels + 1)]
        let slopes = points[.newAxis] - freqs[0..., .newAxis]
        let down = -slopes[0..., ..<mels] / gaps[..<mels]
        let up = slopes[0..., 2...] / gaps[1...]
        let filters = maximum(MLXArray.zeros(like: down), minimum(down, up))
        return filters * (2 / (points[2...] - points[..<mels]))[.newAxis]
    }

    /// `[1, frames, 128]` features and the number of real frames.
    func callAsFunction(_ samples: MLXArray) -> (features: MLXArray, length: Int) {
        let n = samples.dim(0)
        // The same noise Python adds: its key is seeded with the sample count.
        var x = samples + dither * MLXRandom.normal([n], key: MLXRandom.key(UInt64(n)))
        if n > 1 { x = concatenated([x[0..<1], x[1...] - preemphasis * x[..<(n - 1)]], axis: 0) }
        let spectrum = stft(audio: x, window: window, nFft: nFFT, hopLength: hop, padMode: .constant)
        let power = abs(spectrum).square()
        var mel = log(matmul(power, filters) + Float(1) / Float(1 << 24))  // [frames, 128]
        let frames = mel.dim(0)
        let length = min(n / hop, frames)
        if length > 0 {
            let real = mel[..<length]
            let mean = real.mean(axis: 0, keepDims: true)
            let variance = length > 1 ? ((real - mean) ** 2).sum(axis: 0, keepDims: true) / Float(length - 1) : MLXArray.zeros(like: mean)
            mel = (mel - mean) / (sqrt(variance) + 1e-5)
        }
        if length < frames {
            mel = which((MLXArray(0..<frames) .< length)[0..., .newAxis], mel, MLXArray(Float(0)))
        }
        return (mel[.newAxis].asType(.float32), length)
    }
}
