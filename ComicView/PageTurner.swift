import SwiftUI
import ImageIO

extension UIScrollView {
    func hideComicEdgeEffects() {
        if #available(iOS 26, *) {
            topEdgeEffect.isHidden = true
            bottomEdgeEffect.isHidden = true
            leftEdgeEffect.isHidden = true
            rightEdgeEffect.isHidden = true
        }
    }
}

actor PageImages {
    static let shared = PageImages()
    private let images = NSCache<NSString, UIImage>()
    private var work: [String: Task<UIImage?, Never>] = [:]
    init() { images.totalCostLimit = 100 * 1024 * 1024 }

    func image(_ url: URL, pixels: Int) async -> UIImage? {
        let key = "\(pixels):\(url.path)"
        if let hit = images.object(forKey: key as NSString) { return hit }
        if let pending = work[key] { return await pending.value }
        let pending = Task.detached(priority: Task.currentPriority) { () -> UIImage? in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }
        work[key] = pending
        let value = await pending.value
        work[key] = nil
        if let value, let cg = value.cgImage {
            images.setObject(value, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        }
        return value
    }
}

// Both halves share one decoded source image. Only the visible crop changes.
enum ComicPart {
    case full, left, right

    var label: String {
        switch self {
        case .full: return ""
        case .left: return " 左半"
        case .right: return " 右半"
        }
    }

    func crop(_ image: UIImage) -> UIImage {
        guard self != .full, let cg = image.cgImage, cg.width >= 2 else { return image }
        let middle = cg.width / 2
        let rect = CGRect(x: self == .left ? 0 : middle, y: 0,
                          width: self == .left ? middle : cg.width - middle, height: cg.height)
        guard let slice = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: slice)
    }
}

struct ComicLayout {
    struct Leaf {
        let source: Int
        let ratio: Double
        let part: ComicPart
    }
    let book: Book
    let split: Bool
    let pages: [Leaf]
    let starts: [Int]

    init(_ book: Book, split: Bool, rightFirst: Bool) {
        self.book = book
        self.split = split
        var pages = [Leaf]()
        var starts = [Int]()
        for (i, page) in book.pages.enumerated() {
            starts.append(pages.count)
            if split && page.ratio > 1 {
                pages.append(Leaf(source: i, ratio: page.ratio / 2, part: rightFirst ? .right : .left))
                pages.append(Leaf(source: i, ratio: page.ratio / 2, part: rightFirst ? .left : .right))
            } else {
                pages.append(Leaf(source: i, ratio: page.ratio, part: .full))
            }
        }
        self.pages = pages
        self.starts = starts
    }

    func url(_ index: Int) -> URL { book.url(pages[index].source) }

    func index(_ source: Int, second: Bool) -> Int {
        let first = starts[source]
        return second && pages[first].part != .full ? first + 1 : first
    }
}

private final class ComicPage: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    let index: Int
    let book: ComicLayout
    var tap: (CGFloat, Bool) -> Void
    let canvas = UIScrollView()
    let art = UIImageView()
    private let loader = UIActivityIndicatorView(style: .medium)
    private var size = CGSize.zero
    private var decode: Task<Void, Never>?

    init(_ index: Int, _ book: ComicLayout, tap: @escaping (CGFloat, Bool) -> Void) {
        self.index = index; self.book = book; self.tap = tap
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() { view = canvas }
    override func viewDidLoad() {
        super.viewDidLoad()
        canvas.backgroundColor = .black
        canvas.hideComicEdgeEffects()
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 4
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.delegate = self
        canvas.panGestureRecognizer.isEnabled = false
        canvas.addSubview(art)
        art.isAccessibilityElement = true
        let leaf = book.pages[index]
        art.accessibilityLabel = "第 \(leaf.source + 1) 页" + leaf.part.label
        art.accessibilityTraits = .image
        art.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "显示或隐藏阅读控件") { [weak self] _ in
            guard let self else { return false }
            self.tap(0.5, false)
            return true
        }]
        loader.color = .lightGray
        canvas.addSubview(loader)
        loader.startAnimating()
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTap(_:)))
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        double.numberOfTapsRequired = 2
        double.delegate = self
        single.require(toFail: double)
        canvas.addGestureRecognizer(single)
        canvas.addGestureRecognizer(double)
        let url = book.url(index)
        decode = Task { [weak self] in
            let img = await PageImages.shared.image(url, pixels: 3600)
            guard !Task.isCancelled, let self else { return }
            self.loader.stopAnimating()
            self.art.image = img.map(leaf.part.crop) ?? UIImage(systemName: "photo.badge.exclamationmark")
        }
    }
    deinit { decode?.cancel() }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = canvas.bounds.size
        guard size != bounds, bounds.width > 0, bounds.height > 0 else { return }
        size = bounds
        canvas.setZoomScale(1, animated: false)
        let ratio = book.pages[index].ratio
        let width = min(bounds.width, bounds.height * ratio)
        art.frame = CGRect(x: 0, y: 0, width: width, height: width / ratio)
        canvas.contentSize = art.frame.size
        centerArt()
        loader.center = CGPoint(x: art.bounds.midX, y: art.bounds.midY)
    }
    private func centerArt() {
        let paddingX = max(0, (canvas.bounds.width - art.frame.width) / 2)
        let paddingY = max(0, (canvas.bounds.height - art.frame.height) / 2)
        canvas.contentInset = UIEdgeInsets(top: paddingY, left: paddingX, bottom: paddingY, right: paddingX)
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { art }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerArt()
        canvas.panGestureRecognizer.isEnabled = canvas.zoomScale > 1.01
        art.accessibilityValue = canvas.zoomScale > 1.01 ? "已放大" : nil
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let fraction = (touch.location(in: canvas).x - canvas.bounds.minX) / max(1, canvas.bounds.width)
        return canvas.zoomScale > 1.01 || (0.28...0.72).contains(fraction)
    }
    @objc private func singleTap(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: canvas).x - canvas.bounds.minX
        tap(x / max(1, canvas.bounds.width), canvas.zoomScale > 1.01)
    }
    @objc private func doubleTap(_ gesture: UITapGestureRecognizer) {
        let animate = !UIAccessibility.isReduceMotionEnabled
        if canvas.zoomScale > 1.01 { canvas.setZoomScale(1, animated: animate); return }
        let point = gesture.location(in: art)
        let scale = min(4, max(2, canvas.bounds.height / max(1, art.bounds.height)))
        let width = canvas.bounds.width / scale, height = canvas.bounds.height / scale
        canvas.zoom(to: CGRect(x: point.x-width/2, y: point.y-height/2, width: width, height: height), animated: animate)
    }
}

