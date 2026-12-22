import CoreML
import Foundation

// Fish Speech 1.5 uses byte-pair ranks, with special tokens only in the conversation template.
private struct FishTokenizer {
    private var ranks = [Data: Int32]()
    private let pattern = try! NSRegularExpression(
        pattern: #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|\p{P}|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(\?!\S)|\s+"#)
    init(_ file: URL) throws {
        let contents = try String(contentsOf: file, encoding: .utf8)
        ranks.reserveCapacity(100000)
        for line in contents.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count == 2, let bytes = Data(base64Encoded: String(fields[0])),
                  let rank = Int32(fields[1]) else { throw ImportFailure("Fish 分词表损坏") }
            ranks[bytes] = rank
        }
        guard ranks.count == 100000 else { throw ImportFailure("Fish 分词表不完整") }
    }
    func encode(_ text: String) -> [Int32] {
        var result = [Int32]()
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let bytes = Data(text[range].utf8)
            if let rank = ranks[bytes] { result.append(rank); continue }
            var parts = bytes.map { Data([$0]) }
            while parts.count > 1 {
                var best = Int32.max, index = 0
                for i in 1..<parts.count {
                    if let rank = ranks[parts[i-1] + parts[i]], rank < best { best = rank; index = i }
                }
                if index == 0 { break }
                parts[index-1].append(parts[index])
                parts.remove(at: index)
            }
            result += parts.compactMap { ranks[$0] }
        }
        return result
    }
}

final class FishEngine {
    let model: UnsafeMutableRawPointer
    private let tokenizer: FishTokenizer
    let decoder: MLModel
    let table: [Float]
    var capacity: Int
    var voice: String
    let user: [Int32] = [100003, 27898, 10]
    let assistant: [Int32] = [100004, 100003, 1169, 65349, 10, 100010]
    init(_ voice: String) throws {
        self.voice = voice
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("FishMac"),
              let url = Bundle.main.url(forResource: "Firefly", withExtension: "mlmodelc")
        else { throw ImportFailure("缺少 Fish Speech 1.5 资源") }
        tokenizer = try FishTokenizer(root.appendingPathComponent("tokenizer.tiktoken"))
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        decoder = try MLModel(contentsOf: url, configuration: config)
        table = try Data(contentsOf: root.appendingPathComponent("fsq.bin")).withUnsafeBytes {
            Array($0.bindMemory(to: Float.self))
        }
        guard table.count == 8*1000*64, let handle = fish_open(root.appendingPathComponent("fish.bin").path)
        else { throw ImportFailure("无法载入 Fish Speech 1.5") }
        let remaining = fish_load_prefix(handle, root.appendingPathComponent(voice).path)
        guard remaining > 0 else {
            fish_close(handle)
            throw ImportFailure("无法载入 Fish 朗读样本")
        }
        capacity = Int(remaining)
        model = handle
    }
    deinit { fish_close(model) }
    func select(_ next: String) throws {
        guard next != voice else { return }
        guard let url = Bundle.main.url(forResource: next, withExtension: nil, subdirectory: "FishMac")
        else { throw ImportFailure("缺少音色文件") }
        let remaining = fish_load_prefix(model, url.path)
        guard remaining > 0 else { throw ImportFailure("无法切换音色") }
        capacity = Int(remaining)
        voice = next
    }

