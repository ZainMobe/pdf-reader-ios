import Foundation
import PDFKit
import UIKit

/// Imperative bridge between the SwiftUI Reader chrome and the underlying
/// `PDFView`. Lets the toolbar add highlights, sticky notes, ink, free text,
/// redactions, and signatures without the view having to know about PDFKit
/// directly.
///
/// Saves are debounced — annotation changes accumulate for a second before
/// the document is written back to disk on a serial background queue. All
/// writes go through `NSFileCoordinator`, and the controller registers an
/// `NSFilePresenter` so concurrent edits in other windows refresh this view.
@MainActor
@Observable
final class ReaderController {
    private(set) weak var pdfView: PDFView?
    private(set) var documentURL: URL?
    private(set) var documentID: UUID?
    private var saveTask: Task<Void, Never>?
    private var presenter: PDFFilePresenter?

    private struct EditStep {
        let undo: () -> Void
        let redo: () -> Void
    }

    private struct TextBoxState {
        let contents: String?
        let font: UIFont?
        let fontColor: UIColor?
        let bounds: CGRect
    }

    /// History of annotation edits. Each user action (highlight, sticky note,
    /// ink, text, redaction, signature, move, edit, delete) appends one entry.
    /// Cleared when the document is reloaded from disk because the in-memory
    /// annotation references no longer match the new PDFDocument.
    private var undoStack: [EditStep] = []
    private var redoStack: [EditStep] = []

    /// True when there's at least one annotation edit that can be reverted.
    /// Drives the visibility of the Reader's floating undo button.
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    private(set) var protection: PDFProtection = .unprotected
    private var activeDocument: PDFDocument?
    private var needsProtectionPersist = false

    /// Page to restore when the view first attaches (reading position).
    /// A router `pageToOpen` (citation, widget link) takes precedence.
    var initialPageIndex: Int?

    /// Fires with the new page index whenever the visible page changes.
    var onPageChanged: ((Int) -> Void)?
    private var pageObserver: NSObjectProtocol?

    /// Last page the user was on in this session. Restored when the host
    /// rebuilds the `PDFView` (password unlock, form fill, page edits).
    private var lastKnownPageIndex: Int?

    /// Fires after a successful write so the host can refresh derived data
    /// (Library thumbnail, file size).
    var onSaved: (() -> Void)?

    /// Set when a write fails so the host can tell the user instead of
    /// silently losing edits on exit.
    var saveError: String?

    /// True once an annotation edit exists that hasn't been written to disk.
    /// Without it, every `flushSave` (scene inactive, view disappear) would
    /// rewrite the entire PDF even when nothing changed.
    private var isDirty = false

    /// Modification date of the file as this controller last loaded or wrote
    /// it. Lets `reloadFromExternalChange` tell a real content change from
    /// the metadata-only notifications iCloud sends while a file uploads.
    private var lastKnownModification: Date?

