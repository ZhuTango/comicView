import AVKit
import SwiftUI

struct VideoSource: Identifiable {
    let id: String
    let title: String
    let url: URL
    var isHidden = false
    var referer: String?
    var film: Film?
    var episodes: [Episode] = []
    static func remote(_ ep: Episode, film: Film, episodes: [Episode]) async throws -> VideoSource {
        let req = try await Screen.resolve(ep)
        guard let url = req.url else { throw ImportFailure("无法播放这个片源") }
        return VideoSource(
            id: ep.id, title: ep.name, url: url, referer: req.value(forHTTPHeaderField: "Referer"), film: film,
            episodes: episodes)
    }
}

struct PlayerCanvas: UIViewControllerRepresentable {
    let player: AVPlayer
    let isHidden: Bool
    // Attach to the player itself so native subtitle, PiP and scrubber controls remain available.
    final class Gestures: NSObject, UIGestureRecognizerDelegate {
        weak var player: AVPlayer?
        var initialRate: Float = 1

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = gestureRecognizer.view else { return false }
            let y = touch.location(in: view).y
            return y > 78 && y < view.bounds.height - 105 && !(touch.view is UIControl)
        }
        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view, let p = player else { return }
            let ratio = gesture.location(in: view).x / max(1, view.bounds.width)
            if ratio < 0.33 || ratio > 0.67 {
                let t = p.currentTime().seconds
                guard t.isFinite else { return }
                p.seek(to: CMTime(seconds: max(0, t + (ratio < 0.33 ? -10 : 10)), preferredTimescale: 600))
            } else {
                p.rate == 0 ? p.play() : p.pause()
            }
        }
        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            guard let p = player else { return }
            if gesture.state == .began {
                initialRate = p.rate
                p.rate = 2
            } else if [.cancelled, .ended, .failed].contains(gesture.state) {
                p.rate = initialRate
            }
        }
    }
    func makeCoordinator() -> Gestures { Gestures() }
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        let coordinator = context.coordinator
        coordinator.player = player

        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Gestures.tap(_:)))
        tap.numberOfTapsRequired = 2
        let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Gestures.hold(_:)))
        for gesture in [tap, hold] {
            gesture.delegate = coordinator
            vc.view.addGestureRecognizer(gesture)
        }
        vc.allowsPictureInPicturePlayback = !isHidden
        vc.updatesNowPlayingInfoCenter = !isHidden
        vc.canStartPictureInPictureAutomaticallyFromInline = !isHidden
        return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player {
            vc.player = player
            context.coordinator.player = player
        }
    }
}

