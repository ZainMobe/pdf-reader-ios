import UIKit
import PDFKit

final class PageCurlController: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    private(set) var isActive = false
    var onTurn: (() -> Void)?

    private weak var pdfView: PDFView?
    private var pageController: UIPageViewController?
    private weak var pan: UIGestureRecognizer?
    private var isSpread = false
    private var isBlocked = false
    private var isTransitioning = false
    private var lastSize: CGSize = .zero
    private var observers: [NSObjectProtocol] = []

    func attach(to view: PDFView) {
        pdfView = view
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncCurrent() }
        })
        observers.append(center.addObserver(forName: .PDFViewScaleChanged, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePanEnabled() }
        })
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func configure(enabled: Bool, spread: Bool, blocked: Bool) {
        isBlocked = blocked
        if !enabled {
            tearDown()
        } else if pageController == nil || spread != isSpread {
            build(spread: spread)
        }
        updatePanEnabled()
    }

    func sizeChanged() {
        guard let view = pdfView, view.bounds.size != lastSize else { return }
        lastSize = view.bounds.size
        DispatchQueue.main.async { [weak self] in self?.syncCurrent() }
    }

    private func build(spread: Bool) {
        tearDown()
        guard let view = pdfView else { return }
        let spine: UIPageViewController.SpineLocation = spread ? .mid : .min
        let controller = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
            options: [.spineLocation: NSNumber(value: spine.rawValue)]
        )
        controller.isDoubleSided = spread
        controller.dataSource = self
        controller.delegate = self
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.isUserInteractionEnabled = false
        controller.view.backgroundColor = .clear
        controller.view.alpha = 0
        let parent = parentViewController(of: view)
        parent?.addChild(controller)
        view.addSubview(controller.view)
        controller.didMove(toParent: parent)
        for recognizer in controller.gestureRecognizers where recognizer is UIPanGestureRecognizer {
            view.addGestureRecognizer(recognizer)
            pan = recognizer
        }
        pageController = controller
        isSpread = spread
        isActive = true
        lastSize = view.bounds.size
        syncCurrent()
    }

    private func tearDown() {
        guard let controller = pageController else { return }
        if let pan { pdfView?.removeGestureRecognizer(pan) }
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
        pageController = nil
        isActive = false
        isTransitioning = false
    }

    private func updatePanEnabled() {
        guard let pan, let view = pdfView else { return }
        let fits = (view.documentView?.frame.width ?? 0) <= view.bounds.width + 2
        pan.isEnabled = isActive && !isBlocked && fits
    }

    private func syncCurrent() {
        guard let controller = pageController, !isTransitioning,
              let view = pdfView, let document = view.document,
              let page = view.currentPage, view.bounds.width > 1 else { return }
        let index = document.index(for: page)
        let pages: [UIViewController]
        if isSpread {
            let left = (index / 2) * 2
            pages = [makePage(left), makePage(left + 1)]
        } else {
            pages = [makePage(index)]
        }
        controller.setViewControllers(pages, direction: .forward, animated: false)
        updatePanEnabled()
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let index = (viewController as? CurlPage)?.index, index > 0 else { return nil }
        return makePage(index - 1)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let index = (viewController as? CurlPage)?.index, index + 1 < slotCount else { return nil }
        return makePage(index + 1)
    }

    private var slotCount: Int {
        let count = pdfView?.document?.pageCount ?? 0
        return isSpread ? count + count % 2 : count
    }

    func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        isTransitioning = true
        pageViewController.view.alpha = 1
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        isTransitioning = false
        if completed,
           let view = pdfView, let document = view.document,
           let first = pageViewController.viewControllers?.first as? CurlPage,
           let page = document.page(at: min(first.index, document.pageCount - 1)) {
            view.go(to: page)
            onTurn?()
        }
        DispatchQueue.main.async { [weak self] in
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                pageViewController.view.alpha = 0
            } completion: { _ in
                self?.syncCurrent()
            }
        }
    }

    private func makePage(_ index: Int) -> UIViewController {
        CurlPage(index: index, image: render(index))
    }

    private func render(_ index: Int) -> UIImage? {
        guard let view = pdfView, let document = view.document,
              let current = view.currentPage else { return nil }
        let bounds = view.bounds
        let slotSize = CGSize(width: isSpread ? bounds.width / 2 : bounds.width, height: bounds.height)
        guard slotSize.width > 1, slotSize.height > 1 else { return nil }
        let isRightSlot = isSpread && index % 2 == 1
        let reference = view.convert(current.bounds(for: view.displayBox), from: current)
        let spineGap: CGFloat
        if !isSpread {
            spineGap = 0
        } else if reference.midX < bounds.midX {
            spineGap = max(0, bounds.midX - reference.maxX)
        } else {
            spineGap = max(0, reference.minX - bounds.midX)
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = view.traitCollection.displayScale
        format.opaque = true
        let background = view.backgroundColor ?? .systemBackground
        return UIGraphicsImageRenderer(size: slotSize, format: format).image { context in
            background.setFill()
            context.fill(CGRect(origin: .zero, size: slotSize))
            guard index < document.pageCount, let page = document.page(at: index) else { return }
            var size = page.bounds(for: view.displayBox).size
            if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
            size = CGSize(width: size.width * view.scaleFactor, height: size.height * view.scaleFactor)
            let x: CGFloat
            if isSpread {
                x = isRightSlot ? spineGap : slotSize.width - spineGap - size.width
            } else {
                x = reference.midX - size.width / 2
            }
            let rect = CGRect(x: x, y: reference.midY - size.height / 2, width: size.width, height: size.height)
            let pixels = CGSize(width: size.width * format.scale, height: size.height * format.scale)
            let image = page.thumbnail(of: pixels, for: view.displayBox)
            let cg = context.cgContext
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 6, color: UIColor.black.withAlphaComponent(0.18).cgColor)
            UIColor.white.setFill()
            cg.fill(rect)
            cg.restoreGState()
            image.draw(in: rect)
        }
    }

    private func parentViewController(of view: UIView) -> UIViewController? {
        sequence(first: view as UIResponder, next: \.next)
            .lazy
            .compactMap { $0 as? UIViewController }
            .first
    }
}

private final class CurlPage: UIViewController {
    let index: Int
    private let image: UIImage?

    init(index: Int, image: UIImage?) {
        self.index = index
        self.image = image
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleToFill
        imageView.backgroundColor = .clear
        view = imageView
    }
}