    private let saveQueue = DispatchQueue(label: "ReaderController.save", qos: .userInitiated)
    private var saveSequence = 0
    private var lastFinishedSave = 0
    private var afterNextSave: [() -> Void] = []

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }

    func attach(pdfView: PDFView, documentURL: URL, documentID: UUID) {
        let isNewView = self.pdfView !== pdfView
        let isSameDocument = self.documentURL == documentURL
        self.pdfView = pdfView
        self.documentID = documentID

        // Only navigate once the document is actually readable. A locked
        // PDF (password still pending) must not consume the saved reading
        // position, or the unlock reload lands on page 1.
        let isReadable = pdfView.document != nil && pdfView.document?.isLocked == false

        if isNewView, isSameDocument {
            // The host rebuilt the view: the undo stack references pages of
            // the old PDFDocument and would dangle.
            clearHistory()
        }

        // A citation or banner asked for a specific page of this document.
        let router = IncomingFileRouter.shared
        if let page = router.pageToOpen, router.documentToOpen == nil, isReadable {
            router.pageToOpen = nil
            initialPageIndex = nil
            DispatchQueue.main.async { [weak self] in
                _ = self?.goToPage(page)
            }
        } else if let page = initialPageIndex, isReadable {
            initialPageIndex = nil
            if page > 0 {
                DispatchQueue.main.async { [weak self] in
                    _ = self?.goToPage(page)
                }
            }
        } else if isNewView, isSameDocument, isReadable, let page = lastKnownPageIndex, page > 0 {
            DispatchQueue.main.async { [weak self] in
                _ = self?.goToPage(page)
            }
        }

        // The observer is bound to a specific PDFView instance, so it has to
        // be re-registered whenever the host hands us a new one.
        if isNewView || pageObserver == nil {
            if let pageObserver {
                NotificationCenter.default.removeObserver(pageObserver)
            }
            pageObserver = NotificationCenter.default.addObserver(
                forName: .PDFViewPageChanged, object: pdfView, queue: .main
            ) { [weak self] _ in
                guard let controller = self else { return }
                Task { @MainActor in
                    guard let index = controller.currentPageIndex else { return }
                    controller.lastKnownPageIndex = index
                    controller.onPageChanged?(index)
                }
            }
        }
        if !isSameDocument {
            disconnect()
            self.documentURL = documentURL
            lastKnownModification = Self.modificationDate(of: documentURL)
            let presenter = PDFFilePresenter(url: documentURL) { [weak self] in
                let owner = self
                Task { @MainActor in
                    owner?.reloadFromExternalChange()
                }
            }
            self.presenter = presenter
            NSFileCoordinator.addFilePresenter(presenter)
            refreshPendingRedactionCount()
        }
        if let document = pdfView.document, !document.isLocked, document !== activeDocument {
            captureProtection(of: document, url: documentURL)
        }
    }

    private func captureProtection(of document: PDFDocument, url: URL) {
        activeDocument = document
        protection = PDFProtection(document: document, url: url).resolvedForWriting()
        needsProtectionPersist = protection.isEncrypted
    }

    private func persistProtectionIfNeeded(for url: URL) {
        guard needsProtectionPersist else { return }
        needsProtectionPersist = false
        PDFProtection(
            isEncrypted: protection.isEncrypted,
            userPassword: nil,
            ownerPassword: protection.ownerPassword,
            permissions: protection.permissions,
            hasOwnerRights: protection.hasOwnerRights
        ).persist(for: url)
    }

    /// Releases the registered file presenter. Call from `onDisappear`.
    func disconnect() {
        if let presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
        }
        presenter = nil
        if let pageObserver {
            NotificationCenter.default.removeObserver(pageObserver)
        }
        pageObserver = nil
    }

    /// Page index of the currently displayed page, or `nil` if nothing's loaded.
    var currentPageIndex: Int? {
        guard
            let pdfView,
            let page = pdfView.currentPage,
            let pdf = pdfView.document
        else { return nil }
        let index = pdf.index(for: page)
        return index >= 0 ? index : nil
    }

    /// Whether the user currently has text selected. Drives enable state for
    /// selection-based actions like highlight and redact.
    var hasTextSelection: Bool {
        guard let selection = pdfView?.currentSelection else { return false }
        return !selection.selectionsByLine().isEmpty
    }

    var pageCount: Int { pdfView?.document?.pageCount ?? 0 }

    /// Navigates the underlying view to the page at the given index.
    @discardableResult
    func goToPage(_ index: Int) -> Bool {
        guard
            let pdfView,
            index >= 0,
            index < pageCount,
            let page = pdfView.document?.page(at: index)
        else { return false }
        pdfView.go(to: page)
        return true
    }

    /// Navigates to a point on a page, both given in PDF page space.
    ///
    /// Sheets (search, outline, notes) open their own `PDFDocument` to do
    /// their work, so the `PDFPage`/`PDFSelection` objects they produce
    /// belong to a different document instance than the one on screen.
    /// `PDFView.go(to:)` silently ignores foreign pages, so navigation is
    /// expressed as index + geometry and resolved against our document.
    func go(toPageIndex index: Int, point: CGPoint? = nil) {
        guard
            let pdfView,
            let page = pdfView.document?.page(at: index)
        else { return }
        if let point {
            pdfView.go(to: PDFDestination(page: page, at: point))
        } else {
            pdfView.go(to: page)
        }
    }

    /// Scrolls to a rectangle on a page (page space) and highlights the
    /// text inside it. Used for search results.
    func navigate(toPageIndex index: Int, bounds: CGRect) {
        guard
            let pdfView,
            let page = pdfView.document?.page(at: index)
        else { return }
        // PDFDestination's point lands at the top-left of the viewport, and
        // PDF space is bottom-up, so aim at the rect's top edge.
        pdfView.go(to: PDFDestination(page: page, at: CGPoint(x: bounds.minX, y: bounds.maxY)))
        if let selection = page.selection(for: bounds), !selection.selectionsByLine().isEmpty {
            pdfView.setCurrentSelection(selection, animate: true)
        }
    }

    /// Navigates to an annotation's location by page index + bounds.
    func navigate(toAnnotationAtPageIndex index: Int, bounds: CGRect) {
        go(toPageIndex: index, point: CGPoint(x: bounds.minX, y: bounds.maxY))
    }

    // MARK: - Markup (free)

    /// Adds a highlight over the current text selection using the user's
    /// configured `HighlightColor`, one annotation per visual line.
    @discardableResult
    func highlightSelection() -> Bool {
        markUpSelection(.highlight)
    }

    @discardableResult
    func markUpSelection(_ subtype: PDFAnnotationSubtype) -> Bool {
        guard
            protection.allows(.annotate),
            let pdfView,
            let selection = pdfView.currentSelection
        else {
            Haptics.warning()
            return false
        }
        Haptics.impact(.light)

        let colorChoice = HighlightColor(
            rawValue: UserDefaults.standard.string(forKey: AppSettings.highlightColor) ?? ""
        ) ?? .yellow
        let markupColor = subtype == .highlight ? colorChoice.uiColor.withAlphaComponent(0.4) : colorChoice.uiColor

        var added: [PDFAnnotation] = []
        for lineSelection in selection.selectionsByLine() {
            guard let page = lineSelection.pages.first else { continue }
            let bounds = lineSelection.bounds(for: page)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let annotation = PDFAnnotation(
                bounds: bounds,
                forType: subtype,
                withProperties: nil
            )
            annotation.color = markupColor
            annotation.contents = lineSelection.string
            annotation.quadrilateralPoints = [
                NSValue(cgPoint: CGPoint(x: 0, y: bounds.height)),
                NSValue(cgPoint: CGPoint(x: bounds.width, y: bounds.height)),
                NSValue(cgPoint: CGPoint(x: 0, y: 0)),
                NSValue(cgPoint: CGPoint(x: bounds.width, y: 0)),
            ]
            page.addAnnotation(annotation)
            added.append(annotation)
        }
        pdfView.clearSelection()
        recordAdded(added)
        scheduleSave()
        return !added.isEmpty
    }

    // MARK: - Editable annotations (text boxes and sticky notes)

    private static func subtype(of annotation: PDFAnnotation) -> String {
        (annotation.type ?? "").replacingOccurrences(of: "/", with: "")
    }

    static func isStickyNote(_ annotation: PDFAnnotation) -> Bool {
        subtype(of: annotation) == "Text"
    }

    static func isTextBox(_ annotation: PDFAnnotation) -> Bool {
        subtype(of: annotation) == "FreeText"
    }

    /// Annotations the user can tap to edit and drag to move.
    static func isUserEditable(_ annotation: PDFAnnotation) -> Bool {
        isStickyNote(annotation) || isTextBox(annotation)
    }

    static func isUserMarkup(_ annotation: PDFAnnotation) -> Bool {
        let markupTypes: Set<String> = [
            "Text", "FreeText", "Highlight", "Underline", "StrikeOut", "Squiggly",
            "Ink", "Stamp", "Square", "Circle", "Line",
        ]
        return markupTypes.contains(subtype(of: annotation))
    }

    static func markupTitle(for annotation: PDFAnnotation) -> String {
        if PDFRedactor.isMark(annotation) { return String(localized: "Delete Redaction Mark?") }
        switch subtype(of: annotation) {
        case "Highlight": return String(localized: "Delete Highlight?")
        case "Underline": return String(localized: "Delete Underline?")
        case "StrikeOut": return String(localized: "Delete Strikethrough?")
        case "Ink": return String(localized: "Delete Drawing?")
        case "Stamp": return String(localized: "Delete Stamp or Signature?")
        default: return String(localized: "Delete Annotation?")
        }
    }

    /// The page in the middle of the viewport and the point of it that is
    /// there, in page space. New annotations go where the user is looking:
    /// the centre of the *page* can be off screen when zoomed in.
    private func viewportAnchor() -> (page: PDFPage, point: CGPoint)? {
        guard let pdfView else { return nil }
        let centre = CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY)
        guard let page = pdfView.page(for: centre, nearest: true) ?? pdfView.currentPage else { return nil }
        let bounds = page.bounds(for: pdfView.displayBox)
        var point = pdfView.convert(centre, to: page)
        if !bounds.contains(point) {
            point = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        return (page, point)
    }

    /// PDFView caches rendered annotations; removing and re-adding is what
    /// makes a changed one redraw.
    private func redraw(_ annotation: PDFAnnotation) {
        guard let page = annotation.page else { return }
        page.removeAnnotation(annotation)
        page.addAnnotation(annotation)
    }

    /// Called by the page view when a drag has moved an annotation.
    func annotationDidMove(_ annotation: PDFAnnotation, from oldBounds: CGRect) {
        if let page = annotation.page {
            let newBounds = annotation.bounds
            record(EditStep(
                undo: {
                    page.removeAnnotation(annotation)
                    annotation.bounds = oldBounds
                    page.addAnnotation(annotation)
                },
                redo: {
                    page.removeAnnotation(annotation)
                    annotation.bounds = newBounds
                    page.addAnnotation(annotation)
                }
            ))
        }
        scheduleSave()
    }

    /// Deletes any annotation the user added (markup, note, text, ink, stamp).
    func removeAnnotation(_ annotation: PDFAnnotation) {
        guard protection.allows(.annotate), let page = annotation.page else { return }
        Haptics.impact(.light)
        page.removeAnnotation(annotation)
        record(EditStep(
            undo: { page.addAnnotation(annotation) },
            redo: { page.removeAnnotation(annotation) }
        ))
        refreshPDFView()
        refreshPendingRedactionCount()
        scheduleSave()
    }

    /// Drops a sticky-note icon in the outer margin, level with what the user
    /// is looking at. The icon used to land in the middle of the page, on top
    /// of the very text it was commenting on.
    func addStickyNote(text: String) {
        guard protection.allows(.annotate), let pdfView, let anchor = viewportAnchor() else { return }
        Haptics.impact(.light)

        let page = anchor.page
        let box = pdfView.displayBox
        let displaySize = page.displaySize(for: box)
        let anchorPoint = page.displayPoint(fromPage: anchor.point, box: box)
        let noteSize = CGSize(width: 22, height: 22)
        let inset: CGFloat = 6
        var origin = CGPoint(
            x: displaySize.width - noteSize.width - inset,
            y: min(max(anchorPoint.y - noteSize.height / 2, inset),
                   displaySize.height - noteSize.height - inset)
        )
        // Don't stack a new note exactly on an existing one.
        let existing = page.annotations
            .filter { Self.isStickyNote($0) }
            .map { page.displayRect(fromPage: $0.bounds, box: box) }
        var attempts = 0
        while attempts < 20,
              existing.contains(where: { $0.intersects(CGRect(origin: origin, size: noteSize)) }) {
            origin.y -= noteSize.height + 4
            if origin.y < inset {
                origin.y = displaySize.height - noteSize.height - inset
                origin.x -= noteSize.width + 4
            }
            attempts += 1
        }

        let annotation = PDFAnnotation(
            bounds: page.pageRect(fromDisplay: CGRect(origin: origin, size: noteSize), box: box),
            forType: .text,
            withProperties: nil
        )
        annotation.contents = text.isEmpty ? "Note" : text
        // Slightly see-through, so anything it does overlap stays readable.
        annotation.color = UIColor.systemYellow.withAlphaComponent(0.8)
        annotation.iconType = .note
        page.addAnnotation(annotation)
        recordAdded([annotation])
        scheduleSave()
    }

    /// Replaces the text of a sticky note.
    func updateStickyNote(_ annotation: PDFAnnotation, text: String) {
        guard protection.allows(.annotate) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldContents = annotation.contents
        let newContents = trimmed.isEmpty ? "Note" : trimmed
        guard oldContents != newContents else { return }
        annotation.contents = newContents
        redraw(annotation)
        record(EditStep(
            undo: { [weak self] in
                annotation.contents = oldContents
                self?.redraw(annotation)
            },
            redo: { [weak self] in
                annotation.contents = newContents
                self?.redraw(annotation)
            }
        ))
        scheduleSave()
    }

    private static func pageRect(fromNormalized rect: CGRect, on page: PDFPage) -> CGRect {
        let size = page.displaySize(for: .cropBox)
        let displayRect = CGRect(
            x: rect.minX * size.width,
            y: rect.minY * size.height,
            width: rect.width * size.width,
            height: rect.height * size.height
        )
        return page.pageRect(fromTopLeftDisplay: displayRect, box: .cropBox)
    }

    /// Stamps a rasterized ink drawing over the part of the page it was drawn on.
    @discardableResult
    func stampInk(_ image: UIImage, normalizedRect: CGRect, onPageAt pageIndex: Int) -> Bool {
        guard
            protection.allows(.annotate),
            let pdfView,
            let page = pdfView.document?.page(at: pageIndex)
        else { return false }
        let bounds = Self.pageRect(fromNormalized: normalizedRect, on: page)
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return false }
        let annotation = ImageStampAnnotation(image: image, bounds: bounds, pageRotation: page.normalizedRotation)
        page.addAnnotation(annotation)
        recordAdded([annotation])
        scheduleSave()
        return true
    }

    // MARK: - Edit (Pro)

    /// A font size that reads comfortably at the current zoom level. The old
    /// fixed 14 pt is page-space: on a phone, where a page is shown at about
    /// half size, it came out at roughly 7 pt on screen.
    var suggestedTextSize: CGFloat {
        let scale = pdfView.map { max($0.scaleFactor, 0.1) } ?? 1
        return min(max((17 / scale).rounded(), 10), 48)
    }

    /// Size of a text box that fits `content` at `fontSize`, no wider than
    /// `maxWidth`. A box that hugs its text is what makes the text appear
    /// where the box is placed; a wide box showed it at the box's left edge.
    private static func textBoxSize(for content: String, fontSize: CGFloat, maxWidth: CGFloat) -> CGSize {
        let font = UIFont.systemFont(ofSize: fontSize)
        let padding: CGFloat = 8
        let measured = (content as NSString).boundingRect(
            with: CGSize(width: max(maxWidth - padding * 2, fontSize * 2), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        return CGSize(
            width: min(max(ceil(measured.width) + padding * 2, fontSize * 2), maxWidth),
            height: max(ceil(measured.height) + padding * 2, font.lineHeight + padding)
        )
    }

    /// Adds a text box in the middle of what is on screen. It can then be
    /// dragged to reposition and tapped to edit, restyle or delete.
    @discardableResult
    func addText(_ content: String, fontSize: CGFloat? = nil, color: UIColor = .black) -> PDFAnnotation? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard protection.allows(.annotate), let pdfView, let anchor = viewportAnchor(), !trimmed.isEmpty else { return nil }

        let page = anchor.page
        let pageBounds = page.bounds(for: pdfView.displayBox)
        let size = fontSize ?? suggestedTextSize
        let boxSize = Self.textBoxSize(for: trimmed, fontSize: size, maxWidth: pageBounds.width * 0.9)
        let origin = CGPoint(
            x: min(max(anchor.point.x - boxSize.width / 2, pageBounds.minX), max(pageBounds.minX, pageBounds.maxX - boxSize.width)),
            y: min(max(anchor.point.y - boxSize.height / 2, pageBounds.minY), max(pageBounds.minY, pageBounds.maxY - boxSize.height))
        )
        let annotation = PDFAnnotation(
            bounds: CGRect(origin: origin, size: boxSize),
            forType: .freeText,
            withProperties: nil
        )
        annotation.contents = trimmed
        annotation.font = .systemFont(ofSize: size)
        // A fixed colour, not `.label`: that resolves to white in Dark Mode,
        // which is invisible on a white page.
        annotation.fontColor = color
        annotation.color = .clear
        annotation.alignment = .left
        page.addAnnotation(annotation)
        recordAdded([annotation])
        scheduleSave()
        return annotation
    }

    /// Applies new text and styling to an existing text box, resizing it to
    /// fit while keeping its top-left corner where it was.
    func updateText(_ annotation: PDFAnnotation, content: String, fontSize: CGFloat, color: UIColor) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            removeAnnotation(annotation)
            return
        }
        guard protection.allows(.annotate), let page = annotation.page else { return }
        let pageBounds = page.bounds(for: pdfView?.displayBox ?? .cropBox)
        let boxSize = Self.textBoxSize(for: trimmed, fontSize: fontSize, maxWidth: pageBounds.width * 0.9)
        let oldBounds = annotation.bounds
        var bounds = CGRect(
            x: oldBounds.minX,
            y: oldBounds.maxY - boxSize.height,
            width: boxSize.width,
            height: boxSize.height
        )
        bounds.origin.x = min(max(bounds.origin.x, pageBounds.minX), max(pageBounds.minX, pageBounds.maxX - bounds.width))
        bounds.origin.y = min(max(bounds.origin.y, pageBounds.minY), max(pageBounds.minY, pageBounds.maxY - bounds.height))

        let oldState = TextBoxState(
            contents: annotation.contents,
            font: annotation.font,
            fontColor: annotation.fontColor,
            bounds: oldBounds
        )
        let newState = TextBoxState(
            contents: trimmed,
            font: .systemFont(ofSize: fontSize),
            fontColor: color,
            bounds: bounds
        )
        Self.apply(newState, to: annotation, on: page)
        record(EditStep(
            undo: { Self.apply(oldState, to: annotation, on: page) },
            redo: { Self.apply(newState, to: annotation, on: page) }
        ))
        scheduleSave()
    }

    private static func apply(_ state: TextBoxState, to annotation: PDFAnnotation, on page: PDFPage) {
        page.removeAnnotation(annotation)
        annotation.contents = state.contents
        annotation.font = state.font
        annotation.fontColor = state.fontColor
        annotation.bounds = state.bounds
        page.addAnnotation(annotation)
    }

    // MARK: - Redaction (Pro)

    /// Number of pending (not yet applied) redaction marks in the document.
    /// Drives the "Apply Redactions (N)" menu item.
    private(set) var pendingRedactionCount = 0

    /// When true, `PDFKitView` shows a drag overlay that turns a rectangle
    /// into a redaction mark.
    var isRedactingArea = false

    func refreshPendingRedactionCount() {
        guard let document = pdfView?.document else { pendingRedactionCount = 0; return }
        pendingRedactionCount = PDFRedactor.pendingCount(in: document)
    }

    /// Marks the current text selection for redaction. Nothing is removed
    /// until `applyRedactions` runs; marks can be undone like other edits.
    func redactSelection() {
        guard protection.allows(.modifyContent), let pdfView, let selection = pdfView.currentSelection else { return }
        let added = PDFRedactor.mark(selection: selection)
        pdfView.clearSelection()
        guard !added.isEmpty else { return }
        Haptics.impact(.light)
        recordAdded(added)
        refreshPendingRedactionCount()
        scheduleSave()
    }

    /// Marks a rectangle given in `PDFView` coordinates (from the drag overlay).
    func redactArea(inViewRect rect: CGRect) {
        guard protection.allows(.modifyContent), let pdfView else { return }
        // Use the rect's centre to pick the page; clamp to that page's bounds
        // so a drag that leaves the page edge doesn't produce a giant mark.
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        guard let page = pdfView.page(for: centre, nearest: true) else { return }
        let pageRect = pdfView.convert(rect, to: page)
        let clamped = pageRect.intersection(page.bounds(for: pdfView.displayBox))
        guard clamped.width > 2, clamped.height > 2 else { return }
        let mark = PDFRedactor.mark(clamped, on: page)
        AppAnalytics.log(.redactionMarked, [.option: "area"])
        Haptics.impact(.light)
        recordAdded([mark])
        refreshPendingRedactionCount()
        scheduleSave()
    }

    /// Marks every occurrence of `text`. Returns (marks, pages).
    @discardableResult
    func redactOccurrences(of text: String) -> (marks: Int, pages: Int) {
        guard protection.allows(.modifyContent), let pdfView, let document = pdfView.document else { return (0, 0) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return (0, 0) }
        let result = PDFRedactor.markOccurrences(of: trimmed, in: document)
        guard !result.marks.isEmpty else { return (0, 0) }
        Haptics.impact(.light)
        recordAdded(result.marks)
        refreshPendingRedactionCount()
        // Force PDFView to repaint pages that gained marks.
        refreshPDFView()
        scheduleSave()
        return (result.marks.count, result.pages)
    }

    func clearRedactionMarks() {
        guard let pdfView, let document = pdfView.document else { return }
        PDFRedactor.removeAllMarks(in: document)
        clearHistory()
        refreshPendingRedactionCount()
        refreshPDFView()
        scheduleSave()
    }

    /// Permanently removes the content under every pending mark.
    ///
    /// Works on a fresh `PDFDocument` loaded from disk (after flushing any
    /// pending annotation save) so rasterising can run off the main thread
    /// without racing the on-screen `PDFView`. The result is written back
    /// through the file coordinator with the document's protection intact,
    /// then the view reloads.
    func applyRedactions() async throws -> PDFRedactor.Result {
        guard let url = documentURL else { throw PDFRedactor.RedactionError.nothingToApply }
        try protection.require(.modifyContent)
        flushSave()
        let password = DocumentPasswordStore.password(for: url)
        let savedProtection = protection
        let currentIndex = currentPageIndex

        let (result, data) = try await Task.detached(priority: .userInitiated) { () throws -> (PDFRedactor.Result, Data) in
            guard let pdf = PDFDocument(url: url) else { throw PDFRedactor.RedactionError.nothingToApply }
            if pdf.isLocked {
                guard let password, pdf.unlock(withPassword: password) else { throw PDFRedactor.RedactionError.locked }
            }
            let result = try PDFRedactor.apply(to: pdf)
            let options = savedProtection.writeOptions
            guard let data = options.isEmpty ? pdf.dataRepresentation() : pdf.dataRepresentation(options: options) else {
                throw PDFRedactor.RedactionError.renderFailed(0)
            }
            return (result, data)
        }.value

        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordinationError: NSError?
        var writeError: Error?
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            do { try data.write(to: coordinatedURL, options: [.atomic]) } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }

        // Old annotation references are gone with the replaced pages, and the
        // on-screen document is about to be replaced by the file we just wrote.
        clearHistory()
        isDirty = false
        isRedactingArea = false
        lastKnownModification = Self.modificationDate(of: url)
        persistProtectionIfNeeded(for: url)
        if let pdfView {
            let reloaded = PDFDocument.opened(at: url)
            reloaded?.delegate = ThemedDocumentDelegate.shared
            if let reloaded { activeDocument = reloaded }
            pdfView.document = reloaded
            if let currentIndex, let count = pdfView.document?.pageCount, count > 0,
               let page = pdfView.document?.page(at: min(currentIndex, count - 1)) {
                pdfView.go(to: page)
            }
        }
        refreshPendingRedactionCount()
        if let documentID { ThumbnailCache.shared.invalidate(documentID) }
        Haptics.success()
        return result
    }

    // MARK: - Signing (Pro)

    /// Places a signature image on a specific page. `normalizedRect` is the
    /// signature's frame as fractions of the upright page preview (top-left
    /// origin) that `SignaturePlacementSheet` showed the user.
    @discardableResult
    func placeSignature(
        _ image: UIImage,
        normalizedRect: CGRect,
        rotationDegrees: CGFloat,
        onPageAt pageIndex: Int
    ) -> Bool {
        guard
            protection.allows(.annotate),
            let pdfView,
            let page = pdfView.document?.page(at: pageIndex)
        else { return false }
        let bounds = Self.pageRect(fromNormalized: normalizedRect, on: page)
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return false }
        Haptics.impact(.medium)
        let annotation = ImageStampAnnotation(
            image: image,
            bounds: bounds,
            rotationDegrees: rotationDegrees,
            pageRotation: page.normalizedRotation
        )
        page.addAnnotation(annotation)
        recordAdded([annotation])
        scheduleSave()

        // Snap the reader to the page that just got a signature so the
        // user sees the result immediately.
        pdfView.go(to: page)
        return true
    }

    func performAfterNextSave(_ action: @escaping () -> Void) {
        afterNextSave.append(action)
    }

    // MARK: - Undo

    /// Reverts the most recent annotation edit. The Reader's floating undo
    /// button calls this and observes `canUndo` to know when to show itself.
    func undoLastEdit() {
        guard let step = undoStack.popLast() else { return }
        Haptics.impact(.light)
        step.undo()
        redoStack.append(step)
        refreshAfterHistoryChange()
    }

    func redoLastEdit() {
        guard let step = redoStack.popLast() else { return }
        Haptics.impact(.light)
        step.redo()
        undoStack.append(step)
        refreshAfterHistoryChange()
    }

    private func refreshAfterHistoryChange() {
        refreshPDFView()
        // The undone edit may have been a redaction mark.
        refreshPendingRedactionCount()
        scheduleSave()
    }

    /// PDFView caches each page as a rendered image. In-place
    /// `removeAnnotation` doesn't reliably invalidate that cache, so a
    /// deleted mark stays visible even though it's gone from the model.
    /// Reassigning the same document instance forces a re-render; restoring
    /// the current page keeps the user where they were. History entries
    /// still reference valid page instances because the document instance
    /// is unchanged.
    private func refreshPDFView() {
        guard let pdfView, let document = pdfView.document else { return }
        let currentPage = pdfView.currentPage
        pdfView.document = document
        if let currentPage {
            pdfView.go(to: currentPage)
        }
    }

    private func recordAdded(_ annotations: [PDFAnnotation]) {
        let placed = annotations.compactMap { annotation in
            annotation.page.map { (annotation: annotation, page: $0) }
        }
        guard !placed.isEmpty else { return }
        record(EditStep(
            undo: { for item in placed { item.page.removeAnnotation(item.annotation) } },
            redo: { for item in placed { item.page.addAnnotation(item.annotation) } }
        ))
    }

    private func record(_ step: EditStep) {
        undoStack.append(step)
        redoStack.removeAll()
    }

    private func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    // MARK: - Save

    /// Forces an immediate save, cancelling any pending debounced save.
    func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        saveNow(synchronously: true)
    }

    func flushSaveOnLeave() {
        saveTask?.cancel()
        saveTask = nil
        guard let document = pdfView?.document ?? activeDocument, let url = documentURL else { return }
        guard !saveNow(synchronously: true) else { return }
        let message = saveError ?? Self.genericSaveFailure
        saveError = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            self?.showLeaveFailureAlert(message: message, document: document, url: url)
        }
    }

    private static var genericSaveFailure: String {
        String(localized: "Your latest edits couldn't be saved to this PDF. Check available storage and try again.")
    }

    private func showLeaveFailureAlert(message: String, document: PDFDocument, url: URL) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController {
            top = presented
        }
        let alert = UIAlertController(
            title: String(localized: "Your Latest Edits Weren't Saved"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "Try Again"), style: .default) { [weak self] _ in
            self?.retryLeaveSave(document: document, url: url)
        })
        alert.addAction(UIAlertAction(title: String(localized: "Discard Edits"), style: .destructive))
        top.present(alert, animated: true)
    }

    private func retryLeaveSave(document: PDFDocument, url: URL) {
        let protection = self.protection
        let coordinator = NSFileCoordinator(filePresenter: nil)
        let outcome = saveQueue.sync {
            Self.write(document, to: url, protection: protection, coordinator: coordinator)
        }
        switch outcome {
        case .saved:
            isDirty = false
            persistProtectionIfNeeded(for: url)
            if let documentID { ThumbnailCache.shared.invalidate(documentID) }
            onSaved?()
        case .failed(let error):
            showLeaveFailureAlert(
                message: error?.localizedDescription ?? Self.genericSaveFailure,
                document: document,
                url: url
            )
        }
    }

    private func scheduleSave() {
        isDirty = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveNow(synchronously: false)
        }
    }

    /// Writes the document via `NSFileCoordinator` so concurrent saves from
    /// other windows on the same file are serialized. The presenter we own
    /// is passed in so we don't fire `presentedItemDidChange` on ourselves.
    @discardableResult
    private func saveNow(synchronously: Bool) -> Bool {
        guard
            isDirty,
            let document = pdfView?.document ?? activeDocument,
            let url = documentURL
        else { return true }

        isDirty = false
        saveSequence += 1
        let sequence = saveSequence
        let protection = self.protection
        let coordinator = NSFileCoordinator(filePresenter: presenter)

        if synchronously {
            let outcome = saveQueue.sync {
                Self.write(document, to: url, protection: protection, coordinator: coordinator)
            }
            return finishSave(outcome, sequence: sequence, url: url)
        }
        saveQueue.async { [weak self] in
            let owner = self
            let outcome = Self.write(document, to: url, protection: protection, coordinator: coordinator)
            Task { @MainActor in
                owner?.finishSave(outcome, sequence: sequence, url: url)
            }
        }
        return true
    }

    /// PDFKit writes an unencrypted file by default, so saving an annotation
    /// onto a protected PDF would silently strip its password and
    /// restrictions. The protection captured when the document was loaded is
    /// re-applied; removing it stays an explicit choice in Tools -> Remove
    /// Password.
    nonisolated private static func write(
        _ document: PDFDocument,
        to url: URL,
        protection: PDFProtection,
        coordinator: NSFileCoordinator
    ) -> ReaderSaveOutcome {
        let options = protection.writeOptions
        var coordinationError: NSError?
        var didWrite = false
        coordinator.coordinate(
            writingItemAt: url,
            options: .forReplacing,
            error: &coordinationError
        ) { coordinatedURL in
            if options.isEmpty {
                didWrite = document.write(to: coordinatedURL)
            } else {
                didWrite = document.write(to: coordinatedURL, withOptions: options)
            }
        }
        if let coordinationError { return .failed(coordinationError) }
        return didWrite ? .saved : .failed(nil)
    }

    @discardableResult
    private func finishSave(_ outcome: ReaderSaveOutcome, sequence: Int, url: URL) -> Bool {
        let failure: Error?
        let succeeded: Bool
        switch outcome {
        case .saved:
            succeeded = true
            failure = nil
        case .failed(let error):
            succeeded = false
            failure = error
        }
        guard sequence > lastFinishedSave else { return succeeded }

        guard succeeded else {
            AppAnalytics.log(.saveFailed, [
                .source: AnalyticsSource.reader.rawValue,
                .errorType: failure.map { AppAnalytics.errorLabel($0) } ?? "write_failed",
                .encrypted: protection.isEncrypted,
            ])
            guard sequence == saveSequence else { return false }
            lastFinishedSave = sequence
            // Keep the edits marked dirty so the next flush retries, and let
            // the host surface the problem.
            isDirty = true
            saveError = failure?.localizedDescription ?? Self.genericSaveFailure
            return false
        }
        lastFinishedSave = sequence
        lastKnownModification = Self.modificationDate(of: url)
        persistProtectionIfNeeded(for: url)

        // The first page may now look different (signature, ink, highlight,
        // redaction, etc.), so drop the cached library thumbnail and let the
        // host refresh the persisted one.
        if let documentID {
            ThumbnailCache.shared.invalidate(documentID)
        }
        let pending = afterNextSave
        afterNextSave.removeAll()
        pending.forEach { $0() }
        onSaved?()
        return true
    }

    /// Called by our `PDFFilePresenter` when another writer modifies the file.
    /// Reloads the underlying `PDFView` so the user sees the latest version.
    ///
    /// The same callback also fires for changes that are not content changes:
    /// iCloud reports upload progress and sync state through it. A file a tool
    /// has just created is uploading at exactly the moment the user opens it,
    /// so the Reader used to be told to reload over and over, and whenever
    /// that reload caught the file mid-coordination it replaced a perfectly
    /// good document with nothing, leaving a blank page view. So:
    ///
    ///  * only reload when the file's modification date has moved on,
    ///  * never replace what is on screen with a document that failed to load
    ///    or has no pages, and
    ///  * never throw away this window's own unsaved edits: they are written
    ///    out instead, and the next change notification reloads as usual.
    private func reloadFromExternalChange() {
        guard let pdfView, let url = documentURL else { return }
        guard let modified = Self.modificationDate(of: url) else { return }
        if let lastKnownModification, modified <= lastKnownModification { return }
        if isDirty || lastFinishedSave < saveSequence {
            if isDirty {
                saveTask?.cancel()
                saveTask = nil
                saveNow(synchronously: false)
            }
            return
        }
        guard
            let reloaded = PDFDocument.opened(at: url),
            reloaded.isLocked || reloaded.pageCount > 0
        else { return }
        lastKnownModification = modified

        // Annotation references in the undo history belong to the
        // soon-to-be replaced PDFDocument, so they'd dangle after the reload.
        let pageIndex = currentPageIndex
        clearHistory()
        reloaded.delegate = ThemedDocumentDelegate.shared
        pdfView.document = reloaded
        if !reloaded.isLocked {
            captureProtection(of: reloaded, url: url)
        }
        if let pageIndex, reloaded.pageCount > 0,
           let page = reloaded.page(at: min(pageIndex, reloaded.pageCount - 1)) {
            pdfView.go(to: page)
        }
        refreshPendingRedactionCount()
    }
}

nonisolated private enum ReaderSaveOutcome: Sendable {
    case saved
    case failed(Error?)
}

/// Lightweight `NSFilePresenter` that just forwards `presentedItemDidChange`
/// to a closure. Lets `ReaderController` stay `@MainActor` while still being
/// a participant in file coordination.
final class PDFFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    var presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue = .main
    private let onChange: @Sendable () -> Void

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        self.presentedItemURL = url
        self.onChange = onChange
        super.init()
    }

    func presentedItemDidChange() {
        onChange()
    }
}
