import PDFKit
import SwiftUI

struct ReadingFormat: DynamicProperty {
    @AppStorage("fontSize") var size = 22.0
    @AppStorage("leading") var leading = 10.0
    @AppStorage("margin") var margin = 32.0
    @AppStorage("face") var face = 0
    @AppStorage("paper") var paper = 0
    @AppStorage("typeWeight") var bold = false
    @AppStorage("tracking") var tracking = 0.0
    @AppStorage("indent") var indent = false

    var background: Color {
        switch paper {
        case 1: Color(red: 0.98, green: 0.94, blue: 0.84)
        case 2: Color(red: 0.83, green: 0.91, blue: 0.83)
        case 3: Color(white: 0.14)
        case 4: .black
        default: Color(uiColor: .systemBackground)
        }
    }
    var tint: Color { paper >= 3 ? .orange : Color(red: 0.62, green: 0.24, blue: 0.12) }
    var scheme: ColorScheme? { paper == 0 ? nil : paper >= 3 ? .dark : .light }
}

struct TextReader: View {
    let item: Work
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var deck: Deck
    @EnvironmentObject var store: MediaStore
    @State private var lines = BookLines()
    @State private var anchor: Int?
    @State private var visible: Int?
    @State private var scrub: Double?
    @State private var controls = true
    @State private var settings = false
    @State private var directory: OutlineSection?
    @State private var marks = [Int: String]()
    @State private var editing: Int?
    @State private var note = ""
    @State private var error = ""
    @State private var original = true
    @State private var pdfPage = 0
    @State private var listening = false
    private var format = ReadingFormat()
    @AppStorage("pageMode") var pageMode = false
    @AppStorage("horizontalText") var horizontal = false
    @AppStorage("spreadText") var spread = true