    func feed(_ tokens: [Int32]) throws {
        for id in tokens {
            try Task.checkCancellation()
            guard fish_input(model, id, nil) == 0 else { throw ImportFailure("朗读文本过长") }
        }
    }
    func decode(_ codes: [Int32]) throws -> [Float] {
        var pcm = [Float]()
        // Firefly is causal. Carry 16 frames across each 48-frame boundary.
        let frames = codes.count / 8
        for start in stride(from: 0, to: frames, by: 48) {
            try Task.checkCancellation()
            try autoreleasepool {
                let begin = max(0, start - 16), end = min(frames, start + 48)
                let features = try MLMultiArray(shape: [1,512,64], dataType: .float32)
                let x = features.dataPointer.assumingMemoryBound(to: Float.self)
                x.update(repeating: 0, count: features.count)
                for frame in begin..<end {
                    for group in 0..<8 {
                        let row = (group * 1000 + Int(codes[frame*8+group])) * 64
                        for i in 0..<64 { x[(group*64+i)*64+frame-begin] = table[row+i] }
                    }
                }
                let input = try MLDictionaryFeatureProvider(dictionary: ["features": features])
                guard let audio = try decoder.prediction(from: input).featureValue(for: "audio")?.multiArrayValue,
                      audio.dataType == .float32, audio.count == 131072, audio.strides.last == 1
                else { throw ImportFailure("Fish 音频解码失败") }
                let y = audio.dataPointer.assumingMemoryBound(to: Float.self)
                pcm += UnsafeBufferPointer(start: y + (start-begin)*2048, count: (end-start)*2048)
            }
        }
        return pcm
    }
    // Match fish_speech.text.split_text: subdivide only overlong pieces,
    // then pack them to chunk_length in UTF-8 bytes.
    static func split(_ text: String) -> [String] {
        let limit = 150
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[‘’]", with: "'", options: .regularExpression)
            .replacingOccurrences(of: #"[\x{1F300}-\x{1F64F}\x{1F680}-\x{1F6FF}\x{1F1E0}-\x{1F1FF}]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: ",{2,}", with: ",", options: .regularExpression)
        var pieces = [cleaned.replacingOccurrences(of: #"(\d+)\.(\d+)"#, with: "<$1_f_$2>", options: .regularExpression)]
        for delimiters in [".!?。！？", ",，", " ", ""] {
            pieces = pieces.flatMap { piece -> [String] in
                guard piece.utf8.count > limit else { return [piece] }
                var result = [String](), current = ""
                for c in piece {
                    current.append(c)
                    if delimiters.isEmpty ? current.utf8.count >= limit : delimiters.contains(c) {
                        result.append(current)
                        current = ""
                    }
                }
                if !current.isEmpty { result.append(current) }
                return result
            }
            if delimiters == ".!?。！？" {
                pieces = pieces.map { $0.replacingOccurrences(of: #"<(\d+)_f_(\d+)>"#, with: "$1.$2", options: .regularExpression) }
            }
        }
        var packed = [String]()
        for piece in pieces {
            if let last = packed.last, last.utf8.count + piece.utf8.count <= limit {
                packed[packed.count - 1] += piece
            } else { packed.append(piece) }
        }
        return packed.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    func synthesize(_ text: String) throws -> Data {
        var samples = [Float]()
        for part in Self.split(text) where BookSpeech.readable(part) {
            try Task.checkCancellation()
            let values = try render(part, continuation: !samples.isEmpty)
            samples += values
        }
        guard !samples.isEmpty else { throw ImportFailure("本段没有可朗读的内容") }
        var wave = Data(count: Int(SherpaOnnxWaveFileSize(Int32(samples.count))))
        wave.withUnsafeMutableBytes { bytes in
            SherpaOnnxWriteWaveToBuffer(samples, Int32(samples.count), 24000, bytes.bindMemory(to: CChar.self).baseAddress)
        }
        return wave
    }

    private func render(_ text: String, continuation: Bool) throws -> [Float] {
        let tokens = user + tokenizer.encode(text) + assistant
        guard tokens.count + 1024 <= capacity else { throw ImportFailure("朗读文本过长") }
        fish_reset(model, .random(in: .min ... .max), continuation ? 1 : 0, Int32(tokens.count))
        try feed(tokens)
        var codes = [Int32](), row = [Int32](repeating: 0, count: 8)
        var ended = false
        for frame in 0..<1024 {
            try Task.checkCancellation()
            let status = fish_next(model, &row)
            guard status >= 0 else { throw ImportFailure("Fish 生成失败") }
            if frame > 0 { codes += row }
            if status == 0 { ended = true; break }
        }
        let failure = ImportFailure("Fish 未生成有效语音，请重试或切换声音")
        guard ended, !codes.isEmpty else { throw failure }
        let pcm = try decode(codes)
        try Task.checkCancellation()
        guard pcm.allSatisfy({ $0.isFinite }), pcm.contains(where: { abs($0) > 0.001 }) else { throw failure }
        var samples = [Float](repeating: 0, count: (pcm.count * 80 + 146) / 147)
        fish_resample(pcm, Int32(pcm.count), &samples)
        return samples
    }
}
