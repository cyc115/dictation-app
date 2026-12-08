import Foundation
import MLX
import MLXNN

// Cohere Transcribe 2 Nano (450M): a FastConformer encoder (RoPE, RMSNorm, SwiGLU) and a 4-layer
// GQA decoder. A port of Python mlx-audio's `cohere_asr_v2.py` (commit 41fef3e), transcription only:
// the word-timestamp heads in the checkpoint aren't loaded. The weights on Hugging Face
// (mlx-community/cohere-transcribe-2.0-nano-8bit) are already in this layout: every Linear and the
// embedding 8-bit, group size 64; convolutions and norms bfloat16.

struct CohereNanoConfig: Decodable {
    struct Encoder: Decodable {
        let hiddenSize: Int
        let numHiddenLayers: Int
        let numAttentionHeads: Int
        let intermediateSize: Int
        let attentionBias: Bool
        let mlpBias: Bool
        let rmsNormEps: Float
        let ropeParameters: Rope
        let convolutionBias: Bool
        let convKernelSize: Int
        let subsamplingFactor: Int
        let subsamplingConvChannels: Int
        let subsamplingConvKernelSize: Int
        let subsamplingConvStride: Int
        let numMelBins: Int
    }

    struct Decoder: Decodable {
        let vocabSize: Int
        let hiddenSize: Int
        let numHiddenLayers: Int
        let numAttentionHeads: Int
        let numKeyValueHeads: Int
        let headDim: Int
        let intermediateSize: Int
        let rmsNormEps: Float
        let ropeParameters: Rope
        let attentionBias: Bool
        let mlpBias: Bool
        let maxPositionEmbeddings: Int
        let encoderHiddenSize: Int
    }

    struct Rope: Decodable { let ropeTheta: Float }

    struct Quantization: Decodable {
        let groupSize: Int
        let bits: Int
    }

    let encoderConfig: Encoder
    let decoderConfig: Decoder
    let eosTokenId: Int
    let decoderStartTokenId: Int
    let tieWordEmbeddings: Bool
    let quantization: Quantization?

    static func load(_ directory: URL) throws -> CohereNanoConfig {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CohereNanoConfig.self, from: Data(contentsOf: directory.appendingPathComponent("config.json")))
    }
}

/// Settings the attention layers share between the encoder and the decoder.
private struct AttentionShape {
    let hidden: Int
    let heads: Int
    let kvHeads: Int
    let headDim: Int
    let bias: Bool
    let outBias: Bool
    let eps: Float
    let ropeBase: Float?
}

private final class FeedForward: Module, UnaryLayer {
    @ModuleInfo(key: "gate_proj") var gate: Linear
    @ModuleInfo(key: "up_proj") var up: Linear
    @ModuleInfo(key: "down_proj") var down: Linear

    init(hidden: Int, intermediate: Int, bias: Bool) {
        _gate.wrappedValue = Linear(hidden, intermediate, bias: bias)
        _up.wrappedValue = Linear(hidden, intermediate, bias: bias)
        _down.wrappedValue = Linear(intermediate, hidden, bias: bias)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray { down(silu(gate(x)) * up(x)) }
}

/// A decoder layer's growing self-attention keys and values.
final class CohereNanoKV {
    var keys: MLXArray?
    var values: MLXArray?
    var cross: (MLXArray, MLXArray)?
    var offset: Int { keys?.dim(2) ?? 0 }

    func append(_ k: MLXArray, _ v: MLXArray) -> (MLXArray, MLXArray) {
        if let keys, let values {
            self.keys = concatenated([keys, k], axis: 2)
            self.values = concatenated([values, v], axis: 2)
        } else {
            keys = k
            values = v
        }
        return (keys!, values!)
    }
}

private final class Attention: Module {
    let heads: Int
    let kvHeads: Int
    let headDim: Int
    let scale: Float
    let cross: Bool
    @ModuleInfo(key: "q_proj") var q: Linear
    @ModuleInfo(key: "k_proj") var k: Linear
    @ModuleInfo(key: "v_proj") var v: Linear
    @ModuleInfo(key: "o_proj") var o: Linear
    @ModuleInfo(key: "q_norm") var qNorm: RMSNorm
    @ModuleInfo(key: "k_norm") var kNorm: RMSNorm
    let rope: RoPE?

