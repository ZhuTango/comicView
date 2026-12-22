import Foundation

// Speaker IDs are specific to the 103-speaker Kokoro v1.1 release.
enum Narrator: String, CaseIterable {
    case female = "女声 1"
    case femaleAlt = "女声 2"
    case male = "男声 1"
    case maleAlt = "男声 2"

    case serena = "柔和女声"
    case uncleFu = "醇厚男声"

    case qwenSerena = "Serena 女声"
    case qwenUncle = "Uncle Fu 男声"

    case qwenSerena8 = "Serena 女声 · 8bit"
    case qwenUncle8 = "Uncle Fu 男声 · 8bit"

    var qwenBits: Int32? {
        switch self {
        case .qwenSerena, .qwenUncle: return 4
        case .qwenSerena8, .qwenUncle8: return 8
        default: return nil
        }
    }
    var label: String { qwenBits == 4 ? rawValue + " · 4bit" : rawValue }

    var qwenID: Int32? {
        switch self {
        case .qwenSerena, .qwenSerena8: return 3066
        case .qwenUncle, .qwenUncle8: return 3010
        default: return nil
        }
    }

    var reference: String? {
        switch self {
        case .serena: return "Serena.bin"
        case .uncleFu: return "Uncle_Fu.bin"
        default: return nil
        }
    }
    var model: String {
        if let qwenBits { return "Qwen3-TTS 1.7B · \(qwenBits)bit" }
        return reference == nil ? "Kokoro 1.1" : "Fish Speech 1.5"
    }

    var speaker: Int32? {
        switch self {
        case .female: return 3
        case .femaleAlt: return 20
        case .male: return 60
        case .maleAlt: return 58
        default: return nil
        }
    }
}

