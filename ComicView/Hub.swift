import SwiftUI
import UniformTypeIdentifiers

enum Pane: String, CaseIterable, Identifiable {
    case home = "首页"
    case comics = "漫画"
    case read = "读书"
    case listen = "听书"
    case screen = "影视"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: "house"
        case .comics: "books.vertical"
        case .read: "book"
        case .listen: "headphones"
        case .screen: "film"
        }
    }
}

struct Hub: View {
    @StateObject var store = MediaStore()
    @StateObject var deck = Deck()
    @StateObject var cinema = Cinema()
    @State var tab: Pane = CommandLine.arguments.contains("-comicShelf") ? .comics : .home
    @State private var comics = [Book]()
    @State private var inHiddenLibrary = false
    private var hiddenBooks: [Book] { comics.filter { store.hiddenIDs.contains($0.id.uuidString) } }
    @State private var manga: Book?
    @State private var picker = false
    @State private var formats: [UTType] = [.item]
    @Environment(\.scenePhase) var phase
    @AppStorage("lastBook") var last = ""
    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            TabView(selection: $tab) {
                Tab("首页", systemImage: "house", value: Pane.home) {
                    Home(tab: $tab, comics: store.visibleBooks(comics), manga: $manga, inHiddenLibrary: $inHiddenLibrary)
                }
                Tab("漫画", systemImage: "books.vertical", value: Pane.comics) { Shelf() }
                Tab("读书", systemImage: "book", value: Pane.read) { WorkShelf(kind: .text) }
                Tab("听书", systemImage: "headphones", value: Pane.listen) { WorkShelf(kind: .audio) }
                Tab("影视", systemImage: "film", value: Pane.screen) { CinemaView() }
            }
            .tabViewStyle(.sidebarAdaptable)
            .environment(\.horizontalSizeClass, landscape ? .regular : .compact)
            .overlay(alignment: .bottom) {
                if let work = deck.work, !store.hiddenIDs.contains(work.id) { mini(work).padding(.bottom, landscape ? 12 : 68) }
            }
        }
        .accessibilityHidden(inHiddenLibrary)
        .overlay {
            if inHiddenLibrary {
                HiddenLibrary(books: hiddenBooks, manga: $manga) { closeHiddenLibrary() }
            }
        }
        .background {
            PrivacyShield(enabled: inHiddenLibrary)
        }
        .tint(Color(red: 0.77, green: 0.31, blue: 0.16))
        .task(id: tab) {
            if tab == .listen {
                try? await BookSpeech.shared.prepareForReading(deck.voice)
            }
        }
        .task {
            Transfers.shared.connect()
            #if DEBUG && targetEnvironment(simulator)
                if CommandLine.arguments.contains("-previewCloud") && cinema.account == nil {
                    cinema.account = "授权预览"
                    cinema.login = true
                }
                if CommandLine.arguments.contains("-fixturePlayback") {
                    store.video = VideoSource(
                        id: UUID().uuidString, title: "网络视频测试",
                        url: URL(
                            string: "http://127.0.0.1:38178/"
                                + (CommandLine.arguments.contains("-mkv") ? "movie.mkv" : "video.i4k"))!,
                        referer: "https://example.org/film")
                }
            #endif
            comics = (try? Library.load()) ?? []
            #if DEBUG
                if CommandLine.arguments.contains("-sampleMedia"), Work.all().isEmpty {
                    let folder = URL.documentsDirectory.appendingPathComponent("MediaFixtures")
                    if let urls = try? Library.children(folder) {
                        await store.add(
                            urls.filter { url in
                                !store.items.contains {
                                    $0.title == url.deletingLastPathComponent().lastPathComponent
                                }
                            })
                    }
                }
            #endif
        }
        .onChange(of: tab) { _, next in
            if next == .home {
                comics = (try? Library.load()) ?? []
                store.reload()
            }
        }
        .onChange(of: phase) { _, next in
            if next == .background && inHiddenLibrary { closeHiddenLibrary() }
            if next == .active { store.reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("MediaDownloaded"))) { _ in store.reload() }
        .onChange(of: store.importKind) { _, kind in
            guard let kind else { return }
            let exts = kind.formats + (kind == .audio ? Medium.text.formats : [])
            formats = exts.compactMap { UTType(filenameExtension: $0) }
            picker = true
            store.importKind = nil
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: formats, allowsMultipleSelection: true) {
            result in
            switch result {
            case .success(let urls): Task { await store.add(urls) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { store.problem = error.localizedDescription }
            }
        }
        .overlay {
            if store.busy {
                ProgressView("正在导入…").padding(28).background(
                    .regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .alert(
            "漫卷",
            isPresented: Binding(
                get: { store.problem != nil || deck.message != nil },
                set: {
                    if !$0 {
                        store.problem = nil
                        deck.message = nil
                    }
                })
        ) {
        } message: {
            Text(store.problem ?? deck.message ?? "")
        }
        .fullScreenCover(isPresented: $store.listening) { ListenView() }
        .sheet(item: $cinema.selected) { FilmView(film: $0) }
        .sheet(isPresented: $cinema.login) { AccountView() }
        .fullScreenCover(item: $store.opened, onDismiss: store.reload) { TextReader(item: $0) }
        .fullScreenCover(item: $store.video, onDismiss: store.reload) { Theater(source: $0) }
        .fullScreenCover(item: $manga, onDismiss: { comics = (try? Library.load()) ?? [] }) { book in
            Reader(book: book, volumes: book.series.map { series in (inHiddenLibrary ? hiddenBooks : store.visibleBooks(comics)).filter { $0.series == series } } ?? [])
        }
        .environmentObject(store).environmentObject(deck).environmentObject(cinema)
    }
    private func closeHiddenLibrary() {
        store.listening = false
        store.opened = nil
        store.video = nil
        manga = nil
        if let work = deck.work, store.hiddenIDs.contains(work.id) { deck.close() }
        inHiddenLibrary = false
    }

    func mini(_ work: Work) -> some View {
        HStack(spacing: 16) {
            Button {
                store.listening = true
            } label: {
                Label(work.title, systemImage: "waveform").font(.headline).lineLimit(1).frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            Button(deck.playing ? "暂停" : "播放", systemImage: deck.playing ? "pause.fill" : "play.fill") {
                deck.toggle()
            }.labelStyle(.iconOnly)
            Button("关闭收听", systemImage: "xmark") { deck.close() }.labelStyle(.iconOnly)
        }.padding(.horizontal, 22).frame(height: 56).background(.regularMaterial, in: Capsule()).padding(
            .horizontal, 16
        ).shadow(color: .black.opacity(0.08), radius: 8)
    }
}

struct Home: View {
    @Binding var tab: Pane
    let comics: [Book]
    @Binding var manga: Book?
    @Binding var inHiddenLibrary: Bool
    @EnvironmentObject var store: MediaStore
    @EnvironmentObject var deck: Deck
    @EnvironmentObject var cinema: Cinema
    @Environment(\.colorScheme) var scheme
    @AppStorage("lastBook") var last = ""
    @State var query = ""
    @State var settings = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if query.isEmpty {
                        if let book = comics.first(where: { $0.id.uuidString == last }) ?? comics.first {
                            resume(book)
                        } else {
                            VStack(alignment: .leading, spacing: 14) {
                                Image(systemName: "books.vertical").font(.largeTitle)
                                Text("从第一本书开始").font(.title.bold())
                                Text("导入漫画、电子书或有声书，随时接着读。")
                                Button("打开漫画书架") { tab = .comics }.buttonStyle(.borderedProminent)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(26).background(
                                .tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 24))
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 12)], spacing: 12) {
                            ForEach(Pane.allCases.dropFirst()) { pane in
                                Button {
                                    tab = pane
                                } label: {
                                    VStack(alignment: .leading, spacing: 14) {
                                        Image(systemName: pane.icon).font(.title2).foregroundStyle(.tint)
                                        HStack {
                                            Text(pane.rawValue).font(.headline)
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.caption.bold())
                                                .foregroundStyle(.secondary)
                                        }
                                    }.padding(18).background(.background, in: RoundedRectangle(cornerRadius: 18))
                                }.buttonStyle(.plain).accessibilityIdentifier("go-" + pane.rawValue)
                            }
                        }
                        if !store.items.isEmpty {
                            Text("最近打开与添加").font(.title2.bold())
                            WorkGrid(kind: nil, items: Array(store.items.prefix(8)))
                        }
                        if !cinema.history.isEmpty {
                            Text("继续观看").font(.title2.bold())
                            ForEach(cinema.history.prefix(4)) { w in
                                Button(w.episode.name, systemImage: "play.circle") { cinema.selected = w.film }
                            }
                        }
                    } else {
                        ForEach(comics.filter { $0.fullTitle.localizedStandardContains(query) }) { book in
                            Button(book.fullTitle, systemImage: "books.vertical") { open(book) }
                        }
                        ForEach(cinema.stars.filter { $0.title.localizedStandardContains(query) }) { film in
                            Button(film.title, systemImage: "film") { cinema.selected = film }
                        }
                        WorkGrid(
                            kind: nil, items: store.items.filter { $0.title.localizedStandardContains(query) })
                    }
                }.padding(24).frame(maxWidth: 1100)
            }.background(scheme == .dark ? Color(white: 0.08) : Color(red: 0.98, green: 0.97, blue: 0.945))
                .navigationTitle("漫卷").searchable(text: $query, prompt: "搜索书库、影音和收藏")
                .toolbar {
                    Button("设置", systemImage: "gearshape") { settings = true }
                    Menu("导入", systemImage: "plus") {
                        Button("漫画") { tab = .comics }
                        ForEach(Medium.allCases, id: \.self) { kind in
                            Button(kind.rawValue) { store.importKind = kind }
                        }
                    }
                }
                .sheet(isPresented: $settings) {
                    NavigationStack {
                        Form {
                            Section("本机资料库") {
                                LabeledContent("漫画", value: "\(comics.count) 卷")
                                    .contentShape(Rectangle())
                                    .accessibilityIdentifier("comicCount")
                                    .onLongPressGesture(minimumDuration: 1) {
                                        settings = false
                                        inHiddenLibrary = true
                                    }
                                ForEach(Medium.allCases, id: \.self) { k in
                                    LabeledContent(
                                        k.rawValue, value: "\(store.items.filter{$0.kind == k}.count) 项")
                                }
                                if let bytes = try? URL.applicationSupportDirectory.resourceValues(forKeys: [
                                    .volumeAvailableCapacityForImportantUsageKey
                                ]).volumeAvailableCapacityForImportantUsage {
                                    LabeledContent(
                                        "可用空间",
                                        value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                }
                            }
                            Section("影视") {
                                LabeledContent("i4K", value: cinema.account ?? "未登录")
                                Button("清除观看历史", role: .destructive) {
                                    cinema.history = []
                                    UserDefaults.standard.removeObject(forKey: "watches")
                                }
                            }
                        }.navigationTitle("设置").toolbar { Button("完成") { settings = false } }
                    }
                }
        }
    }
    func open(_ book: Book) {
        last = book.id.uuidString
        manga = book
    }
    func resume(_ book: Book) -> some View {
        Button {
            open(book)
        } label: {
            HStack(spacing: 22) {
                Artwork(url: book.url(0), pixels: 480).scaledToFill().frame(width: 106, height: 146).clipShape(
                    RoundedRectangle(cornerRadius: 8)
                ).shadow(color: .black.opacity(0.2), radius: 8, y: 5)
                VStack(alignment: .leading, spacing: 12) {
                    Label(book.hasProgress ? "继续阅读" : "开始阅读", systemImage: "bookmark.fill").font(
                        .subheadline.bold()
                    ).foregroundStyle(.tint)
                    Text(book.fullTitle).font(.title2.bold()).lineLimit(2)
                    ProgressView(value: Double(book.savedPage + 1), total: Double(book.pages.count))
                    Text("第 \(book.savedPage+1) / \(book.pages.count) 页").font(.subheadline).foregroundStyle(
                        .secondary)
                }
            }.padding(20).background(.tint.opacity(0.095), in: RoundedRectangle(cornerRadius: 24))
        }.buttonStyle(.plain).contextMenu {
            Button("隐藏", systemImage: "eye.slash") { store.hide(book.id.uuidString) }
        }
    }
}