    init(_ s: AttentionShape, cross: Bool) {
        heads = s.heads
        kvHeads = s.kvHeads
        headDim = s.headDim
        scale = pow(Float(s.headDim), -0.5)
        self.cross = cross
        _q.wrappedValue = Linear(s.hidden, s.heads * s.headDim, bias: s.bias)
        _k.wrappedValue = Linear(s.hidden, s.kvHeads * s.headDim, bias: s.bias)
        _v.wrappedValue = Linear(s.hidden, s.kvHeads * s.headDim, bias: s.bias)
        _o.wrappedValue = Linear(s.heads * s.headDim, s.hidden, bias: s.outBias)
        _qNorm.wrappedValue = RMSNorm(dimensions: s.headDim, eps: s.eps)
        _kNorm.wrappedValue = RMSNorm(dimensions: s.headDim, eps: s.eps)
        rope = cross ? nil : s.ropeBase.map { RoPE(dimensions: s.headDim, traditional: false, base: $0) }
    }

    func callAsFunction(_ x: MLXArray, mask: MLXFast.ScaledDotProductAttentionMaskMode, cache: CohereNanoKV?,
                        memory: MLXArray? = nil) -> MLXArray {
        let (b, t) = (x.dim(0), x.dim(1))
        var queries = qNorm(q(x).reshaped(b, t, heads, headDim)).transposed(0, 2, 1, 3)
        var keys: MLXArray
        var values: MLXArray
        if cross, let (ck, cv) = cache?.cross {
            (keys, values) = (ck, cv)
        } else {
            let source = cross ? memory! : x
            keys = kNorm(k(source).reshaped(b, -1, kvHeads, headDim)).transposed(0, 2, 1, 3)
            values = v(source).reshaped(b, -1, kvHeads, headDim).transposed(0, 2, 1, 3)
            if cross { cache?.cross = (keys, values) }
        }
        if let rope {
            let offset = cache?.offset ?? 0
            queries = rope(queries, offset: offset)
            keys = rope(keys, offset: offset)
            if let cache { (keys, values) = cache.append(keys, values) }
        }
        let y = MLXFast.scaledDotProductAttention(queries: queries, keys: keys, values: values, scale: scale, mask: mask)
        return o(y.transposed(0, 2, 1, 3).reshaped(b, t, -1))
    }
}

private final class Convolution: Module {
    @ModuleInfo(key: "pointwise_conv1") var pointwise1: Conv1d
    @ModuleInfo(key: "depthwise_conv") var depthwise: Conv1d
    @ModuleInfo(key: "norm") var norm: BatchNorm
    @ModuleInfo(key: "pointwise_conv2") var pointwise2: Conv1d

    init(_ c: CohereNanoConfig.Encoder) {
        let d = c.hiddenSize, k = c.convKernelSize
        _pointwise1.wrappedValue = Conv1d(inputChannels: d, outputChannels: 2 * d, kernelSize: 1, bias: c.convolutionBias)
        _depthwise.wrappedValue = Conv1d(inputChannels: d, outputChannels: d, kernelSize: k, padding: k / 2, groups: d,
                                         bias: c.convolutionBias)
        _norm.wrappedValue = BatchNorm(featureCount: d, eps: 1e-5)
        _pointwise2.wrappedValue = Conv1d(inputChannels: d, outputChannels: d, kernelSize: 1, bias: c.convolutionBias)
    }

