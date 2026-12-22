import SwiftUI

struct CinemaView: View {
    @EnvironmentObject var cinema: Cinema
    @EnvironmentObject var store: MediaStore
    @ObservedObject var transfers = Transfers.shared
    @State var tab = "电影"
    @State var term = ""
    @State var submitted = ""
    @State var films = [Film]()
    @State var page = 0
    @State var busy = false
    @State var more = false
    @State var failure = ""
    @State var requestID = UUID()
    var online: Bool { !["收藏", "本地", "下载", "历史"].contains(tab) }
    var visible: [Film] {
        switch tab {
        case "收藏": return cinema.stars
        case "历史": return cinema.history.map(\.film)
        default: return films
        }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(["电影", "剧集", "动漫", "综艺", "纪录", "收藏", "历史", "本地", "下载"], id: \.self) {
                                section in
                                Button {
                                    term = ""
                                    submitted = ""
                                    tab = section
                                } label: {
                                    Text(section).font(.headline).padding(.horizontal, 16).frame(height: 44)
                                        .foregroundStyle(tab == section ? .black : .white)
                                        .background(
                                            tab == section ? Color.white : Color.white.opacity(0.09), in: Capsule()
                                        )
                                }.accessibilityIdentifier("cinema-" + section)
                            }
                        }
                    }
                    if tab == "本地" {
                        WorkGrid(kind: .video, items: store.items.filter { $0.kind == .video })
                    } else if tab == "下载" {
                        tasks
                    } else {
                        if !submitted.isEmpty { Text("“" + submitted + "” 的搜索结果").font(.title2.bold()) }
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 134), spacing: 18)], alignment: .leading,
                            spacing: 22
                        ) {
                            ForEach(visible) { film in
                                Button {
                                    cinema.selected = film
                                } label: {
                                    VStack(alignment: .leading, spacing: 7) {
                                        Poster(film: film)
                                        Text(film.title).font(.headline).lineLimit(1)
                                        Text(
                                            [film.year, film.remarks].filter { !$0.isEmpty }.joined(
                                                separator: " · ")
                                        ).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }.buttonStyle(.plain).accessibilityIdentifier("film-" + film.id)
                            }
                        }
                        if busy {
                            ProgressView().frame(maxWidth: .infinity)
                        } else if !failure.isEmpty && online {
                            ContentUnavailableView {
                                Label("片库连接失败", systemImage: "wifi.exclamationmark")
                            } description: {
                                Text(failure)
                            } actions: {
                                Button("重试") { requestID = UUID() }
                            }
                        } else if visible.isEmpty {
                            ContentUnavailableView(online ? "没有搜到影片" : "暂无" + tab, systemImage: "film")
                        } else if online && more {
                            Button("加载更多") { page += 1 }.frame(maxWidth: .infinity, minHeight: 48)
                        }
                    }
                }.padding(22)
            }.background(Color(white: 0.065)).navigationTitle("影视")
                .toolbar {
                    Button("导入视频", systemImage: "plus") { store.importKind = .video }
                    Button(
                        "i4K 账号",
                        systemImage: cinema.account == nil ? "person.crop.circle" : "person.crop.circle.fill"
                    ) { cinema.login = true }
                }
                .searchable(text: $term, prompt: "搜索全部影视").onSubmit(of: .search) {
                    tab = "电影"
                    submitted = term.trimmingCharacters(in: .whitespacesAndNewlines)
                }.onChange(of: term) { _, v in if v.isEmpty { submitted = "" } }
                .onChange(of: tab + submitted) { _, _ in
                    page = 0
                    films = []
                    busy = online
                    failure = ""
                }
                .task(id: "\(tab)/\(submitted)/\(page)/\(requestID)") {
                    guard online else {
                        busy = false
                        return
                    }
                    busy = true
                    failure = ""
                    do {
                        let movies = try await Screen.movies(submitted, tab, page)
                        try Task.checkCancellation()
                        var ids = Set(page == 0 ? [] : films.map(\.id))
                        films = (page == 0 ? [] : films) + movies.filter { ids.insert($0.id).inserted }
                        more = movies.count >= 20
                    } catch {
                        if Task.isCancelled { return }
                        failure = error.localizedDescription
                    }
                    busy = false
                }
        }.environment(\.colorScheme, .dark).tint(.orange)
    }
    @ViewBuilder var tasks: some View {
        if transfers.jobs.isEmpty {
            ContentUnavailableView("暂无下载任务", systemImage: "arrow.down.circle", description: Text("已下载的影片在「本地」中"))
        }
        ForEach(transfers.jobs) { job in
            VStack(alignment: .leading) {
                Text(job.title)
                ProgressView(value: job.progress)
                HStack {
                    if let error = job.error {
                        Text(error).foregroundStyle(.orange)
                    } else {
                        Button(job.paused ? "继续" : "暂停") { transfers.change(job, cancel: false) }
                    }
                    Spacer()
                    Button("移除", role: .destructive) { transfers.change(job, cancel: true) }
                }
            }.padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

struct FilmView: View {
    let film: Film
    @EnvironmentObject var cinema: Cinema
    @EnvironmentObject var deck: Deck
    @EnvironmentObject var store: MediaStore
    @Environment(\.dismiss) var dismiss
    @ObservedObject var transfers = Transfers.shared
    @State var episodes = [Episode]()
    @State var reverse = false
    @State var loading = true
    @State var busy = false
    @State var signin = false
    @State var error = ""
    @State var filter = ""
    @State var movie: VideoSource?
    @State private var pending: Episode?
    @State private var playbackError: String?
    @State var attempt = 0
    @AppStorage("onlineVideoCache") private var accelerate = false
    @State private var batch = false
    var filtered: [Episode] { ordered.filter { filter.isEmpty || $0.name.localizedStandardContains(filter) } }
    var starred: Bool { cinema.stars.contains(where: { $0.id == film.id }) }
    var ordered: [Episode] { reverse ? episodes.reversed() : episodes }
    var body: some View {
        NavigationStack {
            List {
                HStack(spacing: 18) {
                    Poster(film: film).frame(width: 122)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(film.title).font(.title2.bold())
                        Text([film.category, film.year, film.remarks].joined(separator: " · ")).foregroundStyle(
                            .secondary)
                        Button(starred ? "已收藏" : "收藏", systemImage: starred ? "star.fill" : "star") {
                            if starred {
                                cinema.stars.removeAll { $0.id == film.id }
                            } else {
                                cinema.stars.insert(film, at: 0)
                            }
                        }.buttonStyle(.bordered)
                    }
                }
                if episodes.contains(where: { ["i4k", "mp4"].contains($0.ext) }) {
                    Toggle(isOn: $accelerate) {
                        Label("本机缓存加速", systemImage: "bolt.fill")
                        Text("在线 MP4 / i4K 分段缓存，Wi-Fi 下提前加载，退出播放后清空。")
                    }
                }
                if let last = cinema.history.first(where: { $0.id == film.id }),
                    let ep = episodes.first(where: { $0.id == last.episode.id })
                {
                    Button("继续观看 · " + ep.name) { play(ep) }
                }
                if loading { ProgressView("正在读取片源…") }
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                if !loading && episodes.isEmpty { Button("重新获取片源") { attempt += 1 } }
                if !episodes.isEmpty {
                    HStack {
                        TextField("筛选集数或季", text: $filter)
                        Button(reverse ? "恢复正序" : "全部反序") { reverse.toggle() }.buttonStyle(.borderless)
                        if filtered.count > 1 {
                            Button("批量下载") {
                                guard cinema.account != nil else {
                                    signin = true
                                    return
                                }
                                batch = true
                            }.buttonStyle(.borderless)
                        }
                    }
                    Section("选集 · \(episodes.count)") {
                        ForEach(filtered) { ep in
                            HStack {
                                Button {
                                    play(ep)
                                } label: {
                                    VStack(alignment: .leading) {
                                        Label(ep.name, systemImage: "play.circle")
                                        let time = UserDefaults.standard.double(forKey: "time." + ep.id)
                                        if time > 0 { Text("已观看 " + clockText(time)).font(.caption) }
                                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                if let job = transfers.jobs.first(where: { $0.id == ep.id }) {
                                    Text(job.error ?? (job.progress.formatted(.percent))).font(.caption)
                                } else {
                                    Button("下载", systemImage: "arrow.down.circle") {
                                        guard cinema.account != nil else {
                                            signin = true
                                            return
                                        }
                                        Task { await transfers.add(ep, film) }
                                    }.labelStyle(.iconOnly).buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }
            }.navigationTitle("影片详情").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { dismiss() } }
                .disabled(busy).overlay {
                    if busy { ProgressView().padding().background(.regularMaterial, in: Circle()) }
                }
                .task(id: attempt) {
                    loading = true
                    error = ""
                    do {
                        episodes = try await Screen.episodes(film)
                        if episodes.isEmpty { error = "没有可用片源" }
                    } catch { self.error = error.localizedDescription }
                    loading = false
                }
                .confirmationDialog(
                    "下载筛选出的 \(filtered.count) 个视频？请确认有足够的本机空间和下载权限。", isPresented: $batch,
                    titleVisibility: .visible
                ) {
                    Button("添加到下载") {
                        let selection = filtered
                        Task {
                            for ep in selection {
                                guard cinema.account != nil else { break }
                                await transfers.add(ep, film)
                            }
                        }
                    }
                }
                .sheet(
                    isPresented: $signin,
                    onDismiss: {
                        defer { pending = nil }
                        if let pending, cinema.account != nil { play(pending) }
                    }
                ) { AccountView() }
                .alert(
                    "未能打开选集",
                    isPresented: Binding(get: { playbackError != nil }, set: { if !$0 { playbackError = nil } })
                ) {
                    Button("知道了", role: .cancel) {}
                    Button("切换账号") { signin = true }
                } message: {
                    Text(playbackError ?? "")
                }
                .fullScreenCover(item: $movie) { Theater(source: $0) }
        }.preferredColorScheme(.dark).tint(.orange)
    }
    func play(_ ep: Episode) {
        guard cinema.account != nil else {
            pending = ep
            signin = true
            return
        }
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                let source = try await VideoSource.remote(ep, film: film, episodes: ordered)
                deck.pause()
                movie = source
            } catch { playbackError = error.localizedDescription }
        }
    }
}