actor BookSpeech {
    static let shared = BookSpeech()
    private var qwen: QwenEngine?
    private var fish: FishEngine?
    private var engine: OpaquePointer?
    deinit {
        if let engine { SherpaOnnxDestroyOfflineTts(engine) }
    }

    func prepareForReading(_ voice: Narrator) throws {
        try Task.checkCancellation()
        if let bits = voice.qwenBits {
            if let engine { SherpaOnnxDestroyOfflineTts(engine); self.engine = nil }
            fish = nil
            if qwen?.bits != bits {
                qwen = nil
                qwen = try QwenEngine(bits: bits)
            }
            return
        }
        qwen = nil
        if let reference = voice.reference {
            if let engine { SherpaOnnxDestroyOfflineTts(engine); self.engine = nil }
            if let fish { try fish.select(reference) } else { fish = try FishEngine(reference) }
            return
        }
        fish = nil
        guard engine == nil else { return }
        let root = Bundle.main.bundleURL.appendingPathComponent("Kokoro")
        func path(_ name: String) -> String { root.appendingPathComponent(name).path }
        let model = path("model.int8.onnx")
        let lexicons = ["lexicon-us-en.txt", "lexicon-zh.txt"].map(path)
        let rules = ["date-zh.fst", "phone-zh.fst", "number-zh.fst"].map(path)
        let files = [model, path("voices.bin"), path("tokens.txt"), path("espeak-ng-data")]
        guard (files + lexicons + rules).allSatisfy({ FileManager.default.fileExists(atPath: $0) })
        else { throw ImportFailure("离线朗读资源不完整，请重新安装漫卷") }

        // Keep all C strings alive until the native constructor has copied its config.
        let strings = (files + [lexicons.joined(separator: ","), rules.joined(separator: ","), "cpu"]).map { strdup($0) }
        defer { strings.forEach { free($0) } }
        guard !strings.contains(nil) else { throw ImportFailure("没有足够内存载入朗读模型") }
        var config = SherpaOnnxOfflineTtsConfig()
        config.model.kokoro.model = UnsafePointer(strings[0])
        config.model.kokoro.voices = UnsafePointer(strings[1])
        config.model.kokoro.tokens = UnsafePointer(strings[2])
        config.model.kokoro.data_dir = UnsafePointer(strings[3])
        config.model.kokoro.lexicon = UnsafePointer(strings[4])
        config.model.kokoro.length_scale = 1
        config.rule_fsts = UnsafePointer(strings[5])
        config.model.provider = UnsafePointer(strings[6])
        config.model.num_threads = 2
        config.max_num_sentences = 1
        config.silence_scale = 0.2
        guard let handle = SherpaOnnxCreateOfflineTts(&config) else { throw ImportFailure("无法载入离线朗读模型") }
        engine = handle
    }

    func synthesize(_ text: String, voice: Narrator) throws -> Data {
        try Task.checkCancellation()
        let key = (voice.rawValue + ":" + text) as NSString
        if let hit = cache.object(forKey: key) { return hit as Data }
        try prepareForReading(voice)
        let wave: Data
        if let qwen, let id = voice.qwenID {
            wave = try qwen.synthesize(text, speaker: id)
        } else if let fish {
            wave = try fish.synthesize(text)
        } else if let speaker = voice.speaker {
            wave = try kokoro(text, speaker: speaker)
        } else { throw ImportFailure("无法加载当前声音") }
        #if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains("-voiceFixture"), text == Self.voiceSample {
            try wave.write(to: URL.documentsDirectory.appendingPathComponent(voice.label + ".wav"))
        }
        #endif
        cache.setObject(wave as NSData, forKey: key, cost: wave.count)
        return wave
    }

    private func kokoro(_ text: String, speaker: Int32) throws -> Data {
        try Task.checkCancellation()
        guard let engine, speaker < SherpaOnnxOfflineTtsNumSpeakers(engine)
        else { throw ImportFailure("请切换其他朗读声音") }
        var config = SherpaOnnxGenerationConfig()
        config.sid = speaker
        config.speed = 1
        config.silence_scale = 0.2
        let failure = ImportFailure("本段未生成有效语音，请重试或跳到下一段")
        guard let result = SherpaOnnxOfflineTtsGenerateWithConfig(engine, text, &config, nil, nil)
        else { throw failure }
        defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(result) }
        try Task.checkCancellation()
        let audio = result.pointee
        guard audio.n > 0, audio.sample_rate > 0, let samples = audio.samples else { throw failure }
        // Leave headroom for emphasis and keep quiet speakers near the same level.
        let pcm = UnsafeBufferPointer(start: samples, count: Int(audio.n))
        var energy: Float = 0
        var peak: Float = 0
        for value in pcm {
            energy += value * value
            peak = max(peak, abs(value))
        }
        let rms = sqrt(energy / Float(audio.n))
        guard rms.isFinite, rms > 0.0001 else { throw failure }
        let gain = min(2, 0.10 / rms, 0.94 / peak)
        let normalized = pcm.map { $0 * gain }
        var wave = Data(count: Int(SherpaOnnxWaveFileSize(audio.n)))
        wave.withUnsafeMutableBytes { bytes in
            SherpaOnnxWriteWaveToBuffer(normalized, audio.n, audio.sample_rate, bytes.bindMemory(to: CChar.self).baseAddress)
        }
        return wave
    }

    private let cache: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>()
        c.totalCostLimit = 20 * 1024 * 1024
        c.countLimit = 32
        return c
    }()
    nonisolated static func readable(_ text: String) -> Bool { SpeechPhrase.readable(text) }
    nonisolated static func phrases(_ text: String) -> [SpeechPhrase] {
        #if DEBUG && targetEnvironment(simulator)
        // Keep the two-sentence recording used for voice comparisons intact.
        if CommandLine.arguments.contains("-voiceFixture"), text == voiceSample {
            return [SpeechPhrase(text: text, sentence: NSRange(location: 0, length: text.utf16.count))]
        }
        #endif
        return SpeechPhrase.split(text)
    }
    #if DEBUG && targetEnvironment(simulator)
    private nonisolated static let voiceSample = "一条蜿蜒的小路穿过林间，通向远处的海岸。微风吹过松树，溪流渐渐清晰。"
    #endif
}
