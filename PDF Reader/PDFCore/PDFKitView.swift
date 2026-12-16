import SwiftUI
import PDFKit

/// SwiftUI wrapper for PDFKit's `PDFView`.
///
/// Owns the imperative bridge between SwiftUI state (page mode, direction)
/// and PDFKit's view. Optionally attaches the underlying `PDFView` to a
/// `ReaderController` so other UI (toolbar actions) can mutate it.
///
/// Single-page mode wraps the view in a `UIPageViewController` (via
/// `usePageViewController`) so swiping moves between pages — otherwise
/// `.singlePage` mode looks frozen because it shows one page with no
/// navigation gesture.
struct PDFKitView: UIViewRepresentable {
    let url: URL
    let documentID: UUID
    @Binding var displayMode: PDFDisplayMode
    @Binding var displayDirection: PDFDisplayDirection
    var controller: ReaderController? = nil
    /// Passed explicitly (rather than read off the controller) so SwiftUI
    /// re-runs `updateUIView` when area-redaction mode toggles.
    var isRedactingArea: Bool = false
    var theme: ReaderTheme = .light
    /// One page or one two-page spread at a time, turned by a horizontal swipe.
    var isPagedReading: Bool = false
    /// Single tap on the page (not on an annotation or link) during paged reading.
    var onPageTap: (() -> Void)? = nil
    /// Called on Apple Pencil double-tap or squeeze (Pencil Pro).
    var onPencilAction: (() -> Void)? = nil
    /// Called when the user taps a sticky note or a text box they added.
    var onAnnotationTapped: ((PDFAnnotation) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(onPencilAction: onPencilAction) }

    func makeUIView(context: Context) -> PDFView {
        let view = ReaderPDFView()
        view.autoScales = true
        view.backgroundColor = theme.viewBackground
        ThemedPDFPage.theme = theme
        let document = themedDocument(at: url)
        view.document = document
        context.coordinator.loadedURL = document == nil ? nil : url
        let pencil = UIPencilInteraction()
        pencil.delegate = context.coordinator
        view.addInteraction(pencil)
        view.displayMode = displayMode
        view.displayDirection = displayDirection
        applyPageViewController(to: view)
        context.coordinator.controller = controller
        context.coordinator.onAnnotationTapped = onAnnotationTapped
        context.coordinator.install(on: view)
        context.coordinator.pageTurner.isEnabled = isPagedReading
        context.coordinator.pageTurner.onTap = onPageTap
        view.onSizeChange = { [weak coordinator = context.coordinator] in coordinator?.curl.sizeChanged() }
        configureCurl(context.coordinator)
        controller?.attach(pdfView: view, documentURL: url, documentID: documentID)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.onPencilAction = onPencilAction
        context.coordinator.onAnnotationTapped = onAnnotationTapped
        context.coordinator.controller = controller
        context.coordinator.pageTurner.isEnabled = isPagedReading
        context.coordinator.pageTurner.onTap = onPageTap
        // Compare against the URL we loaded, not `document.documentURL`:
        // PDFKit hands that back in its own form (resolved symlinks), and a
        // mismatch there reloaded the document on every SwiftUI update.
        // A view with no document at all (the first load failed because the
        // file was still being written) retries here.
        if context.coordinator.loadedURL != url || view.document == nil {
            if let document = themedDocument(at: url) {
                view.document = document
                context.coordinator.loadedURL = url
            }
        }
        if ThemedPDFPage.theme != theme || view.backgroundColor != theme.viewBackground {
            view.applyReaderTheme(theme)
        }
        let modeChanged = view.displayMode != displayMode
        let directionChanged = view.displayDirection != displayDirection
        let pagingChanged = context.coordinator.appliedPagedReading != isPagedReading
        context.coordinator.appliedPagedReading = isPagedReading
        if modeChanged || directionChanged || pagingChanged {
            let page = view.currentPage
            let changes = {
                if modeChanged {
                    view.displayMode = displayMode
                }
                if directionChanged {
                    view.displayDirection = displayDirection
                }
                applyPageViewController(to: view)
                if let page { view.go(to: page) }
            }
            if view.window != nil, !UIAccessibility.isReduceMotionEnabled {
                UIView.transition(with: view, duration: 0.28, options: [.transitionCrossDissolve, .allowUserInteraction], animations: changes)
            } else {
                changes()
            }
        }
        controller?.attach(pdfView: view, documentURL: url, documentID: documentID)
        syncRedactionOverlay(on: view)
        configureCurl(context.coordinator)
    }

