import SwiftUI
import UniformTypeIdentifiers

@main struct ComicViewApp: App {
    @UIApplicationDelegateAdaptor(ComicAppDelegate.self) private var appDelegate
    var body: some Scene { WindowGroup { Hub() } }
}

struct Shelf: View {
    @EnvironmentObject private var store: MediaStore
    @State private var allBooks: [Book] = []
    private var books: [Book] { store.visibleBooks(allBooks) }
    @State private var seriesPath: [String] = []
    @State private var selected: Book?
    @State private var picker = false
    @State private var folders = true
    @State private var busy: String?
    @State private var error: String?
    @State private var removing: Book?
    @Environment(\.scenePhase) private var phase
    @State private var incoming: [URL] = []
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @AppStorage("lastBook") private var lastBook = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var textSize
    private var accent: Color {
        scheme == .dark ? Color(red: 1, green: 0.63, blue: 0.45) : Color(red: 0.65, green: 0.23, blue: 0.12)
    }
    private var paper: Color {
        scheme == .dark ? Color(white: 0.085) : Color(red: 0.985, green: 0.978, blue: 0.957)
    }

    private func pick(_ folder: Bool) {
        folders = folder
        picker = true
    }

    private func imports(compact: Bool) -> some View {
        Menu {
            if !incoming.isEmpty { Button("导入已传入的文件", systemImage: "tray.and.arrow.down") { ingest(incoming) } }
            Button("导入文件夹", systemImage: "folder") { pick(true) }
            Button("导入压缩包或图片", systemImage: "doc.zipper") { pick(false) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                if !compact { Text("导入") }
            }
            .font(.headline).padding(.horizontal, compact ? 0 : 16)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(accent).background(accent.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain).accessibilityLabel("导入漫画")
    }
    private func open(_ book: Book) {
        lastBook = book.id.uuidString
        if !book.hasProgress { UserDefaults.standard.set(0, forKey: book.id.uuidString) }
        selected = book
    }
    func refreshIncoming() {
        incoming = ((try? Library.children(.documentsDirectory)) ?? []).filter { Library.directory($0) || Library.archives.contains($0.pathExtension.lowercased()) || Library.images.contains($0.pathExtension.lowercased()) }.filter { $0.lastPathComponent != "Inbox" && $0.lastPathComponent != Library.seriesRoot.lastPathComponent }
    }
    func reload() {
        do { allBooks = try Library.load() } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        NavigationStack(path: $seriesPath) {
            shelfContent(nil).navigationDestination(for: String.self) { shelfContent($0) }
        }
        .onChange(of: store.hiddenIDs) {
            if let current = seriesPath.last, !books.contains(where: { $0.series == current }) {
                seriesPath.removeLast()
            }
            endSearch()
        }
        .onChange(of: seriesPath) { endSearch() }
        .onAppear { reload(); refreshIncoming() }
        .onChange(of: phase) { _, next in if next == .active { reload(); refreshIncoming() } }
        .disabled(busy != nil)
        .overlay { if let busy { VStack(spacing: 14) { ProgressView(); Text(busy).lineLimit(2) }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        .fileImporter(isPresented: $picker, allowedContentTypes: folders ? [.folder] : [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): ingest(urls)
            case .failure(let e): if (e as NSError).code != NSUserCancelledError { error = e.localizedDescription }
            }
        }
        .fullScreenCover(item: $selected, onDismiss: { reload() }) { book in
            Reader(book: book, volumes: book.series.map { series in
                books.filter { $0.series == series }
            } ?? [])
        }
        .alert("漫画书架", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好") {} } message: { Text(error ?? "") }
        .confirmationDialog("移出「\(removing?.title ?? "")」？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("移出书架", role: .destructive) {
                guard let removing else { return }
                do {
                    try FileManager.default.removeItem(at: removing.folder)
                    reload()
                    if let current = seriesPath.last, !books.contains(where: { $0.series == current }) {
                        seriesPath.removeLast()
                    }
                    if books.isEmpty { endSearch() }
                } catch { self.error = error.localizedDescription }
            }
        } message: { Text("原始漫画文件会保留。") }
    }
    private var muted: Color { Color.primary.opacity(scheme == .dark ? 0.74 : 0.63) }
    private var surface: Color { scheme == .dark ? Color(white: 0.14) : .white }

    private func endSearch() {
        searchFocused = false
        query = ""
        searching = false
    }

    private func shelfHeader(_ series: String?, compact: Bool) -> some View {
        HStack(spacing: 12) {
            if searching {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(muted).accessibilityHidden(true)
                    TextField(series == nil ? "搜索书名或系列" : "搜索本系列", text: $query)
                        .focused($searchFocused).submitLabel(.search)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("shelfSearchField")
                        .onAppear { searchFocused = true }
                    if !query.isEmpty {
                        Button { query = ""; searchFocused = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(muted).frame(width: 44, height: 44)
                        }.accessibilityLabel("清空搜索")
                    }
                }
                .padding(.leading, 16).padding(.trailing, 6).frame(minHeight: 48)
                .background(surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.15)) }
                Button { endSearch() } label: {
                    Text("取消").font(.headline).fixedSize().foregroundStyle(accent).frame(minWidth: 44, minHeight: 44)
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("endSearch")
            } else {
                Text(series ?? "我的书架")
                    .font(.system(compact ? .title : .largeTitle, design: .serif, weight: .bold))
                    .lineLimit(2).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if !books.isEmpty {
                    Button { searching = true } label: {
                        Image(systemName: "magnifyingglass").font(.title3.weight(.medium))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    .accessibilityLabel("搜索漫画")
                }
                imports(compact: compact)
            }
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func shelfContent(_ series: String?) -> some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let grouped = Dictionary(grouping: books, by: \.series)
        let scoped = searching && series == nil ? books : grouped[series, default: []]
        let visible = term.isEmpty ? scoped : scoped.filter {
            (series == nil ? $0.fullTitle : $0.displayTitle).localizedStandardContains(term)
        }
        let groups = grouped.keys.compactMap { $0 }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return GeometryReader { geometry in
            let narrow = geometry.size.width < 520
            let large = textSize.isAccessibilitySize
            let margin: CGFloat = narrow ? 16 : 28
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    if books.isEmpty {
                        emptyShelf.frame(maxWidth: .infinity, minHeight: max(320, geometry.size.height * 0.72))
                    } else if searching && visible.isEmpty {
                        ContentUnavailableView {
                            Label("没有找到漫画", systemImage: "magnifyingglass")
                        } description: {
                            Text(series == nil ? "试试书名、系列名或卷号" : "试试本系列的书名或卷号")
                        } actions: {
                            Button("清除关键词") { query = ""; searchFocused = true }
                                .frame(minHeight: 44).tint(accent)
                        }
                    } else {
                        if !searching, let last = books.first(where: { $0.id.uuidString == lastBook && (series == nil || $0.series == series) }) {
                            resumeCard(last, compact: narrow)
                        }
                        if !searching && series == nil && !groups.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                sectionTitle("系列", count: groups.count)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: large ? 490 : 288), spacing: 16)], spacing: 16) {
                                    ForEach(groups, id: \.self) { name in
                                        seriesCard(name, volumes: grouped[name] ?? [])
                                    }
                                }
                            }
                        }
                        if !visible.isEmpty {
                            VStack(alignment: .leading, spacing: 16) {
                                let title = series != nil ? "分卷" : (searching || groups.isEmpty ? "全部漫画" : "未分组")
                                sectionTitle(term.isEmpty ? title : "搜索结果", count: visible.count)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: large ? 250 : 132, maximum: large ? 380 : 210), spacing: narrow ? 14 : 20, alignment: .top)], spacing: 24) {
                                    ForEach(visible) { book in volumeCard(book, showSeries: searching && series == nil) }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, margin).padding(.top, 8).padding(.bottom, 32).frame(maxWidth: 1200)
            }
            .id(searching)
            .scrollDismissesKeyboard(.immediately)
            .safeAreaInset(edge: .top, spacing: 0) {
                shelfHeader(series, compact: narrow || large)
                    .padding(.horizontal, margin).padding(.top, margin).padding(.bottom, 20)
                    .frame(maxWidth: 1200)
                    .frame(maxWidth: .infinity)
                    .background(paper)
            }
            .background(paper.ignoresSafeArea())
        }
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title2.bold())
            Text("\(count)").font(.headline.monospacedDigit()).foregroundStyle(muted)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func cover(_ book: Book, pixels: Int = 540) -> some View {
        Rectangle().fill(.primary.opacity(0.06)).aspectRatio(0.71, contentMode: .fit)
            .overlay {
                Artwork(url: book.url(0), pixels: pixels)
                    .aspectRatio(book.pages[0].ratio, contentMode: .fill)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.08)) }
            .shadow(color: .black.opacity(0.11), radius: 5, y: 3)
            .accessibilityHidden(true)
    }

    private func resumeCard(_ book: Book, compact: Bool) -> some View {
        let current = book.savedPage + 1
        let total = book.pages.count
        return Button { open(book) } label: {
            HStack(spacing: compact ? 12 : 20) {
                if !compact || !textSize.isAccessibilitySize {
                    cover(book, pixels: 300).frame(width: compact ? 60 : 84)
                }
                VStack(alignment: .leading, spacing: 9) {
                    Label("继续阅读", systemImage: "bookmark.fill").font(.subheadline.bold()).foregroundStyle(accent)
                    Text(book.fullTitle).font(.title3.bold()).lineLimit(textSize.isAccessibilitySize ? 3 : 2)
                    ProgressView(value: Double(current), total: Double(total)).tint(accent)
                        .accessibilityHidden(true)
                    Text("第 \(current) / \(total) 页").font(.subheadline.monospacedDigit()).foregroundStyle(muted)
                }
                if !compact {
                    Image(systemName: "chevron.right").font(.headline).foregroundStyle(accent)
                        .frame(width: 44, height: 44).background(surface, in: Circle())
                }
            }
            .padding(compact ? 14 : 20).background(accent.opacity(0.085), in: RoundedRectangle(cornerRadius: 20))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("继续阅读，\(book.fullTitle)，第 \(current) 页，共 \(total) 页")
        .accessibilityIdentifier("resumeBook")
        .contextMenu { hideButton(book) }
    }

    private func seriesCard(_ name: String, volumes: [Book]) -> some View {
        let covers = Array(volumes.prefix(3))
        return NavigationLink(value: name) {
            HStack(spacing: 16) {
                ZStack {
                    ForEach(Array(covers.enumerated().reversed()), id: \.element.id) { index, book in
                        let offset = Double(index) - Double(covers.count - 1) / 2
                        cover(book, pixels: 220).frame(width: 56)
                            .rotationEffect(.degrees(offset * 8)).offset(x: offset * 19)
                    }
                }
                .frame(width: 104, height: 88)
                VStack(alignment: .leading, spacing: 6) {
                    Text(name).font(.headline).lineLimit(2)
                    Text("\(volumes.count) 卷").font(.subheadline).foregroundStyle(muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(muted)
            }
            .padding(14)
            .background(surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.07)) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("\(name)，共 \(volumes.count) 卷")
        .accessibilityIdentifier("series-" + name)
    }

    private func volumeCard(_ book: Book, showSeries: Bool) -> some View {
        let page = book.savedPage + 1
        let total = book.pages.count
        let started = book.hasProgress
        let status = !started ? "\(total) 页" : (page == total ? "已读完" : "第 \(page) / \(total) 页")
        return Button { open(book) } label: {
            VStack(alignment: .leading, spacing: 8) {
                cover(book).padding(.bottom, 4)
                Text(showSeries ? book.fullTitle : book.displayTitle).font(.headline).lineLimit(2)
                HStack(spacing: 5) {
                    if started { Image(systemName: page == total ? "checkmark.circle.fill" : "bookmark.fill") }
                    Text(status)
                }
                .font(.subheadline.monospacedDigit()).foregroundStyle(started ? accent : muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(book.fullTitle)，\(status)")
        .accessibilityIdentifier("volume-" + book.id.uuidString)
        .contextMenu {
            hideButton(book)
            Button("移出书架", systemImage: "trash", role: .destructive) { removing = book }
        }
    }

    private func hideButton(_ book: Book) -> some View {
        Button("隐藏", systemImage: "eye.slash") { store.hide(book.id.uuidString) }
    }

    private var emptyShelf: some View {
        VStack(spacing: 16) {
            ShelfIllustration().padding(.bottom, 12)
            Text("导入第一卷漫画").font(.title.bold())
            Text("选择图片文件夹，或打开 ZIP、RAR、CBZ、CBR 漫画包。")
                .foregroundStyle(muted)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { importActions }
                VStack(spacing: 12) { importActions }
            }
            .padding(.top, 12)
            if !incoming.isEmpty {
                Button { ingest(incoming) } label: {
                    Label("导入已传入的 \(incoming.count) 项", systemImage: "tray.and.arrow.down")
                        .frame(minHeight: 44)
                }
            }
        }
        .multilineTextAlignment(.center).tint(accent)
    }

    @ViewBuilder private var importActions: some View {
        Button { pick(true) } label: {
            Label("导入文件夹", systemImage: "folder").padding(.horizontal, 18)
                .frame(minHeight: 50).foregroundStyle(paper).background(accent, in: Capsule())
        }
        Button { pick(false) } label: {
            Label("压缩包或图片", systemImage: "doc.zipper").padding(.horizontal, 18)
                .frame(minHeight: 50).foregroundStyle(accent).background(accent.opacity(0.10), in: Capsule())
        }
    }
    func ingest(_ urls: [URL]) {
        guard busy == nil, !urls.isEmpty else { return }
        let targetSeries = seriesPath.last
        busy = "正在查找漫画…"
        Task {
            var failures: [String] = []
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let volumes = try await Task.detached { try Library.volumes(url) }.value
                    let series = targetSeries ?? (Library.directory(url) && !volumes.contains(url) ? url.lastPathComponent : nil)
                    for (index, volume) in volumes.enumerated() {
                        let count = volumes.count > 1 ? "（\(index + 1)/\(volumes.count)）" : ""
                        busy = "正在导入\(count)\n" + volume.lastPathComponent
                        do { _ = try await Task.detached { try Library.importVolume(volume, series: series) }.value }
                        catch { failures.append(volume.lastPathComponent + "：" + error.localizedDescription) }
                    }
                } catch { failures.append(error.localizedDescription) }
            }
            reload()
            busy = nil
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
        }
    }
}

private struct ShelfIllustration: View {
    var body: some View {
        ZStack {
            cover(.init(red: 0.22, green: 0.39, blue: 0.38), symbol: "moon.stars.fill")
                .rotationEffect(.degrees(-17)).offset(x: -54, y: 12)
            cover(.init(red: 0.82, green: 0.33, blue: 0.16), symbol: "sun.max.fill")
                .rotationEffect(.degrees(17)).offset(x: 54, y: 12)
            cover(.init(red: 0.13, green: 0.18, blue: 0.26), symbol: "mountain.2.fill")
        }
        .frame(width: 230, height: 170)
        .accessibilityHidden(true)
    }

    private func cover(_ color: Color, symbol: String) -> some View {
        ZStack {
            color
            VStack(spacing: 6) {
                Rectangle().frame(height: 3)
                Rectangle().frame(width: 36, height: 2)
                Spacer()
                Image(systemName: symbol).font(.system(size: 38))
                Spacer()
                Rectangle().frame(width: 18, height: 3)
            }
            .padding(16)
            .foregroundStyle(Color(red: 1, green: 0.9, blue: 0.72))
            Rectangle().fill(.black.opacity(0.15)).frame(width: 6).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 94, height: 132)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .shadow(color: .black.opacity(0.2), radius: 6, y: 5)
    }
}