    func callAsFunction(_ x: MLXArray, valid: MLXArray) -> MLXArray {
        let parts = split(pointwise1(x), parts: 2, axis: -1)
        var x = parts[0] * sigmoid(parts[1])
        x = x * valid[0..., 0..., .newAxis].asType(x.dtype)
        return pointwise2(silu(norm(depthwise(x))))
    }
}

private final class Subsampler: Module {
    /// Python's list: Conv2d, SiLU, then (depthwise Conv2d, pointwise Conv2d, SiLU) per further
    /// halving. Only the convolutions have weights (`layers.0`, `.2`, `.3`, `.5`, `.6`).
    @ModuleInfo(key: "layers") var layers: [Module]
    @ModuleInfo(key: "linear") var linear: Linear

    init(_ c: CohereNanoConfig.Encoder) {
        let k = c.subsamplingConvKernelSize, s = c.subsamplingConvStride, d = c.subsamplingConvChannels
        var layers: [Module] = [Conv2d(inputChannels: 1, outputChannels: d, kernelSize: .init(k), stride: .init(s), padding: .init(k / 2)),
                                SiLU()]
        let count = Int(log2(Double(c.subsamplingFactor)))
        for _ in 0..<(count - 1) {
            layers += [Conv2d(inputChannels: d, outputChannels: d, kernelSize: .init(k), stride: .init(s), padding: .init(k / 2), groups: d),
                       Conv2d(inputChannels: d, outputChannels: d, kernelSize: 1), SiLU()]
        }
        _layers.wrappedValue = layers
        var mels = c.numMelBins
        for _ in 0..<count { mels = (mels - 1) / s + 1 }
        _linear.wrappedValue = Linear(d * mels, c.hiddenSize)
    }

    func callAsFunction(_ input: MLXArray, length: Int) -> (MLXArray, Int) {
        var length = length
        var x = input * (MLXArray(0..<input.dim(1)) .< length)[.newAxis, 0..., .newAxis].asType(input.dtype)
        x = x[0..., 0..., 0..., .newAxis]
        for layer in layers {
            if let conv = layer as? Conv2d {
                x = conv(x)
                let stride = conv.stride.0
                if stride != 1 { length = (length - 1) / stride + 1 }
                let valid = MLXArray(0..<x.dim(1)) .< length
                x = x * valid[.newAxis, 0..., .newAxis, .newAxis].asType(x.dtype)
            } else {
                x = silu(x)
            }
        }
        // PyTorch's channel-major flattening within each time step.
        x = x.transposed(0, 1, 3, 2).reshaped(x.dim(0), x.dim(1), -1)
        return (linear(x), length)
    }
}

private final class EncoderLayer: Module {
    @ModuleInfo(key: "feed_forward1") var ff1: FeedForward
    @ModuleInfo(key: "feed_forward2") var ff2: FeedForward
    @ModuleInfo(key: "self_attn") var attention: Attention
    @ModuleInfo(key: "conv") var conv: Convolution
    @ModuleInfo(key: "norm_feed_forward1") var normFF1: RMSNorm
    @ModuleInfo(key: "norm_feed_forward2") var normFF2: RMSNorm
    @ModuleInfo(key: "norm_self_att") var normAttention: RMSNorm
    @ModuleInfo(key: "norm_conv") var normConv: RMSNorm

    init(_ c: CohereNanoConfig.Encoder) {
        let d = c.hiddenSize, heads = c.numAttentionHeads
        _ff1.wrappedValue = FeedForward(hidden: d, intermediate: c.intermediateSize, bias: c.mlpBias)
        _ff2.wrappedValue = FeedForward(hidden: d, intermediate: c.intermediateSize, bias: c.mlpBias)
        _attention.wrappedValue = Attention(AttentionShape(hidden: d, heads: heads, kvHeads: heads, headDim: d / heads,
                                                           bias: c.attentionBias, outBias: true, eps: c.rmsNormEps,
                                                           ropeBase: c.ropeParameters.ropeTheta), cross: false)
        _conv.wrappedValue = Convolution(c)
        _normFF1.wrappedValue = RMSNorm(dimensions: d, eps: c.rmsNormEps)
        _normFF2.wrappedValue = RMSNorm(dimensions: d, eps: c.rmsNormEps)
        _normAttention.wrappedValue = RMSNorm(dimensions: d, eps: c.rmsNormEps)
        _normConv.wrappedValue = RMSNorm(dimensions: d, eps: c.rmsNormEps)
    }

