import AVKit
import MediaPlayer
import SwiftUI
import UniformTypeIdentifiers

enum Medium: String, Codable, CaseIterable {
    case text = "读书"
    case audio = "听书"
    case video = "影视"
    var formats: [String] {
        switch self {
        case .text: return ["txt", "epub", "pdf", "md"]
        case .audio: return ["mp3", "m4a", "m4b", "aac", "wav", "flac", "aiff"]
        case .video: return ["mp4", "mov", "m4v", "mkv", "ts"]
        }
    }
    var icon: String {
        switch self {
        case .text: "book"
        case .audio: "headphones"
        case .video: "film"
        }
    }
}

struct Work: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let kind: Medium
    let ext: String
    static let root = URL.applicationSupportDirectory.appendingPathComponent("Media", isDirectory: true)
    var dir: URL { Self.root.appendingPathComponent(id, isDirectory: true) }
    var url: URL { dir.appendingPathComponent("original." + ext) }
    var metadata: URL { dir.appendingPathComponent("lines.v1") }
    var position: Int { UserDefaults.standard.integer(forKey: "line." + id) }
    var seconds: Double { UserDefaults.standard.double(forKey: "time." + id) }
    var last: Double { UserDefaults.standard.double(forKey: "last." + id) }
    func touch() { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "last." + id) }
    @concurrent func lines() async throws -> BookLines {
        try BookLines.open(metadata, legacy: dir.appendingPathComponent("lines.json"))
    }
    static func all() -> [Work] {
        ((try? Library.children(root)) ?? []).compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("item.json")),
                let work = try? JSONDecoder().decode(Work.self, from: data), work.id == folder.lastPathComponent
            else { return nil }
            return work
        }.sorted { $0.last > $1.last }
    }
    static func ingest(_ source: URL, named: String? = nil) throws -> Work {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let ext = source.pathExtension.lowercased()
        guard let kind = Medium.allCases.first(where: { $0.formats.contains(ext) }) else {
            throw ImportFailure("暂不支持此格式")
        }
        let item = Work(
            id: UUID().uuidString, title: named ?? source.deletingPathExtension().lastPathComponent, kind: kind,
            ext: ext)
        try FileManager.default.createDirectory(at: item.dir, withIntermediateDirectories: true)
        do {
            try FileManager.default.copyItem(at: source, to: item.url)
            if kind == .text {
                let pub = try Publication.load(item.url)
                try BookLines.write(pub.lines, to: item.metadata)
            }
            try JSONEncoder().encode(item).write(
                to: item.dir.appendingPathComponent("item.json"), options: .atomic)
            item.touch()
            return item
        } catch {
            try? FileManager.default.removeItem(at: item.dir)
            throw error
        }
    }
}

@MainActor final class MediaStore: ObservableObject {
    @Published private var allItems = Work.all()
    @Published private(set) var hiddenIDs = Set(UserDefaults.standard.stringArray(forKey: "hiddenItems") ?? []) {
        didSet { UserDefaults.standard.set(Array(hiddenIDs), forKey: "hiddenItems") }
    }
    var items: [Work] { allItems.filter { !hiddenIDs.contains($0.id) } }
    var hiddenItems: [Work] { allItems.filter { hiddenIDs.contains($0.id) } }
    func hide(_ id: String) { hiddenIDs.insert(id) }
    func restore(_ id: String) { hiddenIDs.remove(id) }
    func visibleBooks(_ books: [Book]) -> [Book] {
        books.filter { !hiddenIDs.contains($0.id.uuidString) }
    }
    @Published var problem: String?
    @Published var busy = false
    @Published var opened: Work?
    @Published var importKind: Medium?
    @Published var video: VideoSource?
    @Published var listening = false
    private var loadingSpeech: Task<Void, Never>?
    @Published var starIDs = Set(UserDefaults.standard.stringArray(forKey: "starWorks") ?? []) {
        didSet { UserDefaults.standard.set(Array(starIDs), forKey: "starWorks") }
    }
    func reload() { allItems = Work.all() }
    func add(_ urls: [URL]) async {
        busy = true
        defer {
            busy = false
            reload()
        }
        for url in urls {
            do { _ = try await Task.detached { try Work.ingest(url) }.value } catch {
                problem = url.lastPathComponent + " · " + error.localizedDescription
            }
        }
    }
    func open(_ item: Work, listen: Bool = false, deck: Deck) {
        loadingSpeech?.cancel()
        item.touch()
        if item.kind == .video {
            deck.pause()
            video = VideoSource(id: item.id, title: item.title, url: item.url, isHidden: hiddenIDs.contains(item.id))
        } else if listen && item.kind == .text && deck.work?.id != item.id {
            loadingSpeech = Task {
                do {
                    let lines = try await item.lines()
                    try Task.checkCancellation()
                    guard items.contains(item) else { return }
                    try deck.start(item, lines: lines)
                    listening = true
                } catch is CancellationError {
                } catch { problem = error.localizedDescription }
            }
        } else if listen || item.kind == .audio {
            do {
                if deck.work?.id != item.id { try deck.start(item) } else if !deck.playing { deck.play() }
                listening = true
            } catch { problem = error.localizedDescription }
        } else {
            opened = item
        }
        reload()
    }
}

