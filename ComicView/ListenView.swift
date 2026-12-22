import AVFoundation
import Combine
import SwiftUI

struct ListenView: View {
    @Environment(\.dismiss) var dismiss
    @State private var muted = false
    @State private var following = true
    @State private var scrub: Double?
    @EnvironmentObject var deck: Deck
    @EnvironmentObject var store: MediaStore
    private var format = ReadingFormat()

    var body: some View {
        NavigationStack {
            if let item = deck.work {
                Group {
                    if item.kind == .text {
                        reading(item)
                    } else {
                        audio(item)
                    }
                }
                .navigationTitle(item.kind == .text ? item.title : "正在收听")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("收起") { dismiss() } }
                    if item.kind == .text {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("切换到阅读", systemImage: "book") {
                                deck.pause()
                                dismiss()
                                if store.opened == nil { store.opened = item }
                            }.labelStyle(.iconOnly)
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("结束收听") {
                            deck.close()
                            dismiss()
                        }
                    }
                }
            }
        }
        .tint(deck.work?.kind == .text ? format.tint : Color(red: 0.76, green: 0.32, blue: 0.17))
        .preferredColorScheme(deck.work?.kind == .text ? format.scheme : nil)
        .onReceive(
            AVAudioSession.sharedInstance().publisher(for: \.outputVolume)
                .map { $0 == 0 }.removeDuplicates().receive(on: DispatchQueue.main)
        ) { muted = $0 }
    }

    private func reading(_ item: Work) -> some View {
        VStack(spacing: 0) {
            ListeningText(lines: deck.lines, index: deck.index, sentence: deck.spokenSentence,
                          format: format, following: $following)
                .id(item.id)
                .frame(maxWidth: 820)
                .padding(.horizontal, format.margin)
                .overlay(alignment: .bottom) {
                    if !following {
                        Button("回到朗读位置", systemImage: "waveform") { following = true }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                            .padding(.bottom, 12)
                    }
                }
            Divider()
            VStack(spacing: 8) {
                HStack(spacing: 16) {
                    if deck.lines.count > 1 {
                        Slider(
                            value: Binding(get: { scrub ?? Double(deck.index) }, set: { scrub = $0 }),
                            in: 0...Double(deck.lines.count - 1),
                            onEditingChanged: { dragging in
                                if !dragging, let target = scrub {
                                    scrub = nil
                                    following = true
                                    deck.seek(Int(target.rounded()))
                                }
                            })
                            .accessibilityLabel("朗读进度")
                    }
                    Text("第 \(Int(scrub?.rounded() ?? Double(deck.index)) + 1) 段 / \(deck.lines.count)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                }
                transport(item)
                controls(item)
                status
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 24).padding(.vertical, 10)
        }
        .background(format.background.ignoresSafeArea())
    }

    private func audio(_ item: Work) -> some View {
        ScrollView {
            VStack(spacing: 26) {
                Jacket(item: item).frame(width: 164, height: 224).shadow(
                    color: .black.opacity(0.17), radius: 14, y: 8)
                Text(item.title).font(.title2.bold()).multilineTextAlignment(.center)
                Slider(
                    value: Binding(get: { min(deck.duration, deck.elapsed) }, set: { deck.scrub($0) }),
                    in: 0...max(1, deck.duration))
                Text(clockText(deck.elapsed) + " / " + clockText(deck.duration)).monospacedDigit()
                transport(item)
                controls(item)
                status
            }.padding(28).frame(maxWidth: 540).frame(maxWidth: .infinity)
        }
    }

    private func transport(_ item: Work) -> some View {
        HStack(spacing: 44) {
            Button("后退", systemImage: item.kind == .audio ? "gobackward.15" : "backward.end.fill") {
                following = true
                deck.skip(-1)
            }
            Button(deck.playing ? "暂停" : "播放", systemImage: deck.playing ? "pause.circle.fill" : "play.circle.fill") {
                deck.toggle()
            }.font(.system(size: item.kind == .audio ? 64 : 50)).accessibilityIdentifier("toggleAudio")
            Button("前进", systemImage: item.kind == .audio ? "goforward.15" : "forward.end.fill") {
                following = true
                deck.skip(1)
            }
        }.font(.title2).labelStyle(.iconOnly)
    }

    @ViewBuilder private var status: some View {
        if muted {
            Label("媒体音量为零，请按音量加键", systemImage: "speaker.slash.fill")
                .font(.callout).foregroundStyle(.orange)
        }
        if let message = deck.message { Text(message).foregroundStyle(.secondary) }
        if deck.work?.kind == .text {
            Group {
                if deck.generating {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(deck.voice.model + " · 正在本机生成朗读…")
                    }
                } else if deck.hasNeuralAudio {
                    Text(deck.voice.model + " · " + deck.voice.rawValue + " · 离线朗读")
                        .accessibilityIdentifier("neuralAudio")
                } else {
                    Text(deck.voice.model)
                }
            }
            .font(.caption).foregroundStyle(.secondary).frame(minHeight: 20)
        }
    }

    let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    func controls(_ item: Work) -> some View {
        HStack(spacing: 28) {
            Menu(String(format: "%g×", deck.speed)) {
                ForEach(item.kind == .text ? [Float(0.8), 0.9, 1, 1.1, 1.25] : rates, id: \.self) { rate in
                    Button(String(format: "%g×", rate)) { deck.speed = rate }
                }
            }
            if item.kind == .text {
                Menu(deck.voice.label) {
                    ForEach([Narrator.female.model, Narrator.serena.model, Narrator.qwenSerena.model, Narrator.qwenSerena8.model], id: \.self) { model in
                        Section(model) {
                            ForEach(Narrator.allCases.filter { $0.model == model }, id: \.self) { voice in
                                Button {
                                    following = true
                                    deck.voice = voice
                                } label: {
                                    if voice == deck.voice { Label(voice.label, systemImage: "checkmark") }
                                    else { Text(voice.label) }
                                }
                            }
                        }
                    }
                }.accessibilityIdentifier("narratorVoice")
                Menu("目录") {
                    ForEach(deck.lines.chapters, id: \.self) { i in
                        Button(String(deck.lines[i].text.prefix(40))) {
                            following = true
                            deck.seek(i)
                        }
                    }
                }
            }
            Menu {
                ForEach([10, 20, 30, 60], id: \.self) { n in Button("\(n) 分钟") { deck.sleep(n) } }
                if item.kind == .text { Button("本章结束") { deck.sleep(-1) } }
                Button("关闭定时") { deck.sleep(0) }
            } label: {
                if let date = deck.sleepUntil {
                    Text(date, style: .time)
                } else {
                    Text(deck.stopAtChapter ? "本章结束" : "定时")
                }
            }
        }
    }
}