    var isPDF: Bool { item.ext == "pdf" && original }
    var current: Int { min(max(0, anchor ?? item.position), max(0, lines.count - 1)) }
    var active: Bool { deck.work?.id == item.id }
    var markKey: String { "notes." + item.id }
    func go(_ n: Int) {
        guard lines.indices.contains(n) else { return }
        visible = n
        anchor = n
        pdfPage = lines[n].pdfPage ?? 0
        savePosition(n)
    }
    private func finishScroll() {
        guard let n = visible, n != anchor, lines.indices.contains(n) else { return }
        anchor = n
        if !active || !deck.playing { savePosition(n) }
    }
    private func savePosition(_ n: Int) {
        UserDefaults.standard.set(n, forKey: "line." + item.id)
        if active && !deck.playing && deck.index != n { deck.seek(n) }
    }
    func saveNotes() { UserDefaults.standard.set(try? JSONEncoder().encode(marks), forKey: markKey) }
    func hear(_ n: Int) {
        do {
            try deck.start(item, lines: lines, at: n)
            listening = true
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        ZStack {
            format.background.ignoresSafeArea()
            if lines.isEmpty {
                ProgressView()
            } else if isPDF {
                PDFCanvas(url: item.url, page: $pdfPage).onTapGesture { controls.toggle() }
                    .onChange(of: pdfPage) { _, n in
                        if lines[current].pdfPage != n, let i = lines.firstLine(on: n) {
                            go(i)
                        }
                    }
            } else if horizontal {
                pages
            } else {
                content
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if controls {
                HStack {
                    Button {
                        finishScroll()
                        store.opened = nil
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 32, height: 32)
                    }.accessibilityLabel("返回").accessibilityIdentifier("closeText")
                    Text(item.title).font(.headline).lineLimit(1)
                    Spacer()
                    Button("收藏段落", systemImage: marks[current] == nil ? "bookmark" : "bookmark.fill") {
                        finishScroll()
                        if marks[current] == nil {
                            marks[current] = ""
                            saveNotes()
                        } else {
                            directory = .bookmarks
                        }
                    }.disabled(lines.isEmpty)
                    Button("从这里听", systemImage: "headphones") {
                        finishScroll()
                        hear(current)
                    }.disabled(lines.isEmpty).accessibilityIdentifier("readAloud")
                }.labelStyle(.iconOnly).buttonStyle(.bordered).padding(10).background(
                    .regularMaterial, in: Capsule()
                )
                .padding(.horizontal, 12)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if controls {
                HStack {
                    Button("目录", systemImage: "list.bullet") { directory = .chapters }
                        .disabled(lines.isEmpty).accessibilityIdentifier("outline")
                    if lines.count > 1 {
                        Slider(
                            value: Binding(get: { scrub ?? Double(current) }, set: { scrub = $0 }),
                            in: 0...Double(lines.count - 1),
                            onEditingChanged: { dragging in
                                if !dragging, let target = scrub {
                                    scrub = nil
                                    go(Int(target.rounded()))
                                }
                            })
                    }
                    Text("\(Int(((scrub ?? Double(current)) + 1) / Double(max(1, lines.count)) * 100))%").font(
                        .caption.monospacedDigit())
                    if item.ext == "pdf" {
                        Button(original ? "文字" : "原版") {
                            original.toggle()
                            go(current)
                        }.labelStyle(.titleOnly)
                    }
                    Button("排版", systemImage: "textformat.size") { settings = true }.disabled(isPDF)
                }.labelStyle(.iconOnly).padding(.horizontal, 20).frame(height: 56).background(
                    .regularMaterial, in: Capsule()
                )
                .padding(12)
            }
        }
        .tint(format.tint)
        .preferredColorScheme(format.scheme)
        .statusBarHidden(!controls)
        .task {
            guard lines.isEmpty else { return }
            do {
                let content = active ? deck.lines : try await item.lines()
                try Task.checkCancellation()
                lines = content
                if let data = UserDefaults.standard.data(forKey: markKey) {
                    marks = (try? JSONDecoder().decode([Int: String].self, from: data)) ?? [:]
                }
                go(min(max(0, item.position), lines.count - 1))
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
        .onChange(of: deck.index) { _, n in if active && deck.playing { go(n) } }
        .sheet(isPresented: $settings) { options.presentationDetents([.medium, .large]) }
        .sheet(item: $directory) { section in
            ReadingOutline(title: item.title, lines: lines, marks: marks, go: go, remove: removeMark, mode: section)
        }
        .fullScreenCover(
            isPresented: $listening,
            onDismiss: {
                controls = true
                go(item.position)
            }
        ) { ListenView() }
        .alert("段落笔记", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("写下想法", text: $note)
            Button("保存") {
                if let i = editing {
                    marks[i] = note
                    saveNotes()
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("阅读提示", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button("好") { if lines.isEmpty { dismiss() } }
        } message: {
            Text(error)
        }
    }
    var pages: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let columns = spread && width > 850 ? 2 : 1
            let available = max(90, width / CGFloat(columns) - format.margin * 2)
            let chars = max(1, Int(available / (format.size + format.tracking)))
            let rows = max(1, Int(max(100, proxy.size.height - 32) / (format.size * 1.35 + format.leading)))
            PageColumns(
                lines: lines, columns: columns, chars: chars, rows: rows, margin: format.margin, anchor: $anchor, go: go
            ) { i in
                paragraph(i)
            }
            .contentShape(Rectangle()).onTapGesture { controls.toggle() }
        }
    }
    var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: format.leading + 8) {
                ForEach(lines.indices, id: \.self) { i in
                    // Keep one stable row per ID so the lazy stack can skip offscreen paragraphs.
                    VStack(alignment: .leading, spacing: 0) { paragraph(i) }
                }
            }.scrollTargetLayout().frame(maxWidth: 820).padding(.horizontal, format.margin)
        }
        .contentMargins(.vertical, 12, for: .scrollContent)
        .clipped()
        .modifier(VerticalReadingPosition(visible: $visible, commit: finishScroll))
        .scrollTargetBehavior(ReadingBehavior(enabled: pageMode))
        .contentShape(Rectangle()).onTapGesture { controls.toggle() }
    }
    private func removeMark(_ i: Int) {
        marks[i] = nil
        saveNotes()
    }
    private func paragraphText(_ line: Line, index: Int) -> Text {
        let prefix = format.indent && !line.heading ? "　　" : ""
        guard active, deck.index == index, let range = deck.spokenSentence,
              let part = Range(range, in: line.text) else { return Text(prefix + line.text) }
        var marked = AttributedString(line.text)
        if let span = Range(part, in: marked) { marked[span].backgroundColor = .orange.opacity(0.38) }
        return Text(AttributedString(prefix) + marked)
    }
    @ViewBuilder func paragraph(_ i: Int) -> some View {
        let line = lines[i]
        if let image = line.image {
            Artwork(url: item.dir.appendingPathComponent(image), pixels: 1600).scaledToFit()
        } else {
            paragraphText(line, index: i)
                .tracking(format.tracking)
                .font(
                    .system(
                        size: line.heading ? format.size + 6 : format.size, weight: line.heading || format.bold ? .bold : .regular,
                        design: format.face == 1 ? .serif : format.face == 2 ? .rounded : .default)
                )
                .lineSpacing(format.leading).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, line.heading ? 14 : 2)
                .background(marks[i] != nil ? Color.yellow.opacity(0.24) : .clear)
                .contextMenu {
                    Button("从这里听", systemImage: "headphones") { hear(i) }
                    Button("划线和笔记", systemImage: "highlighter") {
                        note = marks[i] ?? ""
                        editing = i
                    }
                    if marks[i] != nil {
                        Button("移除标记", role: .destructive) { removeMark(i) }
                    }
                    Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = line.text }
                }
        }
    }
    var options: some View {
        NavigationStack {
            Form {
                Picker("主题", selection: format.$paper) {
                    ForEach(Array(["跟随系统", "纸张", "护眼", "夜色", "纯黑"].enumerated()), id: \.offset) {
                        Text($0.element).tag($0.offset)
                    }
                }.pickerStyle(.segmented)
                Picker("字体", selection: format.$face) {
                    Text("系统").tag(0)
                    Text("衬线").tag(1)
                    Text("圆体").tag(2)
                }
                LabeledContent("字号 · \(Int(format.size))") { Slider(value: format.$size, in: 15...40, step: 1) }
                LabeledContent("行距") { Slider(value: format.$leading, in: 2...22) }
                LabeledContent("页边距") { Slider(value: format.$margin, in: 12...90) }
                LabeledContent("字距") { Slider(value: format.$tracking, in: 0...6) }
                Toggle("加粗", isOn: format.$bold)
                Toggle("首行缩进", isOn: format.$indent)
                Toggle("左右翻页", isOn: $horizontal)
                if horizontal { Toggle("横屏双栏", isOn: $spread) } else { Toggle("整屏上下翻阅", isOn: $pageMode) }
            }.navigationTitle("阅读排版").toolbar { Button("完成") { settings = false } }
        }
    }
}

