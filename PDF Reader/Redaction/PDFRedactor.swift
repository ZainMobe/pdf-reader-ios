import Foundation
import PDFKit
import UIKit

/// True redaction for PDFKit on iOS.
///
/// PDFKit can draw a black box over text, but the glyphs stay in the content
/// stream and can be copied straight back out. This type does what Preview
/// on the Mac does: every page that carries redaction marks is re-rendered
/// with the marked regions burned in, the original content stream is
/// discarded, and the text that was *outside* the marks is written back as
/// an invisible layer so the page stays searchable and selectable.
///
/// Two phases:
/// 1. Marking. `mark(...)` adds pending marks (annotations the user can still
///    undo). They render as translucent black with a red outline so it's
///    obvious nothing has been removed yet.
/// 2. Applying. `apply(to:)` rasterises marked pages, replaces them, and
///    removes the marks. Irreversible by design.
nonisolated enum PDFRedactor {
    /// Identifies our pending marks among a page's annotations.
    static let markerUserName = "PDFEditor.Redaction"

    /// Render density for the replacement page image.
    static let renderDPI: CGFloat = 220
    /// Longest edge cap so a poster-sized page can't allocate a huge bitmap.
    static let maxRenderEdge: CGFloat = 4800

    // MARK: - Marking

    /// Adds one pending redaction mark covering `bounds` on `page`.
    @discardableResult
    static func mark(_ bounds: CGRect, on page: PDFPage) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: bounds.insetBy(dx: -1, dy: -1), forType: .square, withProperties: nil)
        annotation.userName = markerUserName
        annotation.contents = "Pending redaction"
        annotation.color = .systemRed
        annotation.interiorColor = UIColor.black.withAlphaComponent(0.55)
        let border = PDFBorder()
        border.lineWidth = 1.5
        annotation.border = border
        page.addAnnotation(annotation)
        return annotation
    }

    /// Marks every line of a text selection.
    static func mark(selection: PDFSelection) -> [PDFAnnotation] {
        var added: [PDFAnnotation] = []
        for line in selection.selectionsByLine() {
            guard let page = line.pages.first else { continue }
            let bounds = line.bounds(for: page)
            guard bounds.width > 0.5, bounds.height > 0.5 else { continue }
            added.append(mark(bounds, on: page))
        }
        return added
    }

    /// Marks every occurrence of `text` in the document. Returns the marks
    /// and the number of pages touched.
    static func markOccurrences(of text: String, in document: PDFDocument, caseSensitive: Bool = false) -> (marks: [PDFAnnotation], pages: Int) {
        let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        let matches = document.findString(text, withOptions: options)
        var added: [PDFAnnotation] = []
        var pages = Set<Int>()
        for match in matches {
            let marks = mark(selection: match)
            added.append(contentsOf: marks)
            for page in match.pages {
                pages.insert(document.index(for: page))
            }
        }
        return (added, pages.count)
    }

    static func isMark(_ annotation: PDFAnnotation) -> Bool {
        if annotation.userName == markerUserName { return true }
        // Marks from the earlier "visual redaction" (opaque black squares)
        // are promoted so applying removes their content too.
        if annotation.type == "Square",
           let interior = annotation.interiorColor,
           interior.isBlackish, annotation.color.isBlackish {
            return true
        }
        return false
    }

    /// Pending marks per page index.
    static func pendingMarks(in document: PDFDocument) -> [Int: [PDFAnnotation]] {
        var result: [Int: [PDFAnnotation]] = [:]
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let marks = page.annotations.filter(isMark)
            if !marks.isEmpty { result[index] = marks }
        }
        return result
    }

    static func pendingCount(in document: PDFDocument) -> Int {
        pendingMarks(in: document).values.reduce(0) { $0 + $1.count }
    }

    static func removeAllMarks(in document: PDFDocument) {
        for (index, marks) in pendingMarks(in: document) {
            guard let page = document.page(at: index) else { continue }
            for mark in marks { page.removeAnnotation(mark) }
        }
    }

    // MARK: - Applying

    struct Result {
        var pagesRedacted: Int
        var marksApplied: Int
    }

    enum RedactionError: LocalizedError {
        case locked
        case nothingToApply
        case renderFailed(Int)

        var errorDescription: String? {
            switch self {
            case .locked: "Unlock the document before redacting."
            case .nothingToApply: "There are no redaction marks to apply."
            case .renderFailed(let page): "Page \(page + 1) couldn't be redacted."
            }
        }
    }

    /// Burns in every pending mark. Mutates `document` in place; the caller
    /// is responsible for writing it to disk. Safe to call off the main
    /// thread as long as no PDFView is displaying `document` concurrently
    /// (callers detach the view or work on a fresh PDFDocument instance).
    static func apply(to document: PDFDocument) throws -> Result {
        if document.isLocked { throw RedactionError.locked }
        let pending = pendingMarks(in: document)
        guard !pending.isEmpty else { throw RedactionError.nothingToApply }

        var marksApplied = 0
        var replaced: [ObjectIdentifier: Replacement] = [:]
        var removedText = Set<String>()
        for index in pending.keys.sorted() {
            guard let page = document.page(at: index), let marks = pending[index] else { continue }
            let redacted = try redactedCopy(of: page, marks: marks, pageIndex: index)
            document.removePage(at: index)
            document.insert(redacted.page, at: index)
            replaced[ObjectIdentifier(page)] = Replacement(original: page, page: redacted.page)
            removedText.formUnion(redacted.removedText)
            marksApplied += marks.count
        }
        retargetDestinations(in: document, replaced: replaced)
        scrub(document, terms: scrubTerms(from: removedText))
        return Result(pagesRedacted: pending.count, marksApplied: marksApplied)
    }

    private nonisolated struct Replacement {
        let original: PDFPage
        let page: PDFPage
    }

    private static func retargetDestinations(in document: PDFDocument, replaced: [ObjectIdentifier: Replacement]) {
        guard !replaced.isEmpty else { return }
        func moved(_ destination: PDFDestination?) -> PDFDestination? {
            guard let destination, let page = destination.page,
                  let replacement = replaced[ObjectIdentifier(page)] else { return nil }
            let point = destination.point
            let limit: CGFloat = 1_000_000
            guard abs(point.x) < limit, abs(point.y) < limit else {
                return PDFDestination(page: replacement.page, at: point)
            }
            let mapped = point.applying(replacement.original.transform(for: .mediaBox))
            return PDFDestination(page: replacement.page, at: mapped)
        }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations {
                if let destination = moved(annotation.destination) {
                    annotation.destination = destination
                } else if let destination = moved((annotation.action as? PDFActionGoTo)?.destination) {
                    annotation.action = PDFActionGoTo(destination: destination)
                }
            }
        }
        func walk(_ item: PDFOutline) {
            for childIndex in 0..<item.numberOfChildren {
                guard let child = item.child(at: childIndex) else { continue }
                if let destination = moved(child.destination) {
                    child.destination = destination
                } else if let destination = moved((child.action as? PDFActionGoTo)?.destination) {
                    child.action = PDFActionGoTo(destination: destination)
                }
                walk(child)
            }
        }
        if let root = document.outlineRoot { walk(root) }
    }

    private static func scrubTerms(from removed: Set<String>) -> [String] {
        var terms = Set<String>()
        for run in removed {
            let trimmed = run.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 { terms.insert(trimmed) }
            for word in trimmed.split(whereSeparator: { $0.isWhitespace }) where word.count >= 4 {
                terms.insert(String(word))
            }
        }
        return terms.sorted { $0.count > $1.count }
    }

    private static func scrubbed(_ text: String, terms: [String]) -> String {
        var result = text
        for term in terms {
            var output = ""
            var remainder = result[...]
            while let range = remainder.range(of: term, options: [.caseInsensitive]) {
                output.append(contentsOf: remainder[..<range.lowerBound])
                output.append(String(repeating: "\u{2588}", count: remainder[range].count))
                remainder = remainder[range.upperBound...]
            }
            output.append(contentsOf: remainder)
            result = output
        }
        return result
    }

    private static func scrub(_ document: PDFDocument, terms: [String]) {
        guard !terms.isEmpty else { return }
        if var attributes = document.documentAttributes {
            let keys: [PDFDocumentAttribute] = [.titleAttribute, .subjectAttribute, .keywordsAttribute, .authorAttribute]
            var changed = false
            for key in keys {
                if let value = attributes[key] as? String {
                    let clean = scrubbed(value, terms: terms)
                    if clean != value { attributes[key] = clean; changed = true }
                } else if let values = attributes[key] as? [String] {
                    let clean = values.map { scrubbed($0, terms: terms) }
                    if clean != values { attributes[key] = clean; changed = true }
                }
            }
            if changed { document.documentAttributes = attributes }
        }
        func walk(_ item: PDFOutline) {
            for childIndex in 0..<item.numberOfChildren {
                guard let child = item.child(at: childIndex) else { continue }
                if let label = child.label {
                    let clean = scrubbed(label, terms: terms)
                    if clean != label { child.label = clean }
                }
                walk(child)
            }
        }
        if let root = document.outlineRoot { walk(root) }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations {
                guard let contents = annotation.contents else { continue }
                let clean = scrubbed(contents, terms: terms)
                if clean != contents { annotation.contents = clean }
            }
        }
    }

    /// Builds the flattened replacement page.
    private static func redactedCopy(
        of page: PDFPage,
        marks: [PDFAnnotation],
        pageIndex: Int
    ) throws -> (page: PDFPage, removedText: [String]) {
        let redactRects = marks.map(\.bounds)

        // 1. Collect glyphs outside the marks (page space) before anything
        //    changes, so the invisible layer reflects the original text.
        let glyphs = survivingGlyphs(on: page, excluding: redactRects)
        let keptGlyphs = glyphs.kept

        // 2. Detach ordinary annotations so they aren't burned into the
        //    bitmap. Form fields that a mark covers stay and get flattened.
        let detached = page.annotations.filter { annotation in
            guard !isMark(annotation) else { return false }
            guard annotation.type == "Widget" else { return true }
            return !redactRects.contains { $0.intersects(annotation.bounds) }
        }
        for annotation in detached { page.removeAnnotation(annotation) }

        // 3. Turn the marks opaque so PDFKit paints solid black, with all the
        //    page rotation handling done for us by `thumbnail(of:for:)`.
        for mark in marks {
            mark.color = .black
            mark.interiorColor = .black
            mark.border = nil
        }

        // 4. Rasterise. `bounds(for: .mediaBox)` with the page rotation
        //    applied gives the visual size; thumbnail(of:) honours rotation.
        let rotation = ((page.rotation % 360) + 360) % 360
        let raw = page.bounds(for: .mediaBox)
        let visualSize = (rotation == 90 || rotation == 270)
            ? CGSize(width: raw.height, height: raw.width)
            : raw.size
        var scale = renderDPI / 72
        let longest = max(visualSize.width, visualSize.height) * scale
        if longest > maxRenderEdge { scale *= maxRenderEdge / longest }
        let pixelSize = CGSize(width: visualSize.width * scale, height: visualSize.height * scale)
        let image = page.thumbnail(of: pixelSize, for: .mediaBox)

        guard image.size.width > 1, image.size.height > 1 else {
            // Put the page back the way it was; the caller keeps the original.
            for annotation in detached { page.addAnnotation(annotation) }
            throw RedactionError.renderFailed(pageIndex)
        }

        // 5. Compose the new page: image at the original point size plus the
        //    invisible text layer. Going through UIGraphicsPDFRenderer keeps
        //    the page exactly `visualSize` points instead of PDFPage(image:)'s
        //    one-point-per-pixel sizing.
        let pageRect = CGRect(origin: .zero, size: visualSize)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let transform = page.transform(for: .mediaBox)
        let data = renderer.pdfData { ctx in
            ctx.beginPage(withBounds: pageRect, pageInfo: [:])
            if let jpeg = image.jpegData(compressionQuality: 0.85), let compact = UIImage(data: jpeg) {
                compact.draw(in: pageRect)
            } else {
                image.draw(in: pageRect)
            }
            for glyph in keptGlyphs {
                // Page space (PDF, bottom-left) -> rotated display space -> UIKit top-left.
                let display = glyph.bounds.applying(transform)
                let flipped = CGRect(
                    x: display.minX,
                    y: visualSize.height - display.maxY,
                    width: display.width,
                    height: display.height
                )
                guard flipped.width > 0, flipped.height > 0 else { continue }
                let fontSize = max(flipped.height * 0.85, 3)
                NSAttributedString(string: glyph.text, attributes: [
                    .font: UIFont.systemFont(ofSize: fontSize),
                    .foregroundColor: UIColor.clear,
                ]).draw(in: flipped)
            }
        }

        guard let newDocument = PDFDocument(data: data), let newPage = newDocument.page(at: 0) else {
            for annotation in detached { page.addAnnotation(annotation) }
            throw RedactionError.renderFailed(pageIndex)
        }

        // 6. Restore the user's other annotations on the new page. Bounds are
        //    in page space; the new page has rotation 0 and display-space
        //    geometry, so map them through the same transform.
        //
        //    Annotations that overlap a redacted area are dropped: a highlight
        //    stores the highlighted string in `contents`, and a sticky note
        //    sitting over the redaction may quote it, so re-adding them would
        //    leave the removed text readable in the annotation dictionary.
        for annotation in detached {
            let overlapsRedaction = redactRects.contains { $0.intersects(annotation.bounds) }
            if overlapsRedaction { continue }
            remap(annotation, with: transform)
            newPage.addAnnotation(annotation)
        }
        return (newPage, glyphs.removed)
    }

    private static func remap(_ annotation: PDFAnnotation, with transform: CGAffineTransform) {
        let old = annotation.bounds
        let new = old.applying(transform)
        let local = CGAffineTransform(translationX: old.minX, y: old.minY)
            .concatenating(transform)
            .concatenating(CGAffineTransform(translationX: -new.minX, y: -new.minY))
        if let paths = annotation.paths, !paths.isEmpty {
            for path in paths { annotation.remove(path) }
            for path in paths {
                guard let moved = path.copy() as? UIBezierPath else { continue }
                moved.apply(local)
                annotation.add(moved)
            }
        }
        annotation.bounds = new
        if let quads = annotation.quadrilateralPoints, !quads.isEmpty {
            annotation.quadrilateralPoints = quads.map { NSValue(cgPoint: $0.cgPointValue.applying(local)) }
        }
    }

    struct Glyph {
        var text: String
        var bounds: CGRect
    }

    /// Groups consecutive characters that don't intersect any redaction
    /// rect into short runs (same line, adjacent), so the invisible layer
    /// has word-level runs rather than thousands of single characters.
    private static func survivingGlyphs(
        on page: PDFPage,
        excluding rects: [CGRect]
    ) -> (kept: [Glyph], removed: [String]) {
        guard let text = page.string, !text.isEmpty else { return ([], []) }
        let count = page.numberOfCharacters
        guard count > 0 else { return ([], []) }
        // PDFKit indexes characters in UTF-16 units; walk the scalars and
        // keep the UTF-16 offset so emoji and combining marks don't shift
        // every following glyph.
        var result: [Glyph] = []
        var removed: [String] = []
        var runText = ""
        var runBounds = CGRect.null
        var removedRun = ""

        func flush() {
            if !runText.trimmingCharacters(in: .whitespaces).isEmpty, !runBounds.isNull {
                result.append(Glyph(text: runText, bounds: runBounds))
            }
            runText = ""
            runBounds = .null
        }

        func flushRemoved() {
            if !removedRun.trimmingCharacters(in: .whitespaces).isEmpty {
                removed.append(removedRun)
            }
            removedRun = ""
        }

        var offset = 0
        for scalar in text.unicodeScalars {
            let i = offset
            offset += scalar.utf16.count
            guard i < count else { break }
            if scalar == "\n" || scalar == "\r" { flush(); flushRemoved(); continue }
            let bounds = page.characterBounds(at: i)
            guard bounds.width > 0, bounds.height > 0 else {
                flush()
                if scalar.properties.isWhitespace { removedRun.unicodeScalars.append(scalar) } else { flushRemoved() }
                continue
            }
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            if rects.contains(where: { $0.contains(center) || $0.intersects(bounds.insetBy(dx: bounds.width * 0.25, dy: bounds.height * 0.25)) }) {
                flush()
                removedRun.unicodeScalars.append(scalar)
                continue
            }
            flushRemoved()
            // New run when the baseline jumps or there's a horizontal gap
            // larger than a character.
            if !runBounds.isNull {
                let sameLine = abs(bounds.midY - runBounds.midY) < runBounds.height * 0.5
                let adjacent = abs(bounds.minX - runBounds.maxX) < bounds.width * 1.5
                if !sameLine || !adjacent { flush() }
            }
            runText.unicodeScalars.append(scalar)
            runBounds = runBounds.isNull ? bounds : runBounds.union(bounds)
        }
        flush()
        flushRemoved()
        return (result, removed)
    }
}

private extension UIColor {
    nonisolated var isBlackish: Bool {
        var white: CGFloat = 1, alpha: CGFloat = 1
        if getWhite(&white, alpha: &alpha) { return white < 0.15 && alpha > 0.5 }
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1
        if getRed(&r, green: &g, blue: &b, alpha: &alpha) { return r < 0.15 && g < 0.15 && b < 0.15 && alpha > 0.5 }
        return false
    }
}