struct Theater: View {
    @State var source: VideoSource
    @EnvironmentObject var cinema: Cinema
    @Environment(\.dismiss) var dismiss
    @State private var player = AVPlayer()
    @State private var alternate = false
    private var prefersAlternate: Bool {
        ["mkv", "ts", "webm", "avi"].contains(source.url.pathExtension.lowercased())
            || ["mkv", "ts"].contains(current?.ext ?? "")
            || (!accelerate && current?.name.lowercased().contains("60fps") == true)
    }
    private var useAlternate: Bool { alternate || prefersAlternate }
    @State private var ranges: HEVCRanges?
    @State private var failure = ""
    @State private var loading = true
    @State private var generation = UUID()
    @AppStorage("onlineVideoCache") private var accelerate = false
    @State private var fallback = false
    private var canCache: Bool {
        guard !source.url.isFileURL else { return false }
        let ext = source.url.pathExtension.lowercased()
        return ["i4k", "mp4"].contains(ext)
            || (!["m3u8", "mkv", "ts", "mov", "webm"].contains(ext)
                && ["mp4", "i4k"].contains(current?.ext.lowercased() ?? ""))
    }
    @State private var retried = false
    @State private var timeToken: Any?
    @State private var started = false
    @State private var locked = false
    @State private var fullscreen = false
    @State private var exitHint: UUID?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var advancing = false
    @AppStorage("autoNextEpisode") private var autoNext = true
    private var current: Episode? { source.episodes.first { $0.id == source.id } }
    private func refresh(_ ep: Episode) async {
        guard let film = source.film else { return }
        do {
            let new = try await VideoSource.remote(ep, film: film, episodes: source.episodes)
            guard !Task.isCancelled else { return }
            if ep.id != source.id {
                retried = false
                fallback = false
            }
            alternate = false
            source = new
            generation = UUID()
        } catch { failure = error.localizedDescription }
    }
    private func start(compatible: Bool = false) async {
        ranges?.cancel()
        ranges = nil
        failure = ""
        loading = true
        advancing = false
        started = false
        if let timeToken {
            player.removeTimeObserver(timeToken)
            self.timeToken = nil
        }
        player.replaceCurrentItem(with: nil)
        if player.status == .failed { player = AVPlayer() }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        if useAlternate { return }
        var options = [String: Any]()
        if !source.url.isFileURL {
            options[AVURLAssetHTTPUserAgentKey] = Screen.agent
            // i4K serves MP4 bytes as application/octet-stream under opaque file names.
            if canCache {
                options[AVURLAssetOverrideMIMETypeKey] = "video/mp4"
            }
        }
        if let ref = source.referer { options["AVURLAssetHTTPHeaderFieldsKey"] = ["Referer": ref] }
        let accelerated = accelerate && canCache && !fallback
        if compatible || accelerated { ranges = HEVCRanges(source, accelerated: accelerated) }
        let item = AVPlayerItem(asset: ranges?.asset() ?? AVURLAsset(url: source.url, options: options))
        player.replaceCurrentItem(with: item)
        let key = "time." + source.id
        let t = UserDefaults.standard.double(forKey: key)
        if t > 0 { player.seek(to: CMTime(seconds: t, preferredTimescale: 600), completionHandler: { _ in }) }
        guard !Task.isCancelled else { return }
        timeToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main
        ) { time in
            if item.presentationSize.width > 0 && time.seconds.isFinite && time.seconds > 0 {
                UserDefaults.standard.set(time.seconds, forKey: key)
            }
        }
        player.play()
        let startTime = Date()
        while !Task.isCancelled {
            if !advancing && item.presentationSize.width > 0 && player.timeControlStatus == .playing
                && player.currentTime().seconds > 1
            {
                advancing = true
            }
            let elapsed = Date().timeIntervalSince(startTime)
            let timedOut =
                !started
                && (elapsed > 10
                    || (elapsed > 4 && item.status == .readyToPlay && item.presentationSize.width == 0))
            if item.status == .failed || player.status == .failed || timedOut {
                player.pause()
                if accelerated {
                    fallback = true
                    await start()
                    return
                }
                alternate = true
                generation = UUID()
                return
            }
            if item.status == .readyToPlay && !started {
                if ranges == nil && !source.url.isFileURL && item.presentationSize.width == 0 {
                    for track in item.tracks {
                        guard let video = track.assetTrack, video.mediaType == .video,
                            let formats = try? await video.load(.formatDescriptions),
                            formats.contains(where: { CMFormatDescriptionGetMediaSubType($0) == 0x6865_7631 }),
                            (try? await video.load(.isDecodable)) == false
                        else { continue }
                        guard !Task.isCancelled else { return }
                        player.pause()
                        await start(compatible: true)
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                if item.presentationSize.width == 0 {
                    try? await Task.sleep(for: .milliseconds(350))
                    continue
                }
                started = true
                loading = false
                if let film = source.film, let ep = current { cinema.watched(film, ep) }
            }
            try? await Task.sleep(for: .milliseconds(350))
        }
    }
    private func ended() {
        UserDefaults.standard.removeObject(forKey: "time." + source.id)
        if autoNext, let i = source.episodes.firstIndex(where: { $0.id == source.id }),
            i + 1 < source.episodes.count
        {
            Task { await refresh(source.episodes[i + 1]) }
        }
    }
    private var toolbar: some View {
        HStack {
            Button(locked ? "解锁" : "锁定", systemImage: locked ? "lock.fill" : "lock.open") { locked.toggle() }
                .labelStyle(.iconOnly)
            if !locked {
                Button("关闭", systemImage: "xmark") { dismiss() }.accessibilityIdentifier("closeVideo")
                Text(source.title).font(.headline).lineLimit(1).accessibilityIdentifier(
                    advancing ? "videoPlaying" : "videoLoading")
                Spacer()
                if useAlternate {
                    Text("兼容播放").font(.caption).foregroundStyle(.secondary)
                } else if canCache {
                    Menu {
                        Toggle("本机缓存加速", isOn: $accelerate)
                        Button("切换到兼容播放") {
                            alternate = true
                            generation = UUID()
                        }
                        if fallback && accelerate { Text("加速不可用，已切回直连") }
                    } label: {
                        Label(
                            accelerate && !fallback ? "缓存加速" : "直连",
                            systemImage: accelerate && !fallback ? "bolt.fill" : "network")
                    }.accessibilityIdentifier("playbackRoute")
                }
                if !source.episodes.isEmpty {
                    Menu("选集") {
                        Toggle("自动下一集", isOn: $autoNext)
                        ForEach(source.episodes) { ep in Button(ep.name) { Task { await refresh(ep) } } }
                    }
                }
                Button("全屏", systemImage: "arrow.up.left.and.arrow.down.right") {
                    fullscreen = true
                    exitHint = UUID()
                }
                .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("enterFullscreen")
            } else {
                Spacer()
            }
        }.padding(.horizontal).frame(height: 44).background(.black)
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if useAlternate {
                CompatiblePlayback(
                    source: source, locked: locked,
                    onReady: {
                        started = true
                        loading = false
                        advancing = true
                        if let film = source.film, let ep = current { cinema.watched(film, ep) }
                    }, onEnd: ended,
                    onError: {
                        if !retried, let ep = current {
                            loading = true
                            retried = true
                            Task { await refresh(ep) }
                        } else {
                            loading = false
                            failure = "兼容播放器未能打开此片源，请重试或选择其他版本。"
                        }
                    }
                ).id(generation)
            } else {
                PlayerCanvas(player: player, isHidden: source.isHidden).allowsHitTesting(!locked)
            }
            if loading && failure.isEmpty {
                ProgressView(useAlternate ? "正在缓冲 · 兼容播放" : "正在加载视频")
                    .padding().background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                    .tint(.white).allowsHitTesting(false)
            }
            if !failure.isEmpty {
                ContentUnavailableView {
                    Label("未能播放", systemImage: "film")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重试") {
                        alternate = false
                        fallback = false
                        retried = false
                        generation = UUID()
                    }
                }.background(.black)
            }
        }
        .ignoresSafeArea(.container, edges: fullscreen ? .all : [])
        .simultaneousGesture(TapGesture().onEnded {
            if fullscreen { exitHint = UUID() }
        })
        .overlay(alignment: .topTrailing) {
            if fullscreen && (exitHint != nil || voiceOver || !failure.isEmpty) {
                Button {
                    fullscreen = false
                    exitHint = nil
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .frame(width: 46, height: 46).background(.black.opacity(0.65), in: Circle())
                }
                .accessibilityLabel("退出全屏").accessibilityIdentifier("exitFullscreen")
                .padding(.trailing, 16).padding(.top, 68)
            }
        }
        .task(id: exitHint) {
            guard exitHint != nil else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            exitHint = nil
        }
        .statusBarHidden(fullscreen)
        .persistentSystemOverlays(fullscreen ? .hidden : .automatic)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !fullscreen { toolbar }
        }
        .preferredColorScheme(.dark).tint(.white)
            .onChange(of: accelerate) { _, _ in
                guard canCache else { return }
                let time = player.currentTime().seconds
                if time.isFinite && time > 0 { UserDefaults.standard.set(time, forKey: "time." + source.id) }
                fallback = false
                retried = false
                generation = UUID()
            }
            .task(id: generation) { await start() }
            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
                guard note.object as? AVPlayerItem === player.currentItem else { return }
                ended()
            }.onDisappear {
                ranges?.cancel()
                ranges = nil
                player.pause()
                if let timeToken {
                    player.removeTimeObserver(timeToken)
                    self.timeToken = nil
                }
                player.replaceCurrentItem(with: nil)
            }
    }
}