private enum OutlineSection: Identifiable {
    case chapters, bookmarks
    var id: Self { self }
}

private struct ReadingOutline: View {
    let title: String
    let lines: BookLines
    let marks: [Int: String]
    let go: (Int) -> Void
    let remove: (Int) -> Void
    @State var mode: OutlineSection
    @State private var query = ""
    @State private var matches: [Int]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Picker("", selection: $mode) {
                    Text("目录").tag(OutlineSection.chapters)
                    Text("书签与笔记").tag(OutlineSection.bookmarks)
                }.pickerStyle(.segmented)
                let hits = query.isEmpty
                    ? (mode == .chapters ? lines.chapters : marks.keys.filter(lines.indices.contains).sorted())
                    : (matches ?? [])
                if !query.isEmpty && matches == nil {
                    ProgressView()
                } else if hits.isEmpty {
                    Text(query.isEmpty ? "长按正文添加划线或笔记" : "没有匹配的段落").foregroundStyle(.secondary)
                }
                ForEach(hits, id: \.self) { i in
                    Button {
                        go(i)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading) {
                            Text(lines[i].text).lineLimit(2)
                            if let memo = marks[i], !memo.isEmpty { Text(memo).foregroundStyle(.secondary) }
                        }
                    }.swipeActions {
                        if marks[i] != nil {
                            Button("删除", role: .destructive) { remove(i) }
                        }
                    }
                }
            }.searchable(text: $query, prompt: "搜索全文").navigationTitle(title)
                .toolbar { Button("完成") { dismiss() } }
                .task(id: query) {
                    matches = nil
                    let term = query
                    guard !term.isEmpty else { return }
                    do {
                        try await Task.sleep(for: .milliseconds(220))
                        let found = try await lines.matches(term)
                        try Task.checkCancellation()
                        matches = found
                    } catch { return }
                }
        }
    }
}