func clockText(_ time: Double) -> String {
    let n = time.isFinite ? Int(max(0, min(time, 1e8))) : 0
    return n >= 3600
        ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
        : String(format: "%02d:%02d", n / 60, n % 60)
}

@MainActor final class Deck: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var work: Work?
    @Published var playing = false
    @Published var index = 0
    @Published var elapsed = 0.0
    @Published var duration = 0.0
    @Published var message: String?
    @Published var sleepUntil: Date?
    @Published var stopAtChapter = false
    @Published var voice = Narrator(rawValue: UserDefaults.standard.string(forKey: "narratorVoice") ?? "") ?? .female {
        didSet {
            guard oldValue != voice else { return }
            UserDefaults.standard.set(voice.rawValue, forKey: "narratorVoice")
            if work?.kind == .text { seek(index) }
        }
    }
    @Published var speed: Float = 1 {
        didSet { if let player { if playing { player.rate = speed } } else { neural?.rate = speed } }
    }
    private(set) var lines = BookLines()
    private var player: AVPlayer?
    private var neural: AVAudioPlayer?
    private var generation: Task<Void, Never>?
    @Published var generating = false
    @Published var hasNeuralAudio = false
    // A prefetched or still-generating clip must never move the highlight.
    private var preparedSentence: NSRange?
    var spokenSentence: NSRange? { hasNeuralAudio ? preparedSentence : nil }
    private var phrases = [SpeechPhrase]()
    private typealias Buffered = (index: Int, text: String, task: Task<Data, Error>)
    private var prefetched: [Buffered] = []
    private func clearBuffer() {
        prefetched.forEach { $0.task.cancel() }
        prefetched.removeAll()
    }
    private func cancelVoice() {
        clearBuffer()
        phrases.removeAll()
        generation?.cancel()
        generation = nil
        generating = false
        hasNeuralAudio = false
        preparedSentence = nil
        neural?.stop()
        neural = nil
    }
    // Queue up to six phrases in reading order.
    private func prefetch() {
        var next = index
        var upcoming = phrases.prefix(6).map { (index, $0.text) }
        while upcoming.count < 6 && next + 1 < lines.count && next - index < 100 {
            next += 1
            if stopAtChapter && lines[next].heading { break }
            let parts = BookSpeech.phrases(lines[next].text)
            upcoming += parts.prefix(6 - upcoming.count).map { (next, $0.text) }
        }
        if prefetched.count > upcoming.count {
            prefetched[upcoming.count...].forEach { $0.task.cancel() }
            prefetched.removeLast(prefetched.count - upcoming.count)
        }
        for (line, text) in upcoming.dropFirst(prefetched.count) {
            let previous = prefetched.last?.task
            let choice = voice
            let task = Task<Data, Error> {
                _ = await previous?.result
                try Task.checkCancellation()
                return try await BookSpeech.shared.synthesize(text, voice: choice)
            }
            prefetched.append((line, text, task))
        }
    }
    private func offline() {
        guard !phrases.isEmpty else { advance(); return }
        let phrase = phrases.removeFirst()
        let text = phrase.text
        let ready = prefetched.isEmpty ? nil : prefetched.removeFirst()
        generation?.cancel()
        message = nil
        generating = true
        generation = Task {
            do {
                let data: Data
                if let ready, ready.index == index, ready.text == text {
                    data = try await withTaskCancellationHandler {
                        try await ready.task.value
                    } onCancel: { ready.task.cancel() }
                } else {
                    ready?.task.cancel()
                    clearBuffer()
                    data = try await BookSpeech.shared.synthesize(text, voice: voice)
                }
                try Task.checkCancellation()
                let audio = try AVAudioPlayer(data: data)
                audio.delegate = self
                audio.enableRate = true
                audio.rate = speed
                neural = audio
                preparedSentence = phrase.sentence
                generating = false
                if playing {
                    guard audio.duration > 0, audio.play() else { throw ImportFailure("无法播放朗读音频") }
                    hasNeuralAudio = true
                }
                prefetch()
            } catch {
                if !Task.isCancelled {
                    generating = false
                    cancelVoice()
                    playing = false
                    message = error.localizedDescription
                    now()
                }
            }
        }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.neural === player else { return }
            self.hasNeuralAudio = false
            self.preparedSentence = nil
            self.neural = nil
            if self.phrases.isEmpty { self.advance() } else { self.offline() }
        }
    }
    private var observer: Any?
    private var timer: Timer?
    private var interruption: NSObjectProtocol?
    override init() {
        super.init()
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            if note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                == AVAudioSession.InterruptionType.began.rawValue
            {
                Task { @MainActor in self?.pause() }
            }
        }
        let remote = MPRemoteCommandCenter.shared()
        for (cmd, action) in [
            (remote.playCommand, 0), (remote.pauseCommand, 1), (remote.nextTrackCommand, 2),
            (remote.previousTrackCommand, 3), (remote.togglePlayPauseCommand, 4),
        ] {
            cmd.addTarget { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    switch action {
                    case 0: self.play()
                    case 1: self.pause()
                    case 4: self.toggle()
                    default: self.skip(action == 2 ? 1 : -1)
                    }
                }
                return .success
            }
        }
    }
    func start(_ item: Work, lines content: BookLines = BookLines(), at: Int? = nil) throws {
        if item.kind == .text
            && !content.contains(where: { BookSpeech.readable($0.text) && ($0.pdfPage == nil || !$0.heading) })
        {
            throw ImportFailure("未找到可朗读的中文，扫描版 PDF 需要先识别文字")
        }
        close()
        if item.kind == .text && speed != 1 { speed = 1 }
        work = item
        item.touch()
        lines = content
        if item.kind == .audio {
            let p = AVPlayer(url: item.url)
            player = p
            elapsed = item.seconds
            p.seek(to: CMTime(seconds: elapsed, preferredTimescale: 600))
            observer = p.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
            ) { [weak self, weak p] time in
                Task { @MainActor in
                    guard let self, let p, self.player === p, time.seconds.isFinite else { return }
                    if let d = p.currentItem?.duration.seconds, d.isFinite { self.duration = d }
                    self.elapsed = time.seconds
                    UserDefaults.standard.set(time.seconds, forKey: "time." + item.id)
                    if self.duration > 0 && time.seconds >= self.duration - 0.1 {
                        self.pause()
                        self.scrub(0)
                    }
                    self.now()
                }
            }
        } else {
            index = min(max(0, at ?? item.position), lines.count - 1)
        }
        play()
    }
    func now() {
        guard let work else { return }
        if UserDefaults.standard.stringArray(forKey: "hiddenItems")?.contains(work.id) == true {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: work.title, MPNowPlayingInfoPropertyPlaybackRate: playing ? speed : 0,
        ]
        if player != nil {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        } else if lines.indices.contains(index) {
            info[MPMediaItemPropertyArtist] = String(lines[index].text.prefix(40))
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    func play() {
        guard work != nil, !playing else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        } catch {
            message = error.localizedDescription
            return
        }
        playing = true
        if let player {
            player.playImmediately(atRate: speed)
        } else if let neural {
            hasNeuralAudio = neural.play()
        } else if generating {
            return
        } else {
            speak()
        }
        now()
    }
    func speak() {
        guard let work else { return }
        while lines.indices.contains(index) && !BookSpeech.readable(lines[index].text) { index += 1 }
        guard lines.indices.contains(index) else {
            index = max(0, lines.count - 1)
            playing = false
            now()
            return
        }
        UserDefaults.standard.set(index, forKey: "line." + work.id)
        let text = lines[index].text
        phrases = BookSpeech.phrases(text)
        offline()
        now()
    }
    private func advance() {
        guard self.playing else { return }
        if self.index + 1 >= self.lines.count {
            self.playing = false
            self.now()
            return
        }
        self.index += 1
        if self.stopAtChapter && self.lines[self.index].heading {
            self.stopAtChapter = false
            self.seek(self.index, resume: false)
        } else {
            self.speak()
        }
    }
    func pause() {
        guard playing else { return }
        playing = false
        neural?.pause()
        player?.pause()
        now()
    }
    func toggle() { playing ? pause() : play() }
    func close() {
        pause()
        cancelVoice()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        player = nil
        work = nil
        lines = BookLines()
        index = 0
        duration = 0
        elapsed = 0
        sleep(0)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    func seek(_ line: Int, resume: Bool? = nil) {
        guard let work, !lines.isEmpty else { return }
        let active = resume ?? playing
        cancelVoice()
        index = min(max(0, line), lines.count - 1)
        UserDefaults.standard.set(index, forKey: "line." + work.id)
        playing = false
        if active { play() } else { now() }
    }
    func scrub(_ value: Double) {
        elapsed = min(duration, max(0, value))
        player?.seek(to: CMTime(seconds: elapsed, preferredTimescale: 600))
    }
    func skip(_ delta: Int) {
        if player != nil { scrub(elapsed + Double(delta * 15)) } else { seek(index + delta) }
    }
    func sleep(_ minutes: Int) {
        timer?.invalidate()
        stopAtChapter = minutes == -1
        if neural != nil { prefetch() }
        sleepUntil = nil
        guard minutes > 0 else { return }
        let interval = Double(minutes * 60)
        sleepUntil = Date().addingTimeInterval(interval)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.pause()
                self?.sleepUntil = nil
            }
        }
    }
}
