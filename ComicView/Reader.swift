import SwiftUI

struct Artwork: View {
    let url: URL
    let pixels: Int
    var part: ComicPart = .full
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable() }
            else if failed { Image(systemName: "photo.badge.exclamationmark").accessibilityLabel("图片读取失败") }
            else { ProgressView() }
        }.task(id: url) {
            image = nil
            failed = false
            let loaded = await PageImages.shared.image(url, pixels: pixels)
            if !Task.isCancelled { image = loaded.map(part.crop); failed = loaded == nil }
        }
    }
}

private final class ComicLayouts {
    let book: Book
    init(_ book: Book) { self.book = book }
    lazy var whole = ComicLayout(book, split: false, rightFirst: false)
    lazy var leftFirst = ComicLayout(book, split: true, rightFirst: false)
    lazy var rightFirst = ComicLayout(book, split: true, rightFirst: true)
}

struct Reader: View {
    @State private var layouts: ComicLayouts
    private var book: Book { layouts.book }
    @State private var second: Bool
    let volumes: [Book]
    @AppStorage("lastBook") private var lastBook = ""
    @Environment(\.dismiss) private var dismiss
    @AppStorage("continuousReading") private var continuous = false
    @AppStorage("rightToLeft") private var rtl = false
    @AppStorage("comicSpreadRightFirst") private var spreadRightFirst = true
    @State private var page: Int
    @State private var jump = 0
    private enum Controls {
        case hidden, toolbar, progress
    }

    @State private var controls: Controls = .hidden
    @State private var window: UIWindow?
    @State private var initialOrientation: UIInterfaceOrientationMask?
    @State private var localLandscape: Bool?
    @State private var scrubPage: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize

    private var reversed: Bool { rtl && !continuous }
    init(book: Book, volumes: [Book]) {
        self.volumes = volumes
        _layouts = State(initialValue: ComicLayouts(book))
        _second = State(initialValue: Self.savedSecond(book))
        _page = State(initialValue: book.savedPage)
    }
    private func adjacent(_ offset: Int) -> Book? {
        guard let index = volumes.firstIndex(where: { $0.id == book.id }),
              volumes.indices.contains(index + offset) else { return nil }
        return volumes[index + offset]
    }

    private func switchVolume(to target: Book) {
        let saved = target.savedPage
        layouts = ComicLayouts(target)
        second = Self.savedSecond(target)
        page = saved
        lastBook = target.id.uuidString
        UserDefaults.standard.set(saved, forKey: lastBook)
        scrubPage = nil
        controls = .hidden
    }

    private static func savedSecond(_ book: Book) -> Bool {
        UserDefaults.standard.integer(forKey: book.id.uuidString + ".second") == book.savedPage + 1
    }

    // The shelf and jump controls always use original image numbers.
    private func volumePage(_ layout: ComicLayout) -> Binding<Int> {
        let previous = layout.index(page, second: second)
        return Binding(get: {
            book.id == layout.book.id ? layout.index(page, second: second) : previous
        }, set: { value in
            guard book.id == layout.book.id, layout.pages.indices.contains(value) else { return }
            let source = layout.pages[value].source
            if layout.split || source != page { second = value != layout.starts[source] }
            page = source
        })
    }