struct PDFCanvas: UIViewRepresentable {
    let url: URL
    @Binding var page: Int
    class Coordinator: NSObject {
        var owner: PDFCanvas
        init(_ owner: PDFCanvas) { self.owner = owner }
        @objc func moved(_ note: Notification) {
            guard let view = note.object as? PDFView, let p = view.currentPage,
                let n = view.document?.index(for: p)
            else { return }
            DispatchQueue.main.async { self.owner.page = n }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = PDFDocument(url: url)
        view.autoScales = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.moved), name: .PDFViewPageChanged, object: view)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        if let p = view.document?.page(at: page), p !== view.currentPage { view.go(to: p) }
    }
}

// Keep scrollPosition's per-paragraph updates out of TextReader.body. Reading
// the live ID there would make SwiftUI diff the long list at each paragraph.
private struct VerticalReadingPosition: ViewModifier {
    @Binding var visible: Int?
    let commit: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .scrollPosition(id: $visible, anchor: .top)
            .onScrollPhaseChange { _, phase in
                if phase == .idle { commit() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { commit() }
            }
            .onDisappear(perform: commit)
    }
}

struct ReadingBehavior: ScrollTargetBehavior {
    let enabled: Bool
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        if enabled { PagingScrollTargetBehavior().updateTarget(&target, context: context) }
    }
}

// Break on paragraph boundaries. A long paragraph can scroll within its column.
private struct PageColumns<Paragraph: View>: View {
    let lines: BookLines
    let columns: Int
    let chars: Int
    let rows: Int
    let margin: Double
    @Binding var anchor: Int?
    let go: (Int) -> Void
    @ViewBuilder var paragraph: (Int) -> Paragraph
    @State private var breaks: [Int] = []
    @State private var turn: Int?
    func page(for line: Int) -> Int {
        var lower = 0, upper = breaks.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if breaks[mid] <= line { lower = mid + 1 } else { upper = mid }
        }
        return max(0, lower - 1) / columns
    }
    var body: some View {
        let layout = [columns, chars, rows, lines.count]
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(0..<((breaks.count + columns - 1) / columns), id: \.self) { i in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(0..<columns, id: \.self) { col in
                            let c = i * columns + col
                            ScrollView {
                                if c < breaks.count {
                                    let end = c + 1 < breaks.count ? breaks[c + 1] : lines.count
                                    VStack(alignment: .leading, spacing: 12) {
                                        ForEach(breaks[c]..<end, id: \.self) { n in paragraph(n) }
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, margin)
                                        .padding(.vertical, 10)
                                }
                            }.frame(maxWidth: .infinity)
                        }
                    }.containerRelativeFrame(.horizontal)
                }
            }.scrollTargetLayout()
        }.scrollIndicators(.hidden).scrollTargetBehavior(.paging).scrollPosition(id: $turn, anchor: .leading)
            .task(id: layout) {
                guard let newBreaks = try? await lines.columnStarts(chars: chars, rows: rows),
                      !Task.isCancelled else { return }
                breaks = newBreaks
                turn = page(for: anchor ?? 0)
            }
            .onChange(of: anchor) { _, n in if let n { turn = page(for: n) } }
            .onChange(of: turn) { _, n in
                if let n, breaks.indices.contains(n * columns), page(for: anchor ?? 0) != n {
                    go(breaks[n * columns])
                }
            }
    }
}