    func callAsFunction(_ x: MLXArray, valid: MLXArray) -> MLXArray {
        var x = x + 0.5 * ff1(normFF1(x))
        x = x + attention(normAttention(x), mask: .array(valid[0..., .newAxis, .newAxis, 0...]), cache: nil)
        x = x + conv(normConv(x), valid: valid)
        return x + 0.5 * ff2(normFF2(x))
    }
}

private final class Encoder: Module {
    @ModuleInfo(key: "subsampler") var subsampler: Subsampler
    @ModuleInfo(key: "layers") var layers: [EncoderLayer]
    @ModuleInfo(key: "out_norm") var outNorm: RMSNorm

    init(_ c: CohereNanoConfig.Encoder) {
        _subsampler.wrappedValue = Subsampler(c)
        _layers.wrappedValue = (0..<c.numHiddenLayers).map { _ in EncoderLayer(c) }
        _outNorm.wrappedValue = RMSNorm(dimensions: c.hiddenSize, eps: c.rmsNormEps)
    }

    /// The encoded audio and which of its frames are real (not padding).
    func callAsFunction(_ features: MLXArray, length: Int) -> (MLXArray, MLXArray) {
        var (x, length) = subsampler(features, length: length)
        let valid = (MLXArray(0..<x.dim(1)) .< length)[.newAxis, 0...]
        for layer in layers {
            x = layer(x, valid: valid)
            eval(x)
        }
        return (outNorm(x), valid)
    }
}

private final class DecoderLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttention: Attention
    @ModuleInfo(key: "encoder_attn") var crossAttention: Attention
    @ModuleInfo(key: "mlp") var mlp: FeedForward
    @ModuleInfo(key: "input_layernorm") var inputNorm: RMSNorm
    @ModuleInfo(key: "post_attention_layernorm") var crossNorm: RMSNorm
    @ModuleInfo(key: "final_layernorm") var finalNorm: RMSNorm

    init(_ c: CohereNanoConfig.Decoder) {
        let shape = AttentionShape(hidden: c.hiddenSize, heads: c.numAttentionHeads, kvHeads: c.numKeyValueHeads,
                                   headDim: c.headDim, bias: c.attentionBias, outBias: c.attentionBias, eps: c.rmsNormEps,
                                   ropeBase: c.ropeParameters.ropeTheta)
        _selfAttention.wrappedValue = Attention(shape, cross: false)
        _crossAttention.wrappedValue = Attention(AttentionShape(hidden: shape.hidden, heads: shape.heads, kvHeads: shape.heads,
                                                                headDim: shape.headDim, bias: shape.bias, outBias: shape.outBias,
                                                                eps: shape.eps, ropeBase: nil), cross: true)
        _mlp.wrappedValue = FeedForward(hidden: c.hiddenSize, intermediate: c.intermediateSize, bias: c.mlpBias)
        _inputNorm.wrappedValue = RMSNorm(dimensions: c.hiddenSize, eps: c.rmsNormEps)
        _crossNorm.wrappedValue = RMSNorm(dimensions: c.hiddenSize, eps: c.rmsNormEps)
        _finalNorm.wrappedValue = RMSNorm(dimensions: c.hiddenSize, eps: c.rmsNormEps)
    }

    func callAsFunction(_ x: MLXArray, memory: MLXArray, causal: Bool, valid: MLXArray, cache: CohereNanoKV) -> MLXArray {
        var x = x + selfAttention(inputNorm(x), mask: causal ? .causal : .none, cache: cache)
        x = x + crossAttention(crossNorm(x), mask: .array(valid[0..., .newAxis, .newAxis, 0...]), cache: cache, memory: memory)
        return x + mlp(finalNorm(x))
    }
}