    private func configureCurl(_ coordinator: Coordinator) {
        let curlEnabled = isPagedReading && !UIAccessibility.isReduceMotionEnabled
            && (displayMode == .singlePage || displayMode == .twoUp)
        coordinator.curl.configure(enabled: curlEnabled, spread: displayMode == .twoUp, blocked: isRedactingArea)
        coordinator.pageTurner.isCurlActive = coordinator.curl.isActive
    }

    /// Returns nil for a file that can't be read or has no pages yet, so the
    /// caller keeps whatever it is already showing.
    private func themedDocument(at url: URL) -> PDFDocument? {
        guard let document = PDFDocument.opened(at: url) else { return nil }
        guard document.isLocked || document.pageCount > 0 else { return nil }
        document.delegate = ThemedDocumentDelegate.shared
        return document
    }

    final class Coordinator: NSObject, UIPencilInteractionDelegate, UIGestureRecognizerDelegate {
        var onPencilAction: (() -> Void)?
        var onAnnotationTapped: ((PDFAnnotation) -> Void)?
        weak var controller: ReaderController?
        weak var pdfView: PDFView?
        /// The URL whose document is currently in the view.
        var loadedURL: URL?

        /// Annotation under the finger when the touch began. Hit-testing is
        /// done at touch-down: by the time a pan is recognised the finger has
        /// already moved off a small note icon.
        private var touchedAnnotation: PDFAnnotation?
        private var dragged: PDFAnnotation?
        private var dragStartBounds: CGRect = .zero

        let pageTurner = PageTurner()
        let curl = PageCurlController()
        var appliedPagedReading = false

        init(onPencilAction: (() -> Void)?) { self.onPencilAction = onPencilAction }

        // MARK: Pencil