struct PageTurner: UIViewControllerRepresentable {
    let book: ComicLayout
    @Binding var page: Int
    let rtl: Bool
    let toggleControls: () -> Void

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var owner: PageTurner
        weak var pager: UIPageViewController?
        var moving = false
        var desired: Int
        init(_ owner: PageTurner) { self.owner = owner; desired = owner.page }
        fileprivate func make(_ i: Int) -> UIViewController? {
            guard owner.book.pages.indices.contains(i) else { return nil }
            return ComicPage(i, owner.book) { [weak self] fraction, zoomed in
                guard let self else { return }
                if zoomed || (0.28...0.72).contains(fraction) { owner.toggleControls(); return }
                let next = desired + ((fraction > 0.5) != owner.rtl ? 1 : -1)
                if owner.book.pages.indices.contains(next) {
                    desired = next
                    owner.page = next
                    synchronize()
                }
            }
        }
        func pageViewController(_ p: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
            guard let current = vc as? ComicPage else { return nil }
            return make(current.index + (owner.rtl ? 1 : -1))
        }
        func pageViewController(_ p: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
            guard let current = vc as? ComicPage else { return nil }
            return make(current.index + (owner.rtl ? -1 : 1))
        }
        func pageViewController(_ p: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) { moving = true }
        func pageViewController(_ p: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            moving = false
            if completed, let current = p.viewControllers?.first as? ComicPage {
                desired = current.index
                owner.page = current.index
                prefetch(around: current.index)
            }
            synchronize()
        }
        func prefetch(around index: Int) {
            for i in [index - 1, index + 1] where owner.book.pages.indices.contains(i) {
                let url = owner.book.url(i)
                Task(priority: .utility) { _ = await PageImages.shared.image(url, pixels: 3600) }
            }
        }
        func synchronize() {
            guard !moving, let pager, let current = pager.viewControllers?.first as? ComicPage,
                  current.index != desired, let next = make(desired) else { return }
            let forward = (desired > current.index) != owner.rtl
            let animate = abs(desired-current.index) == 1 && !UIAccessibility.isReduceMotionEnabled
            moving = true
            prefetch(around: desired)
            pager.setViewControllers([next], direction: forward ? .forward : .reverse, animated: animate) { [weak self] _ in
                self?.moving = false
                self?.synchronize()
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIPageViewController {
        let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        let model = context.coordinator
        pager.view.backgroundColor = .black
        // UIKit's paging scroll view otherwise draws its own edge shading.
        for case let scrollView as UIScrollView in pager.view.subviews {
            scrollView.hideComicEdgeEffects()
        }
        pager.dataSource = model
        pager.delegate = model
        model.pager = pager
        if let first = model.make(page) { pager.setViewControllers([first], direction: .forward, animated: false) }
        model.prefetch(around: page)
        return pager
    }
    func updateUIViewController(_ pager: UIPageViewController, context: Context) {
        let model = context.coordinator
        model.owner = self
        model.desired = page
        model.synchronize()
    }
}