private final class Decoder: Module {
    @ModuleInfo(key: "embed_tokens") var embed: Embedding
    @ModuleInfo(key: "layers") var layers: [DecoderLayer]
    @ModuleInfo(key: "norm") var norm: RMSNorm
    @ModuleInfo(key: "proj") var proj: Linear

    init(_ c: CohereNanoConfig.Decoder) {
        _embed.wrappedValue = Embedding(embeddingCount: c.vocabSize, dimensions: c.hiddenSize)
        _layers.wrappedValue = (0..<c.numHiddenLayers).map { _ in DecoderLayer(c) }
        _norm.wrappedValue = RMSNorm(dimensions: c.hiddenSize, eps: c.rmsNormEps)
        _proj.wrappedValue = Linear(c.encoderHiddenSize, c.hiddenSize, bias: false)
    }

    func callAsFunction(_ ids: MLXArray, memory: MLXArray, valid: MLXArray, cache: [CohereNanoKV]) -> MLXArray {
        var x = embed(ids)
        let causal = ids.dim(1) > 1
        for (layer, state) in zip(layers, cache) {
            x = layer(x, memory: memory, causal: causal, valid: valid, cache: state)
        }
        return norm(x)
    }
}

private final class Inner: Module {
    @ModuleInfo(key: "encoder") var encoder: Encoder
    @ModuleInfo(key: "decoder") var decoder: Decoder

    init(_ c: CohereNanoConfig) {
        _encoder.wrappedValue = Encoder(c.encoderConfig)
        _decoder.wrappedValue = Decoder(c.decoderConfig)
    }
}

/// The network: features in, logits out. `CohereNanoTranscriber` drives it.
final class CohereNanoModel: Module {
    @ModuleInfo(key: "model") fileprivate var inner: Inner
    let config: CohereNanoConfig

    init(_ config: CohereNanoConfig) {
        self.config = config
        _inner.wrappedValue = Inner(config)
    }

    /// Builds the network from a downloaded model folder: quantizes what the checkpoint has
    /// quantized, then loads every weight (strictly: a missing or unexpected one throws).
    static func load(_ directory: URL) throws -> CohereNanoModel {
        let config = try CohereNanoConfig.load(directory)
        let model = CohereNanoModel(config)
        var weights: [String: MLXArray] = [:]
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "safetensors" }
        for file in files {
            for (key, value) in try loadArrays(url: file) where key.hasPrefix("model.") {  // not the word-timestamp heads
                weights[key] = value
            }
        }
        if let q = config.quantization {
            quantize(model: model) { path, _ in
                weights["\(path).scales"] != nil ? (q.groupSize, q.bits, .affine) : nil
            }
        }
        try model.update(parameters: ModuleParameters.unflattened(weights), verify: .all)
        model.train(false)  // BatchNorm uses its running statistics
        eval(model)
        return model
    }

    /// The conv weights' type (bfloat16): features are cast to it, as Python does.
    var dtype: DType { (inner.encoder.subsampler.layers[0] as! Conv2d).weight.dtype }

    /// The decoder's view of the encoded audio, and which of its frames are real.
    func encode(_ features: MLXArray, length: Int) -> (memory: MLXArray, valid: MLXArray) {
        let (encoded, valid) = inner.encoder(features, length: length)
        return (inner.decoder.proj(encoded), valid)
    }

    func makeCache() -> [CohereNanoKV] { inner.decoder.layers.map { _ in CohereNanoKV() } }

    func decode(_ ids: MLXArray, memory: MLXArray, valid: MLXArray, cache: [CohereNanoKV]) -> MLXArray {
        let x = inner.decoder(ids, memory: memory, valid: valid, cache: cache)
        return inner.decoder.embed.asLinear(x)
    }
}