struct Transfer: Identifiable, Codable {
    let episode: Episode
    let title: String
    var id: String { episode.id }
    var progress = 0.0
    var paused = false
    var error: String?
}

final class Transfers: NSObject, ObservableObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = Transfers()
    @Published var jobs = [Transfer]()
    var finished: (() -> Void)?
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.tango.comicview.downloads")
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    func connect() {
        session.getAllTasks { tasks in
            DispatchQueue.main.async {
                for task in tasks {
                    if let data = task.taskDescription?.data(using: .utf8),
                        var job = try? JSONDecoder().decode(Transfer.self, from: data),
                        !self.jobs.contains(where: { $0.id == job.id })
                    {
                        job.paused = task.state == .suspended
                        self.jobs.append(job)
                    }
                }
            }
        }
    }
    @MainActor func add(_ ep: Episode, _ film: Film) async {
        guard !jobs.contains(where: { $0.id == ep.id }) else { return }
        let job = Transfer(episode: ep, title: film.title + " · " + ep.name)
        jobs.append(job)
        do {
            let request = try await Screen.resolve(ep)
            guard jobs.contains(where: { $0.id == ep.id }) else { return }
            let task = session.downloadTask(with: request)
            task.taskDescription = String(decoding: try JSONEncoder().encode(job), as: UTF8.self)
            task.resume()
        } catch {
            if let i = jobs.firstIndex(where: { $0.id == ep.id }) { jobs[i].error = error.localizedDescription }
        }
    }
    func id(_ task: URLSessionTask) -> String? {
        guard let raw = task.taskDescription?.data(using: .utf8) else { return nil }
        return (try? JSONDecoder().decode(Transfer.self, from: raw))?.id
    }
    func change(_ job: Transfer, cancel: Bool) {
        guard let i = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        if cancel { jobs.remove(at: i) } else { jobs[i].paused.toggle() }
        session.getAllTasks { tasks in
            for task in tasks where self.id(task) == job.id {
                if cancel { task.cancel() } else if job.paused { task.resume() } else { task.suspend() }
            }
        }
    }
    func urlSession(
        _ session: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if let i = jobs.firstIndex(where: { $0.id == id(task) }), totalBytesExpectedToWrite > 0 {
            jobs[i].progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        }
    }
    func urlSession(
        _ session: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        guard let i = jobs.firstIndex(where: { $0.id == id(task) }) else { return }
        let job = jobs[i]
        do {
            guard let res = task.response as? HTTPURLResponse, (200...299).contains(res.statusCode),
                res.mimeType?.hasPrefix("text/") != true, res.mimeType != "application/json"
            else { throw ImportFailure("下载链接失效，请重新获取") }
            let ext = res.url?.pathExtension.lowercased() ?? ""
            let fmt = Medium.video.formats.contains(ext) ? ext : job.episode.ext == "i4k" ? "mp4" : job.episode.ext
            let local = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString + "." + fmt)
            try FileManager.default.moveItem(at: location, to: local)
            defer { try? FileManager.default.removeItem(at: local) }
            _ = try Work.ingest(local, named: job.title)
            jobs.remove(at: i)
            NotificationCenter.default.post(name: .init("MediaDownloaded"), object: nil)
        } catch { jobs[i].error = error.localizedDescription }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil, let i = jobs.firstIndex(where: { $0.id == id(task) }) {
            jobs[i].error = "下载中断，请检查网络和存储空间后重试"
        }
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        finished?()
        finished = nil
    }
}