    func move(_ next: Int) {
        guard book.pages.indices.contains(next), next != page || second else { return }
        second = false
        page = next
        jump += 1
    }
    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            let readingLandscape = localLandscape ?? landscape
            let sideways = readingLandscape != landscape
            let width = sideways ? geometry.size.height : geometry.size.width
            let height = sideways ? geometry.size.width : geometry.size.height
            canvas(width: width, height: height, isLandscape: readingLandscape)
                .rotationEffect(.degrees(sideways ? (readingLandscape ? 90 : -90) : 0))
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .background(.black)
        .ignoresSafeArea()
        .preferredColorScheme(.dark).tint(.white)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .background(ReaderWindowProbe { resolved in
            guard let resolved else { return }
            Task { @MainActor in window = resolved }
        })
        .onDisappear {
            guard let initialOrientation else { return }
            window?.updateReaderOrientation(nil, request: initialOrientation)
        }
        .onChange(of: [page, second ? 1 : 0]) {
            UserDefaults.standard.set(page, forKey: book.id.uuidString)
            UserDefaults.standard.set(second ? page + 1 : 0, forKey: book.id.uuidString + ".second")
        }
    }
    private func canvas(width: CGFloat, height: CGFloat, isLandscape: Bool) -> some View {
        let layout = isLandscape ? layouts.whole : (spreadRightFirst ? layouts.rightFirst : layouts.leftFirst)
        let position = volumePage(layout)
        let index = position.wrappedValue
        return ZStack(alignment: .top) {
            Color.black
            if continuous {
                PageStrip(book: layout, page: position, jump: jump)
                    .id(isLandscape).id(spreadRightFirst).id(rtl).id(book.id)
                    .onTapGesture { toggleControls() }
                    .accessibilityAction(named: Text("显示或隐藏阅读控件")) { toggleControls() }
            } else {
                PageTurner(book: layout, page: position, rtl: rtl, toggleControls: toggleControls)
                    .id(isLandscape).id(spreadRightFirst).id(rtl).id(book.id)
            }
            if controls != .hidden {
                VStack(alignment: .trailing, spacing: 8) {
                    toolbar(part: layout.pages[index].part, isLandscape: isLandscape, compact: width < 540 || textSize.isAccessibilitySize)
                    if controls == .toolbar, index == layout.pages.count - 1, let next = adjacent(1) {
                        Button { switchVolume(to: next) } label: {
                            HStack(spacing: 10) {
                                Text("下一卷").font(.headline).fixedSize()
                                Text(next.displayTitle).foregroundStyle(.secondary).lineLimit(1)
                                Image(systemName: reversed ? "chevron.left" : "chevron.right")
                                    .font(.caption.bold())
                            }
                            .padding(.horizontal, 16).frame(minHeight: 48)
                            .background(.regularMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("nextVolume")
                    }
                    if controls == .progress {
                        progressPanel(layout, position)
                            .frame(maxWidth: 420)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, width < 540 ? 10 : 24)
                .padding(.top, height < 430 ? 12 : 28)
            }
        }.frame(width: width, height: height)
    }

    private func toolbar(part: ComicPart, isLandscape: Bool, compact: Bool) -> some View {
        HStack(spacing: compact ? 4 : 8) {
            Button { dismiss() } label: { toolbarIcon("chevron.backward") }
                .accessibilityLabel("书架")
                .keyboardShortcut(.cancelAction)
            if !compact {
                Text(book.fullTitle).font(.subheadline.weight(.semibold))
                    .lineLimit(1).padding(.horizontal, 4).layoutPriority(-1)
            }
            Spacer(minLength: 0)
            Button { setControls(controls == .progress ? .toolbar : .progress) } label: {
                HStack(spacing: 6) {
                    Text("\(page + 1) / \(book.pages.count)" + part.label).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.72)
                    Image(systemName: controls == .progress ? "chevron.up" : "chevron.down")
                        .font(.caption.bold()).accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, compact ? 8 : 14).frame(minHeight: 44)
                .background(.white.opacity(controls == .progress ? 0.24 : 0.12), in: Capsule())
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("pageCount")
            .accessibilityHint(controls == .progress ? "收起阅读进度" : "打开阅读进度")
            Button { rotate(isLandscape: isLandscape) } label: {
                toolbarIcon(isLandscape ? "ipad" : "ipad.landscape")
            }.accessibilityLabel(isLandscape ? "切换到竖屏" : "强制横屏")
            Menu {
                Button(continuous ? "切换为左右翻页" : "切换为上下滚动",
                       systemImage: continuous ? "arrow.left.and.right" : "arrow.up.and.down") { continuous.toggle() }
                if !continuous { Toggle("从右向左翻页", isOn: $rtl) }
                Section("横图阅读顺序") {
                    Picker("横图阅读顺序", selection: $spreadRightFirst) {
                        Text("先右后左").tag(true)
                        Text("先左后右").tag(false)
                    }
                    .pickerStyle(.inline)
                }
                if volumes.count > 1 {
                    Section("同系列") {
                        if let previous = adjacent(-1) {
                            Button("上一卷 · " + previous.displayTitle) { switchVolume(to: previous) }
                        }
                        if let next = adjacent(1) {
                            Button("下一卷 · " + next.displayTitle) { switchVolume(to: next) }
                        }
                    }
                }
            } label: { toolbarIcon("slider.horizontal.3") }
            .accessibilityLabel("阅读设置")
            if !isLandscape {
                let order = spreadRightFirst ? "先右后左" : "先左后右"
                Button { spreadRightFirst.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: spreadRightFirst ? "arrow.left" : "arrow.right")
                        if !compact { Text(order).lineLimit(1) }
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, compact ? 0 : 12)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(.white.opacity(0.13), in: Capsule())
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("spreadOrder")
                .accessibilityLabel("横图阅读顺序")
                .accessibilityValue(Text(order))
                .accessibilityHint(spreadRightFirst ? "切换为先左后右" : "切换为先右后左")
            }
            Button { setControls(.hidden) } label: {
                if compact {
                    toolbarIcon("arrow.up.left.and.arrow.down.right")
                } else {
                    Label("全屏", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(minWidth: 72, minHeight: 44)
                        .background(.white.opacity(0.13), in: Capsule())
                        .contentShape(Rectangle())
                }
            }
            .accessibilityIdentifier("hideReaderControls")
            .accessibilityLabel("全屏")
            .accessibilityHint("隐藏工具栏和阅读进度，点画面中央恢复")
        }
        .padding(4)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(.regularMaterial, in: Capsule())
        .buttonStyle(.plain)
    }

    private func toolbarIcon(_ name: String) -> some View {
        Image(systemName: name).font(.body.weight(.medium)).frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func progressPanel(_ layout: ComicLayout, _ position: Binding<Int>) -> some View {
        let preview = scrubPage.map { Int($0.rounded()) } ?? page
        let total = book.pages.count
        return VStack(spacing: 12) {
            HStack(spacing: 14) {
                Artwork(url: book.url(preview), pixels: 220)
                    .id(preview)
                    .scaledToFit().frame(width: 56, height: 76)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("第 \(preview + 1) 页").font(.headline)
                    Text("共 \(total) 页").font(.subheadline).foregroundStyle(.secondary)
                }.monospacedDigit()
                Spacer(minLength: 0)
                if total > 1 {
                    Button {
                        setControls(.toolbar)
                        presentJump()
                    } label: {
                        Label("跳页", systemImage: "number")
                            .font(.subheadline.bold()).padding(.horizontal, 14).frame(minHeight: 44)
                            .background(.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("jumpToPage")
                    .accessibilityLabel("跳至指定页")
                }
            }
            if total > 1 {
                HStack(spacing: 8) {
                    turnButton(reversed ? 1 : -1, layout, position)
                    Slider(value: Binding(get: { scrubPage ?? Double(page) }, set: { value in
                        if scrubPage != nil { scrubPage = value }
                        else { move(Int(value.rounded())) }
                    }), in: 0...Double(total - 1), step: 1) { editing in
                        if editing { scrubPage = Double(page) }
                        else if let preview = scrubPage {
                            scrubPage = nil
                            move(Int(preview.rounded()))
                        }
                    }
                    .environment(\.layoutDirection, reversed ? .rightToLeft : .leftToRight)
                    .accessibilityLabel("跳转页码")
                    .accessibilityValue("第 \(preview + 1) 页，共 \(total) 页")
                    turnButton(reversed ? -1 : 1, layout, position)
                }
            }
        }
        .padding(16)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onDisappear { scrubPage = nil }
    }

    private func presentJump() {
        guard var presenter = window?.rootViewController else { return }
        while let current = presenter.presentedViewController { presenter = current }
        let count = book.pages.count
        let alert = UIAlertController(title: "跳至指定页", message: "请输入 1 到 \(count) 之间的页码", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "当前第 \(page + 1) 页"
            field.keyboardType = .numberPad
            field.returnKeyType = .go
        }
        guard let field = alert.textFields?.first else { return }
        func index(_ text: String?) -> Int? {
            guard let text, let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  (1...count).contains(number) else { return nil }
            return number - 1
        }
        let jump = UIAlertAction(title: "跳转", style: .default) { [weak field] _ in
            if let value = index(field?.text) { move(value) }
        }
        jump.isEnabled = false
        field.addAction(UIAction { [weak field, weak jump] _ in
            jump?.isEnabled = index(field?.text) != nil
        }, for: .editingChanged)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(jump)
        alert.preferredAction = jump
        presenter.present(alert, animated: !reduceMotion)
    }

    private func rotate(isLandscape: Bool) {
        controls = .toolbar
        if localLandscape != nil {
            localLandscape = nil
            if window?.readerOrientation.isLandscape != isLandscape { return }
        }
        guard let window else {
            localLandscape = !isLandscape
            return
        }
        let actual = window.readerOrientation
        let requested: UIInterfaceOrientationMask = isLandscape ? .portrait : .landscapeRight
        if initialOrientation == nil { initialOrientation = actual.readerMask ?? .portrait }
        window.updateReaderOrientation(requested, request: requested) { _ in
            Task { @MainActor in
                window.updateReaderOrientation(nil, request: nil)
                initialOrientation = nil
                // Some iPad windowing modes prohibit scene rotation.
                localLandscape = !isLandscape
            }
        }
    }

    private func toggleControls() {
        switch controls {
        case .hidden, .progress: setControls(.toolbar)
        case .toolbar: setControls(.hidden)
        }
    }

    private func setControls(_ visibility: Controls) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            controls = visibility
        }
    }

    private func turnButton(_ delta: Int, _ layout: ComicLayout, _ position: Binding<Int>) -> some View {
        Button {
            position.wrappedValue += delta
            jump += 1
        } label: {
            Image(systemName: (delta < 0) != reversed ? "chevron.left" : "chevron.right")
                .font(.body.weight(.semibold)).frame(width: 44, height: 44)
        }.accessibilityLabel(delta < 0 ? "上一页" : "下一页")
            .disabled(!layout.pages.indices.contains(position.wrappedValue + delta))
    }

}

// Native cells recycle full-width pages while keeping the scroll offset independent of SwiftUI updates.
private struct PageStrip: UIViewRepresentable {
    let book: ComicLayout
    @Binding var page: Int
    let jump: Int

    final class Table: UITableView {
        var onResize: (() -> Void)?
        private var lastSize = CGSize.zero

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != lastSize, bounds.width > 0, bounds.height > 0 else { return }
            lastSize = bounds.size
            onResize?()
        }
    }

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var owner: PageStrip
        init(_ owner: PageStrip) { self.owner = owner }
        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { owner.book.pages.count }
        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            tableView.bounds.width / owner.book.pages[indexPath.row].ratio + 3
        }
        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "page", for: indexPath)
            let url = owner.book.url(indexPath.row)
            let part = owner.book.pages[indexPath.row].part
            cell.backgroundColor = .black
            cell.contentConfiguration = UIHostingConfiguration {
                Artwork(url: url, pixels: 3000, part: part).id(indexPath.row).padding(.bottom, 3)
            }.margins(.all, 0)
            return cell
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard scrollView.isDragging || scrollView.isDecelerating, let table = scrollView as? UITableView else { return }
            let y = table.contentOffset.y + 1
            let i = y + table.bounds.height >= table.contentSize.height - 1 ? owner.book.pages.count - 1 :
                table.indexPathForRow(at: CGPoint(x: 1, y: max(0, y)))?.row
            if let i, owner.page != i { owner.page = i }
        }
        func restore(_ table: UITableView) {
            guard table.bounds.height > 0 else { return }
            table.scrollToRow(at: IndexPath(row: owner.page, section: 0), at: .top, animated: false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> Table {
        let table = Table(frame: .zero, style: .plain)
        table.backgroundColor = .black
        table.hideComicEdgeEffects()
        table.separatorStyle = .none
        table.allowsSelection = false
        table.contentInsetAdjustmentBehavior = .never
        table.estimatedRowHeight = 0
        table.register(UITableViewCell.self, forCellReuseIdentifier: "page")
        let model = context.coordinator
        table.dataSource = model
        table.delegate = model
        table.onResize = { [weak table, weak model] in
            guard let table, let model else { return }
            table.reloadData()
            model.restore(table)
        }
        return table
    }
    func updateUIView(_ table: Table, context: Context) {
        let changed = context.coordinator.owner.jump != jump
        context.coordinator.owner = self
        if changed { context.coordinator.restore(table) }
    }
}