struct Jacket: View {
    let item: Work
    var body: some View {
        let palette: [Color] = [
            Color(red: 0.10, green: 0.31, blue: 0.33), Color(red: 0.52, green: 0.21, blue: 0.19),
            Color(red: 0.2, green: 0.25, blue: 0.4), Color(red: 0.36, green: 0.2, blue: 0.31),
        ]
        let base = palette[Int(item.id.utf8.first ?? 0) % palette.count]
        ZStack {
            LinearGradient(colors: [base, base.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().stroke(.white.opacity(0.16), lineWidth: 1).scaleEffect(1.35).offset(x: 52, y: 58)
            Circle().stroke(.white.opacity(0.18), lineWidth: 1).scaleEffect(1.1).offset(x: 52, y: 58)
            VStack(alignment: .leading, spacing: 12) {
                Text(item.ext.uppercased()).font(.caption2.bold()).tracking(2)
                Text(item.title).font(.system(.title3, design: .serif, weight: .bold)).lineLimit(4)
                Spacer()
                Image(systemName: item.kind.icon).font(.title2)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }.foregroundStyle(.white).clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct WorkShelf: View {
    let kind: Medium
    @EnvironmentObject var store: MediaStore
    @State var query = ""
    @State var stars = false
    var body: some View {
        NavigationStack {
            ScrollView {
                let items = store.items.filter { item in
                    (item.kind == kind || (kind == .audio && item.kind == .text))
                        && (!stars || store.starIDs.contains(item.id))
                        && (query.isEmpty || item.title.localizedStandardContains(query))
                }
                WorkGrid(kind: kind, items: items).padding(24)
            }
            .navigationTitle(kind.rawValue)
            .searchable(text: $query, prompt: "搜索" + kind.rawValue)
            .toolbar {
                Button("只看收藏", systemImage: stars ? "star.fill" : "star") { stars.toggle() }
                Button("导入", systemImage: "plus") { store.importKind = kind }.accessibilityIdentifier("addWork")
            }
        }
    }
}
struct WorkGrid: View {
    let kind: Medium?
    let items: [Work]
    @EnvironmentObject var store: MediaStore
    @EnvironmentObject var deck: Deck
    @State private var remove: Work?
    var body: some View {
        if items.isEmpty {
            ContentUnavailableView {
                Label("没有匹配的内容", systemImage: kind?.icon ?? "magnifyingglass")
            } description: {
                if let kind {
                    Text(kind == .audio ? "导入有声书或朗读「读书」里的电子书" : kind.formats.joined(separator: " · ").uppercased())
                }
            } actions: {
                if let kind { Button("从文件导入") { store.importKind = kind }.buttonStyle(.borderedProminent) }
            }.padding(.top, 50)
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 138, maximum: 220), spacing: 22)], alignment: .leading,
                spacing: 24
            ) {
                ForEach(items) { item in
                    Button {
                        store.open(item, listen: kind == .audio, deck: deck)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Jacket(item: item).aspectRatio(0.73, contentMode: .fit)
                            Text(item.title).font(.headline).lineLimit(1)
                            Text(
                                item.kind == .text
                                    ? (item.position == 0 ? item.ext.uppercased() : "第 \(item.position+1) 段")
                                    : clockText(item.seconds)
                            ).font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain).contentShape(Rectangle()).accessibilityIdentifier("work-" + item.title)
                        .contextMenu {
                            if item.kind == .text {
                                Button("从这里听", systemImage: "headphones") {
                                    store.open(item, listen: true, deck: deck)
                                }
                            }
                            let starred = store.starIDs.contains(item.id)
                            Button(starred ? "取消收藏" : "收藏", systemImage: "star") {
                                if starred { store.starIDs.remove(item.id) } else { store.starIDs.insert(item.id) }
                            }
                            Button("隐藏", systemImage: "eye.slash") {
                                if deck.work?.id == item.id { deck.close() }
                                store.hide(item.id)
                            }
                            ShareLink(item: item.url)
                            Button("移出资料库", role: .destructive) { remove = item }
                        }
                }
            }.alert(
                "移出资料库？", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
                presenting: remove
            ) { item in
                Button("删除本机副本", role: .destructive) {
                    if deck.work?.id == item.id { deck.close() }
                    do {
                        try FileManager.default.removeItem(at: item.dir)
                        store.starIDs.remove(item.id)
                        store.reload()
                    } catch { store.problem = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除「" + $0.title + "」在漫卷中的副本。")
            }
        }
    }
}

private struct HiddenLibrary: View {
    let books: [Book]
    @Binding var manga: Book?
    let close: () -> Void
    @State private var pendingRestore: String?
    @EnvironmentObject var store: MediaStore
    @EnvironmentObject var deck: Deck

    var body: some View {
        NavigationStack {
            List {
                if !books.isEmpty {
                    Section("漫画") {
                        ForEach(books) { book in
                            row(book.fullTitle, icon: "books.vertical", id: book.id.uuidString) {
                                manga = book
                            }
                        }
                    }
                }
                ForEach(Medium.allCases, id: \.self) { kind in
                    let works = store.hiddenItems.filter { $0.kind == kind }
                    if !works.isEmpty {
                        Section(kind.rawValue) {
                            ForEach(works) { item in
                                row(item.title, icon: kind.icon, id: item.id) {
                                    store.open(item, deck: deck)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if books.isEmpty && store.hiddenItems.isEmpty {
                    ContentUnavailableView("暂无隐藏内容", systemImage: "eye.slash")
                }
            }
            .navigationTitle("已隐藏")
            .alert("取消隐藏后，内容将重新出现在资料库和搜索中。", isPresented: Binding(
                get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }
            ), presenting: pendingRestore) { id in
                Button("确认取消隐藏") { store.restore(id) }
                Button("保持隐藏", role: .cancel) {}
            }
            .toolbar { Button("完成", action: close) }
            .safeAreaInset(edge: .bottom) {
                if let work = deck.work, store.hiddenIDs.contains(work.id) {
                    Button(work.title, systemImage: "waveform") { store.listening = true }
                        .lineLimit(1).padding().background(.regularMaterial, in: Capsule())
                }
            }
        }
    }

    private func row(_ title: String, icon: String, id: String, open: @escaping () -> Void) -> some View {
        HStack {
            Button(action: open) {
                Label(title, systemImage: icon).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.foregroundStyle(.primary)
            Button("取消隐藏") { pendingRestore = id }
                .accessibilityIdentifier("restore-" + title)
        }.buttonStyle(.borderless).frame(minHeight: 44)
    }
}

// Cover presented readers and players too, before iPadOS captures the app switcher snapshot.
private struct PrivacyShield: UIViewRepresentable {
    let enabled: Bool

    final class Probe: UIView {
        var enabled = false
        private let curtain = UIView()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            curtain.removeFromSuperview()
            guard let scene = window?.windowScene else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(cover),
                name: UIScene.willDeactivateNotification, object: scene)
            NotificationCenter.default.addObserver(self, selector: #selector(uncover),
                name: UIScene.didActivateNotification, object: scene)
        }

        @objc private func cover() {
            guard enabled, let window else { return }
            curtain.backgroundColor = .systemBackground
            curtain.frame = window.bounds
            curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.addSubview(curtain)
        }

        @objc private func uncover() { curtain.removeFromSuperview() }
    }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ view: Probe, context: Context) { view.enabled = enabled }
}
