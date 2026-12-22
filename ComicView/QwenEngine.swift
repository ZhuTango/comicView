import CoreML
import Foundation

// Qwen2 byte-level BPE. Only the fixed chat template may introduce special tokens.
struct QwenTokenizer {
    private let bytes: [Int32]
    private var merges = [Int64: (rank: Int, token: Int32)]()
    private let pattern = try! NSRegularExpression(
        pattern: #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#)
    private static func pair(_ a: Int32, _ b: Int32) -> Int64 {
        Int64(a) << 32 | Int64(b)
    }
    init(_ url: URL) throws {
        let data = try Data(contentsOf: url)
        guard data.count == 1817668 else { throw ImportFailure("Qwen 分词表不完整") }
        let values = data.withUnsafeBytes { Array($0.bindMemory(to: Int32.self)) }
        bytes = Array(values.prefix(256))
        merges.reserveCapacity(values.count / 3)
        for i in stride(from: 256, to: values.count, by: 3) {
            merges[Self.pair(values[i], values[i+1])] = (i, values[i+2])
        }
    }
    func encode(_ text: String) -> [Int32] {
        var result = [Int32]()
        let source = text as NSString
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            var ids = source.substring(with: match.range).utf8.map { bytes[Int($0)] }
            while ids.count > 1 {
                var rank = Int.max, index = 0, token: Int32 = 0
                for i in 1..<ids.count {
                    if let m = merges[Self.pair(ids[i-1], ids[i])], m.rank < rank {
                        rank = m.rank
                        index = i
                        token = m.token
                    }
                }
                if index == 0 { break }
                ids[index-1] = token
                ids.remove(at: index)
            }
            result += ids
        }
        return result
    }
}

final class QwenEngine {
    private let model: UnsafeMutableRawPointer
    private let tokenizer: QwenTokenizer
    private let decoder: MLModel
    private let table: Data
    private let prefix: [Int32]
    private var prefixReady = false

    let bits: Int32
    init(bits: Int32) throws {
        self.bits = bits
        let root = Bundle.main.bundleURL.appendingPathComponent("Qwen")
        guard let url = Bundle.main.url(forResource: "QwenDecoder", withExtension: "mlmodelc")
        else { throw ImportFailure("缺少 Qwen 语音解码器") }
        let tokenizer = try QwenTokenizer(root.appendingPathComponent("bpe.bin"))
        self.tokenizer = tokenizer
        let style = "像在身旁讲故事，平静亲切，句中自然停顿，收尾轻一些"
        prefix = [151644, 872, 198] + tokenizer.encode(style) + [151645, 198, 151644, 77091, 198]
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        decoder = try MLModel(contentsOf: url, configuration: config)
        table = try Data(contentsOf: root.appendingPathComponent("rvq.bin"), options: .mappedIfSafe)
        guard table.count == 16*2048*512*4,
              let handle = qwen_open(root.appendingPathComponent("q\(bits).bin").path, bits)
        else { throw ImportFailure("无法载入 Qwen3-TTS 1.7B \(bits)bit 权重") }
        model = handle
    }
    deinit { qwen_close(model) }

    func synthesize(_ text: String, speaker: Int32) throws -> Data {
        let tokens = tokenizer.encode(text)
        guard !tokens.isEmpty, tokens.count <= 480 else { throw ImportFailure("请缩短 Qwen 朗读段落") }
        // The KV cache before the speaker ID is identical for all passages.
        guard qwen_reset(model, prefixReady ? Int32(prefix.count + 3) : 0) == 0
        else { throw ImportFailure("Qwen 上下文重置失败") }
        func feed(_ id: Int32, _ codec: Int32 = -1) throws {
            try Task.checkCancellation()
            guard qwen_feed(model, id, codec) == 0 else { throw ImportFailure("Qwen 文本编码失败") }
        }
        if !prefixReady {
            for id in prefix { try feed(id) }
            for id: Int32 in [2155, 2156, 2157] { try feed(151671, id) }
            prefixReady = true
        }
        try feed(151671, speaker)
        try feed(151672, 2148)
        for id in tokens { try feed(id, 2148) }
        try feed(151673, 2148)
        try feed(151671, 2149)

        let failure = ImportFailure("Qwen 未生成完整语音，请重试或切换声音")
        var codes = [Int32](), row = [Int32](repeating: 0, count: 16)
        var ended = false
        for _ in 0..<max(128, min(4096, 64 + 9 * text.unicodeScalars.count)) {
            try Task.checkCancellation()
            let status = qwen_next(model, &row)
            if status == 0 { ended = true; break }
            guard status == 1 else { throw failure }
            codes += row
        }
        guard ended, !codes.isEmpty else { throw failure }
        let samples = try decode(codes)
        guard samples.allSatisfy({ $0.isFinite }), samples.contains(where: { abs($0) > 0.001 })
        else { throw failure }
        var wave = Data(count: Int(SherpaOnnxWaveFileSize(Int32(samples.count))))
        wave.withUnsafeMutableBytes { bytes in
            SherpaOnnxWriteWaveToBuffer(samples, Int32(samples.count), 24000, bytes.bindMemory(to: CChar.self).baseAddress)
        }
        return wave
    }

    private func decode(_ codes: [Int32]) throws -> [Float] {
        var pcm = [Float]()
        let frames = codes.count / 16
        // Causal decoding. Carry up to 32 frames of history and discard their audio.
        for start in stride(from: 0, to: frames, by: 32) {
            try Task.checkCancellation()
            try autoreleasepool {
                let begin = max(0, start - 32), end = min(frames, start + 32)
                let features = try MLMultiArray(shape: [1,512,64], dataType: .float32)
                let x = features.dataPointer.assumingMemoryBound(to: Float.self)
                x.update(repeating: 0, count: features.count)
                table.withUnsafeBytes { data in
                    let values = data.bindMemory(to: Float.self)
                    for frame in begin..<end {
                        for group in 0..<16 {
                            let row = (group * 2048 + Int(codes[frame*16+group])) * 512
                            for i in 0..<512 { x[i*64+frame-begin] += values[row+i] }
                        }
                    }
                }
                let input = try MLDictionaryFeatureProvider(dictionary: ["features": features])
                guard let audio = try decoder.prediction(from: input).featureValue(for: "audio")?.multiArrayValue,
                      audio.dataType == .float32, audio.count == 64*1920, audio.strides.last == 1
                else { throw ImportFailure("Qwen 语音解码失败") }
                let output = audio.dataPointer.assumingMemoryBound(to: Float.self)
                pcm += UnsafeBufferPointer(start: output + (start-begin)*1920, count: (end-start)*1920)
            }
        }
        return pcm
    }
}