        func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
            // Respect the system preference: only act when the user chose an
            // action for double-tap (any value other than "off").
            guard UIPencilInteraction.preferredTapAction != .ignore else { return }
            onPencilAction?()
        }

        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
            guard squeeze.phase == .ended, UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
            onPencilAction?()
        }

        // MARK: Text boxes and sticky notes

        /// Adds tap-to-open and drag-to-move for the annotations the user
        /// creates in the Reader.
        ///
        /// PDFKit on iOS has no built-in way to open a note's popup or move a
        /// free-text box, and its own text-selection gesture swallowed every
        /// drag that started on one. Both recognisers here only accept touches
        /// that begin on such an annotation, so scrolling, zooming, link taps
        /// and text selection everywhere else behave exactly as before.
        func install(on view: PDFView) {
            pdfView = view

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.delegate = self
            tap.cancelsTouchesInView = false
            view.addGestureRecognizer(tap)

            let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
            drag.delegate = self
            drag.maximumNumberOfTouches = 1
            view.addGestureRecognizer(drag)

            pageTurner.install(on: view) { [weak self] in
                self?.controller?.isRedactingArea == true
            }
            curl.attach(to: view)
            curl.onTurn = { Haptics.selection() }
        }

        private func editableAnnotation(at location: CGPoint, in view: PDFView) -> PDFAnnotation? {
            guard let page = view.page(for: location, nearest: false) else { return nil }
            let point = view.convert(location, to: page)
            // A small icon is hard to hit when the page is zoomed out, so the
            // target grows to keep roughly a fingertip of slack on screen.
            let slop = 12 / max(view.scaleFactor, 0.1)
            for annotation in page.annotations.reversed() where ReaderController.isUserEditable(annotation) {
                if annotation.bounds.insetBy(dx: -slop, dy: -slop).contains(point) {
                    return annotation
                }
            }
            return nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = pdfView, controller?.isRedactingArea != true else { return false }
            let hit = editableAnnotation(at: touch.location(in: view), in: view)
            if gestureRecognizer is UIPanGestureRecognizer { touchedAnnotation = hit }
            return hit != nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // The tap can coexist with PDFKit's own taps; the drag must own
            // its touch so the page doesn't scroll underneath the box.
            gestureRecognizer is UITapGestureRecognizer
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // PDFKit's scrolling and text selection wait for the drag. It only
            // ever receives touches that start on a text box or note.
            gestureRecognizer is UIPanGestureRecognizer
        }

        @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let view = pdfView else { return }
            guard let annotation = editableAnnotation(at: gesture.location(in: view), in: view) else { return }
            onAnnotationTapped?(annotation)
        }

        @objc private func handleDrag(_ gesture: UIPanGestureRecognizer) {
            guard let view = pdfView else { return }
            switch gesture.state {
            case .began:
                guard let annotation = touchedAnnotation, annotation.page != nil else { return }
                dragged = annotation
                dragStartBounds = annotation.bounds
                view.clearSelection()
                Haptics.selection()
            case .changed:
                guard let annotation = dragged, let page = annotation.page else { return }
                let location = gesture.location(in: view)
                let translation = gesture.translation(in: view)
                // Work in page space so the box tracks the finger at any zoom
                // level and on rotated pages.
                let start = view.convert(
                    CGPoint(x: location.x - translation.x, y: location.y - translation.y),
                    to: page
                )
                let now = view.convert(location, to: page)
                var bounds = dragStartBounds.offsetBy(dx: now.x - start.x, dy: now.y - start.y)
                // Keep the whole box on its page.
                let limits = page.bounds(for: view.displayBox)
                bounds.origin.x = min(max(bounds.origin.x, limits.minX), max(limits.minX, limits.maxX - bounds.width))
                bounds.origin.y = min(max(bounds.origin.y, limits.minY), max(limits.minY, limits.maxY - bounds.height))
                // Removing and re-adding is what makes PDFView redraw the
                // annotation at its new position straight away.
                page.removeAnnotation(annotation)
                annotation.bounds = bounds
                page.addAnnotation(annotation)
            case .ended, .cancelled, .failed:
                if let annotation = dragged, annotation.bounds != dragStartBounds {
                    controller?.annotationDidMove(annotation)
                }
                dragged = nil
                touchedAnnotation = nil
            default:
                break
            }
        }
    }

    /// Adds or removes the drag-to-redact overlay to match the controller.
    private func syncRedactionOverlay(on view: PDFView) {
        let existing = view.subviews.compactMap { $0 as? RedactionDragOverlay }.first
        let wanted = isRedactingArea
        if wanted, existing == nil, let controller {
            let overlay = RedactionDragOverlay(frame: view.bounds)
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.onRectangle = { rect in controller.redactArea(inViewRect: rect) }
            view.addSubview(overlay)
        } else if !wanted, let existing {
            existing.removeFromSuperview()
        }
    }

    /// Enables `usePageViewController` only for `.singlePage` chosen by the
    /// user; paged reading on large screens turns pages with `PageTurner`.
    private func applyPageViewController(to view: PDFView) {
        let shouldUsePVC = displayMode == .singlePage && !isPagedReading
        view.usePageViewController(shouldUsePVC, withViewOptions: nil)
    }
}

/// `PDFView` that re-fits its pages the first time it is given a real size.
///
/// PDFView works out its auto-scale when the document is assigned. SwiftUI
/// creates the view with a zero frame, and when the Reader is pushed while
/// its tab is still off screen that zero frame can outlive the assignment:
/// the fit is then computed against an empty rect and the view shows its
/// background with no pages. Re-applying auto-scale once the bounds are real
/// makes the pages appear regardless of when the document arrived.
final class ReaderPDFView: PDFView {
    var onSizeChange: (() -> Void)?
    private var lastLaidOutSize: CGSize = .zero
    private var refitAttempts = 0
    private var wasFittedAtLastLayout = true