// Keep the transcript virtualized even when a book has tens of thousands of
// paragraphs. A change of sentence only touches the old and new visible rows.
private struct ListeningText: UIViewRepresentable {
    let lines: BookLines
    let index: Int
    let sentence: NSRange?
    let format: ReadingFormat
    @Binding var following: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITableView {
        let table = TranscriptTable(frame: .zero, style: .plain)
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.allowsSelection = false
        table.showsVerticalScrollIndicator = false
        table.contentInsetAdjustmentBehavior = .never
        // Estimated offsets drift by dozens of paragraphs when the iPad rotates.
        // Only the small transcript window needs exact row heights.
        table.estimatedRowHeight = 0
        table.accessibilityIdentifier = "listeningText"
        table.register(ParagraphCell.self, forCellReuseIdentifier: "line")
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.onResize = { [weak coordinator = context.coordinator] table in
            coordinator?.placed = false
            coordinator?.scheduleFollow(in: table)
        }
        return table
    }

    func updateUIView(_ table: UITableView, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.owner
        coordinator.owner = self
        let changed = index != previous.index || sentence != previous.sentence
        if changed {
            for line in Set([previous.index, index]) where coordinator.window.contains(line) {
                if let cell = table.cellForRow(at: coordinator.path(for: line)) as? ParagraphCell {
                    cell.mark(line == index ? sentence : nil)
                }
            }
        }
        // Between clips there may be a short silence. Do not jump back to
        // the top of a long paragraph while the next sentence is generated.
        let newTarget = index != previous.index || (changed && sentence != nil)
        guard following, newTarget || !previous.following || !coordinator.placed else { return }
        coordinator.scheduleFollow(in: table)
    }