// Some MP4 providers label HEVC as hev1 even when the initialization data
// is in hvcC. AVFoundation on iPad can play those samples under hvc1.
final class HEVCRanges: NSObject, AVAssetResourceLoaderDelegate {
    private let source: VideoSource
    private var jobs: [ObjectIdentifier: Task<Void, Never>] = [:]
    // Reject servers that ignore Range before buffering a full movie.
    private final class RangeDelegate: NSObject, URLSessionDataDelegate {
        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            let partial = (response as? HTTPURLResponse)?.statusCode == 206
            completionHandler(partial && response.expectedContentLength <= 2_098_000 ? .allow : .cancel)
        }
    }
    private let session = URLSession(configuration: .ephemeral, delegate: RangeDelegate(), delegateQueue: nil)
    init(_ source: VideoSource, accelerated: Bool) {
        self.source = source
        self.accelerated = accelerated
    }
    func asset() -> AVURLAsset {
        let asset = AVURLAsset(url: URL(string: "comicview-mp4://local/stream.mp4")!)
        asset.resourceLoader.setDelegate(self, queue: .main)
        return asset
    }
    func cancel() {
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        blocks.removeAll()
        recent.removeAll()
        session.invalidateAndCancel()
    }
    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        jobs.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }
    func resourceLoader(
        _ loader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        let key = ObjectIdentifier(request)
        jobs[key] = Task { @MainActor in
            defer { self.jobs[key] = nil }
            do {
                try await self.serve(request)
                if !Task.isCancelled && !request.isCancelled { request.finishLoading() }
            } catch {
                if !Task.isCancelled && !request.isCancelled { request.finishLoading(with: error) }
            }
        }
        return true
    }
    @MainActor private func serve(_ request: AVAssetResourceLoadingRequest) async throws {
        let data = request.dataRequest
        var position = data?.currentOffset ?? 0
        var end =
            data.map {
                $0.requestsAllDataToEndOfResource ? Int64.max : $0.requestedOffset + Int64($0.requestedLength)
            } ?? 1
        while position < end {
            try Task.checkCancellation()
            let first: Int64
            let chunk: Block
            if accelerated {
                (first, chunk) = try await cached(position: position, end: end)
            } else {
                first = position
                chunk = try await fetch(first: first, last: min(end - 1, position + 2_097_151))
            }
            try Task.checkCancellation()
            let total = chunk.total
            if let info = request.contentInformationRequest {
                info.contentType = "public.mpeg-4"
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            end = min(end, total)
            guard let data, position < end else { return }
            let offset = Int(position - first)
            let count = min(chunk.bytes.count - offset, Int(end - position))
            guard count > 0 else { throw URLError(.zeroByteResource) }
            data.respond(with: chunk.bytes.subdata(in: offset..<(offset + count)))
            position += Int64(count)
        }
    }
    private struct Block {
        let bytes: Data
        let total: Int64
    }
    private static let blockSize: Int64 = 1_048_576
    private var blocks = [Int64: Block]()
    private var recent = [Int64]()
    private var pending = [Int64: Task<Block, Error>]()
    private let accelerated: Bool

    // The loader belongs to one episode. Keep at most 32 MiB of payload in memory.
    @MainActor private func block(at start: Int64, ahead: Bool = false) -> Task<Block, Error> {
        if let pending = pending[start] { return pending }
        let task = Task { @MainActor in
            defer { self.pending[start] = nil }
            let block = try await self.fetch(first: start, last: start + Self.blockSize - 1, ahead: ahead)
            try Task.checkCancellation()
            self.blocks[start] = block
            self.recent.append(start)
            if self.recent.count > 32 { self.blocks[self.recent.removeFirst()] = nil }
            return block
        }
        pending[start] = task
        return task
    }
    @MainActor private func cached(position: Int64, end: Int64) async throws -> (Int64, Block) {
        let size = Self.blockSize
        let start = position / size * size
        let value: Block
        if let hit = blocks[start] {
            recent.removeAll { $0 == start }
            recent.append(start)
            value = hit
        } else {
            do { value = try await block(at: start).value } catch {
                try Task.checkCancellation()
                // Speculative requests may be disallowed on cellular or constrained networks.
                value = try await block(at: start).value
            }
        }
        try Task.checkCancellation()
        for next in [start + size, start + 2 * size]
        where next < min(end, value.total)
            && pending.count < 2 && blocks[next] == nil && pending[next] == nil
        {
            _ = block(at: next, ahead: true)
        }
        return (start, value)
    }
    private func fetch(first: Int64, last: Int64, ahead: Bool = false) async throws -> Block {
        let lower = max(0, first - 24)
        var req = URLRequest(url: source.url, timeoutInterval: 20)
        if ahead {
            req.allowsCellularAccess = false
            req.allowsExpensiveNetworkAccess = false
            req.allowsConstrainedNetworkAccess = false
        }
        req.setValue(Screen.agent, forHTTPHeaderField: "User-Agent")
        req.setValue(source.referer, forHTTPHeaderField: "Referer")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.setValue("bytes=\(lower)-\(last+128)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.data(for: req)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
            let range = http.value(forHTTPHeaderField: "Content-Range"),
            let total = Int64(range.split(separator: "/").last ?? ""), total > first,
            range == "bytes \(lower)-\(min(last+128,total-1))/\(total)",
            bytes.count == min(last + 129, total) - lower
        else { throw URLError(.badServerResponse) }
        let buffer = await Self.compatible(bytes)
        let offset = Int(first - lower)
        let count = Int(min(total, last + 1) - first)
        return Block(bytes: buffer.subdata(in: offset..<(offset + count)), total: total)
    }
    static func compatible(_ bytes: Data) async -> Data {
        var result = bytes
        // Match only the first visual sample entry in a sample description
        // with an HEVC configuration box. Never replace strings in frame data.
        var cursor = 0
        while cursor < bytes.count, let hit = bytes.range(of: Data("hev1".utf8), in: cursor..<bytes.count) {
            cursor = hit.upperBound
            let i = hit.lowerBound
            guard i >= 16, i + 90 <= bytes.count,
                bytes[i - 16..<i - 12].elementsEqual("stsd".utf8),
                bytes[i + 86..<i + 90].elementsEqual("hvcC".utf8)
            else { continue }
            result.replaceSubrange(hit, with: "hvc1".utf8)
        }
        return result
    }
}