    override func layoutSubviews() {
        let previousSize = lastLaidOutSize
        let wasFitted = wasFittedAtLastLayout
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        defer {
            let fit = scaleFactorForSizeToFit
            wasFittedAtLastLayout = autoScales || (fit > 0 && abs(scaleFactor - fit) <= fit * 0.02)
        }
        let hadNoSize = lastLaidOutSize.width <= 1 || lastLaidOutSize.height <= 1
        lastLaidOutSize = size
        if size != previousSize { onSizeChange?() }
        if document != nil, !hadNoSize, wasFitted, !autoScales, abs(size.width - previousSize.width) > 1 {
            autoScales = true
            layoutDocumentView()
            return
        }
        let scaleIsBroken = !scaleFactor.isFinite || scaleFactor <= 0
        guard document != nil, hadNoSize || (scaleIsBroken && refitAttempts < 3) else { return }
        if scaleIsBroken { refitAttempts += 1 }
        autoScales = true
        layoutDocumentView()
    }
}

/// Transparent view laid over the `PDFView` while area redaction is active.
/// Drag draws a red-outlined rectangle; on release the rect is handed to
/// the controller in `PDFView` coordinates. Taps and pinches still reach
/// the PDF because only pan gestures are consumed.
final class RedactionDragOverlay: UIView {
    var onRectangle: ((CGRect) -> Void)?

    private var start: CGPoint?
    private let shape = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        shape.fillColor = UIColor.black.withAlphaComponent(0.35).cgColor
        shape.strokeColor = UIColor.systemRed.cgColor
        shape.lineWidth = 1.5
        shape.lineDashPattern = [6, 4]
        layer.addSublayer(shape)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        accessibilityLabel = "Drag to mark an area for redaction"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Single-finger pans are ours; everything else falls through so the
        // user can still pinch-zoom and two-finger scroll while marking.
        guard let touches = event?.allTouches, touches.count > 1 else { return super.hitTest(point, with: event) }
        return nil
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began:
            start = point
            shape.path = nil
        case .changed:
            guard let start else { return }
            shape.path = UIBezierPath(rect: rect(from: start, to: point)).cgPath
        case .ended:
            guard let start else { return }
            let r = rect(from: start, to: point)
            shape.path = nil
            self.start = nil
            if r.width > 4, r.height > 4 { onRectangle?(r) }
        default:
            shape.path = nil
            start = nil
        }
    }

    private func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

final class PageTurner: NSObject, UIGestureRecognizerDelegate {
    var isEnabled = false
    var isCurlActive = false
    var onTap: (() -> Void)?
    private weak var view: PDFView?
    private var isBlocked: () -> Bool = { false }

    func install(on view: PDFView, isBlocked: @escaping () -> Bool) {
        self.view = view
        self.isBlocked = isBlocked
        view.clipsToBounds = true
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            swipe.direction = direction
            swipe.delegate = self
            view.addGestureRecognizer(swipe)
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let view else { return }
        let location = gesture.location(in: view)
        if let page = view.page(for: location, nearest: false),
           page.annotation(at: view.convert(location, to: page)) != nil {
            return
        }
        let hadSelection = view.currentSelection != nil
        let scale = view.scaleFactor
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak view] in
            guard let self, let view, !hadSelection, abs(view.scaleFactor - scale) < 0.001 else { return }
            self.onTap?()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard isEnabled, !isBlocked(), let view else { return false }
        if gestureRecognizer is UITapGestureRecognizer { return true }
        if isCurlActive { return false }
        guard let content = view.documentView else { return true }
        return content.frame.width <= view.bounds.width + 2
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    @objc private func handleSwipe(_ gesture: UISwipeGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let isRightToLeft = view?.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let forward = (gesture.direction == .left) != isRightToLeft
        turn(forward: forward)
    }

    func turn(forward: Bool) {
        guard let view, let document = view.document, let page = view.currentPage else { return }
        let step = view.displayMode == .twoUp ? 2 : 1
        let index = document.index(for: page)
        let base = step == 2 ? (index / 2) * 2 : index
        let target = forward ? base + step : base - step
        guard target >= 0, target < document.pageCount, let destination = document.page(at: target) else {
            Haptics.warning()
            return
        }
        let transition = CATransition()
        if UIAccessibility.isReduceMotionEnabled {
            transition.type = .fade
            transition.duration = 0.2
        } else {
            transition.type = .push
            let leftward = forward != (view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
            transition.subtype = leftward ? .fromRight : .fromLeft
            transition.duration = 0.32
        }
        transition.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
        view.layer.add(transition, forKey: "pageTurn")
        view.go(to: destination)
        Haptics.selection()
    }
}
