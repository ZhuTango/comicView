import MobileVLCKit
import SwiftUI

private struct VLCSurface: UIViewRepresentable {
    let player: VLCMediaPlayer
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        player.drawable = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

struct CompatiblePlayback: View {
    let source: VideoSource
    let locked: Bool
    let onReady: () -> Void
    let onEnd: () -> Void
    let onError: () -> Void
    // The system PingFang collection cannot be opened by VLC's FreeType on some versions of iPadOS.
    @State private var player = VLCMediaPlayer(options: [
        "--ssa-fontsdir=" + Bundle.main.bundleURL.appendingPathComponent("SubtitleFonts").path,
        "--freetype-font=Noto Sans CJK SC", "--freetype-monofont=Noto Sans CJK SC",
        "--subsdec-encoding=GB18030", "--subsdec-autodetect-utf8", "--sub-language=zh,chi,zho,chs,cht"
    ])
    @State private var elapsed = 0.0
    @State private var duration = 0.0
    @State private var dragging = false
    @State private var paused = false
    @State private var controls = true
    @State private var ready = false
    @State private var speed: Float = 1
    @State private var lastTap = Date()
    private var key: String { "time." + source.id }

    var body: some View {
        ZStack(alignment: .bottom) {
            VLCSurface(player: player).allowsHitTesting(false)
            if !locked {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2) { location in
                        let w = (player.drawable as? UIView)?.bounds.width ?? 1
                        if location.x < w / 3 {
                            seek(elapsed - 10)
                        } else if location.x > w * 2 / 3 {
                            seek(elapsed + 10)
                        } else {
                            toggle()
                        }
                    }.onTapGesture {
                        controls.toggle()
                        lastTap = Date()
                    }
                if controls && ready {
                    VStack {
                        HStack {
                            Text(clockText(elapsed))
                            Slider(
                                value: $elapsed, in: 0...max(1, duration),
                                onEditingChanged: { editing in
                                    dragging = editing
                                    if !editing { seek(elapsed) }
                                }
                            ).disabled(duration <= 0)
                            Text(clockText(duration))
                        }.font(.caption.monospacedDigit())
                        HStack(spacing: 24) {
                            Button("后退", systemImage: "gobackward.10") { seek(elapsed - 10) }
                            Button(paused ? "播放" : "暂停", systemImage: paused ? "play.fill" : "pause.fill") {
                                toggle()
                            }
                            Button("前进", systemImage: "goforward.10") { seek(elapsed + 10) }
                            Spacer()
                            Menu {
                                tracks(
                                    "音轨", player.audioTrackNames, player.audioTrackIndexes,
                                    player.currentAudioTrackIndex
                                ) { player.currentAudioTrackIndex = $0 }
                                tracks(
                                    "字幕", player.videoSubTitlesNames, player.videoSubTitlesIndexes,
                                    player.currentVideoSubTitleIndex
                                ) { player.currentVideoSubTitleIndex = $0 }
                            } label: {
                                Label("音轨和字幕", systemImage: "captions.bubble")
                            }
                            Menu {
                                ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { value in
                                    Button(String(format: "%g×", value)) {
                                        speed = value
                                        player.rate = value
                                        lastTap = Date()
                                    }
                                }
                            } label: {
                                Text(String(format: "%g×", speed))
                            }
                        }.font(.title3).labelStyle(.iconOnly)
                    }.padding().background(.black.opacity(0.72))
                }
            }
        }.task { await start() }.onDisappear {
            player.stop()
            player.drawable = nil
        }
    }

    private func tracks(
        _ title: String, _ names: [Any], _ ids: [Any], _ current: Int32, _ select: @escaping (Int32) -> Void
    ) -> some View {
        Section(title) {
            ForEach(0..<min(names.count, ids.count), id: \.self) { i in
                if let id = (ids[i] as? NSNumber)?.int32Value {
                    Button {
                        select(id)
                        lastTap = Date()
                    } label: {
                        let name = id == -1 ? "关闭" : String(describing: names[i])
                        if current == id { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            }
        }
    }
    private func toggle() {
        if paused { player.play() } else { player.pause() }
        paused.toggle()
        lastTap = Date()
    }
    private func seek(_ time: Double) {
        guard player.isSeekable, duration > 0 else { return }
        elapsed = min(max(time, 0), duration)
        player.position = Float(elapsed / duration)
        lastTap = Date()
    }
    private func start() async {
        let media = VLCMedia(url: source.url)
        if !source.url.isFileURL {
            media.addOption(":http-user-agent=" + Screen.agent)
            if let ref = source.referer { media.addOption(":http-referrer=" + ref) }
            media.addOption(":network-caching=1800")
        }
        let resume = UserDefaults.standard.double(forKey: key)
        if resume > 1 { media.addOption(":start-time=\(Int(resume))") }
        player.media = media
        player.play()
        let start = Date()
        var saved = -1
        var selectedSubtitle = false
        while !Task.isCancelled {
            let time = Double(player.time.intValue) / 1000
            if !ready && media.statistics.displayedPictures > 0 {
                ready = true
                lastTap = Date()
                onReady()
            }
            if player.state == .ended && ready {
                onEnd()
                return
            }
            if player.state == .error || (player.state == .ended && !ready)
                || (!ready && Date().timeIntervalSince(start) > 45)
            {
                player.stop()
                onError()
                return
            }
            if ready {
                if !selectedSubtitle && time > 0.2 && player.videoSubTitlesIndexes.count > 1 {
                    selectedSubtitle = true
                    let candidates = zip(player.videoSubTitlesNames, player.videoSubTitlesIndexes)
                        .compactMap { name, value -> (String, Int32)? in
                            guard let id = (value as? NSNumber)?.int32Value, id >= 0 else { return nil }
                            return (String(describing: name).lowercased(), id)
                        }
                    let chinese = candidates.first { pair in
                        ["中文","汉语","简体","繁體","chinese","chi","zho","zh-","chs","cht"].contains { pair.0.contains($0) }
                    }
                    if let id = chinese?.1, id != player.currentVideoSubTitleIndex {
                        player.currentVideoSubTitleIndex = id
                    }
                }
                duration = max(0, Double(media.length.intValue) / 1000)
                if !dragging && time > 0 {
                    elapsed = time
                    if saved != Int(time) {
                        saved = Int(time)
                        UserDefaults.standard.set(time, forKey: key)
                    }
                }
                if !paused && !dragging && controls && Date().timeIntervalSince(lastTap) > 5 { controls = false }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }
}