    @MainActor final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var owner: ListeningText
        var placed = false
        private var pending = false
        private let sizingCell = ParagraphCell(style: .default, reuseIdentifier: nil)
        private var measuredWidth: CGFloat = 0
        private var heights: [Int: CGFloat] = [:]
        // UIKit can request offscreen rows for accessibility snapshots. Keep
        // even that work independent of book length. Progress uses absolute IDs.
        private(set) var window: Range<Int> {
            didSet { heights = heights.filter { window.contains($0.key) } }
        }
        private static func range(around line: Int, count: Int) -> Range<Int> {
            max(0, line - 64)..<min(count, line + 65)
        }
        init(_ owner: ListeningText) {
            self.owner = owner
            window = Self.range(around: owner.index, count: owner.lines.count)
        }
        func path(for line: Int) -> IndexPath {
            IndexPath(row: line - window.lowerBound, section: 0)
        }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            window.count
        }
        func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat {
            let width = tableView.bounds.width
            guard width > 0 else { return 0 }
            if measuredWidth != width {
                measuredWidth = width
                heights.removeAll(keepingCapacity: true)
            }
            let line = window.lowerBound + path.row
            if let height = heights[line] { return height }
            sizingCell.configure(owner.lines[line], format: owner.format)
            let height = sizingCell.height(for: width)
            heights[line] = height
            return height
        }
        func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "line", for: path) as! ParagraphCell
            let line = window.lowerBound + path.row
            cell.configure(owner.lines[line], format: owner.format)
            cell.mark(line == owner.index ? owner.sentence : nil)
            return cell
        }
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            owner.following = false
        }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { extendIfNeeded(scrollView) }
        }
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            extendIfNeeded(scrollView)
        }
        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            extendIfNeeded(scrollView)
        }
        // Shift the window only when scrolling settles, preserving the top
        // paragraph and the exact amount of it already above the viewport.
        private func extendIfNeeded(_ scrollView: UIScrollView) {
            guard let table = scrollView as? UITableView, let rows = table.indexPathsForVisibleRows,
                  let first = rows.first, let last = rows.last,
                  (window.lowerBound > 0 && first.row < 16)
                    || (window.upperBound < owner.lines.count && last.row >= window.count - 16)
            else { return }
            let line = window.lowerBound + first.row
            let offset = table.contentOffset.y - table.rectForRow(at: first).minY
            window = Self.range(around: line + (last.row - first.row) / 2, count: owner.lines.count)
            table.reloadData()
            let top = path(for: line)
            table.scrollToRow(at: top, at: .top, animated: false)
            table.layoutIfNeeded()
            table.contentOffset.y = table.rectForRow(at: top).minY + offset
        }
        func scheduleFollow(in table: UITableView) {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self, weak table] in
                guard let self, let table else { return }
                self.pending = false
                self.follow(in: table)
            }
        }
        private func follow(in table: UITableView) {
            if measuredWidth != table.bounds.width, table.bounds.width > 0 {
                // UITableView can keep delegate heights from the old width.
                let top = table.indexPathsForVisibleRows?.first
                table.reloadData()
                if !owner.following, let top {
                    table.scrollToRow(at: top, at: .top, animated: false)
                }
            }
            guard owner.following, owner.lines.indices.contains(owner.index),
                  table.bounds.height > 0, !table.isDragging else { return }
            if !window.contains(owner.index) {
                window = Self.range(around: owner.index, count: owner.lines.count)
                table.reloadData()
                placed = false
            }
            let target = path(for: owner.index)
            table.layoutIfNeeded()
            // A prefetched cell can exist outside the viewport.
            if !placed || table.indexPathsForVisibleRows?.contains(target) != true {
                table.scrollToRow(at: target, at: .middle, animated: false)
                table.layoutIfNeeded()
                placed = true
                extendIfNeeded(table)
            }
            guard let cell = table.cellForRow(at: self.path(for: owner.index)) as? ParagraphCell else { return }
            let rect = cell.readingRect(in: table)
            // Leave the page still until the active sentence approaches an edge.
            let bounds = table.bounds
            guard rect.minY < bounds.minY - 1 || rect.maxY > bounds.maxY - 12 else { return }
            let end = max(0, table.contentSize.height - bounds.height)
            let space = max(0, (bounds.height - rect.height) * 0.34)
            let y = min(end, max(0, rect.minY - space))
            if abs(y - bounds.minY) > 1 {
                table.setContentOffset(CGPoint(x: 0, y: y), animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
    }
}

private final class TranscriptTable: UITableView {
    var onResize: ((UITableView) -> Void)?
    private var previousSize = CGSize.zero
    override func layoutSubviews() {
        super.layoutSubviews()
        if previousSize != bounds.size {
            previousSize = bounds.size
            onResize?(self)
        }
    }
}

private final class ParagraphCell: UITableViewCell {
    private let body = UITextView(usingTextLayoutManager: false)
    private var marked: NSRange?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        body.backgroundColor = .clear
        body.isEditable = false
        body.isSelectable = false
        body.isScrollEnabled = false
        body.isUserInteractionEnabled = false
        body.isAccessibilityElement = true
        body.accessibilityTraits = .staticText
        body.textContainer.lineFragmentPadding = 0
        body.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            body.topAnchor.constraint(equalTo: contentView.topAnchor),
            body.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func height(for width: CGFloat) -> CGFloat {
        ceil(body.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    func configure(_ line: Line, format: ReadingFormat) {
        marked = nil
        let size = line.heading ? format.size + 6 : format.size
        let base = UIFont.systemFont(ofSize: size, weight: line.heading || format.bold ? .bold : .regular)
        let design: UIFontDescriptor.SystemDesign = format.face == 1 ? .serif : format.face == 2 ? .rounded : .default
        let font = base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? base
        let style = NSMutableParagraphStyle()
        style.lineSpacing = format.leading
        if format.indent && !line.heading { style.firstLineHeadIndent = 2 * size }
        let gap = (line.heading ? 14 : 2) + (format.leading + 8) / 2
        body.textContainerInset = UIEdgeInsets(top: gap, left: 0, bottom: gap, right: 0)
        let text = line.image != nil && line.text.isEmpty ? "［插图］" : line.text
        body.attributedText = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: UIColor.label, .kern: format.tracking, .paragraphStyle: style
        ])
        body.accessibilityLabel = text
        body.accessibilityIdentifier = "listeningParagraph"
        body.accessibilityValue = nil
    }

    func mark(_ range: NSRange?) {
        guard range != marked else { return }
        if let marked { body.textStorage.removeAttribute(.backgroundColor, range: marked) }
        marked = nil
        body.accessibilityIdentifier = "listeningParagraph"
        body.accessibilityValue = nil
        guard let range, NSMaxRange(range) <= body.textStorage.length else { return }
        marked = range
        let color = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor.systemOrange.withAlphaComponent(0.44)
            : UIColor(red: 1, green: 0.84, blue: 0.36, alpha: 0.65) }
        body.textStorage.addAttribute(.backgroundColor, value: color, range: range)
        body.accessibilityIdentifier = "spokenSentence"
        body.accessibilityValue = (body.textStorage.string as NSString).substring(with: range)
    }

    func readingRect(in table: UITableView) -> CGRect {
        let manager = body.layoutManager
        manager.ensureLayout(for: body.textContainer)
        let glyphs = manager.glyphRange(forCharacterRange: marked ?? NSRange(location: 0, length: 1),
                                       actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: body.textContainer)
        return body.convert(rect.offsetBy(dx: 0, dy: body.textContainerInset.top), to: table)
    }
}
