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
        let lines = selection.selectionsByLine().compactMap { line -> (PDFPage, CGRect)? in
            guard let page = line.pages.first, let bounds = usableBounds(of: line, on: page) else { return nil }
            return (page, bounds)
        }
        guard !lines.isEmpty else { return [] }
        return lines.map { mark($0.1, on: $0.0) }
    }

    private static func usableBounds(of selection: PDFSelection, on page: PDFPage) -> CGRect? {
        let bounds = selection.bounds(for: page)
        guard !bounds.isNull, !bounds.isInfinite, bounds.width > 0.5, bounds.height > 0.5 else { return nil }
        return bounds
    }

    /// Marks every occurrence of `text` in the document. Returns the marks
    /// and the number of pages touched.
    static func markOccurrences(of text: String, in document: PDFDocument, caseSensitive: Bool = false) -> (marks: [PDFAnnotation], pages: Int, unlocated: Int) {
        let options: NSString.CompareOptions = caseSensitive ? [.diacriticInsensitive] : [.caseInsensitive, .diacriticInsensitive]
        var matches = document.findString(text, withOptions: options)
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex), let pageText = page.string else { continue }
            let ns = pageText as NSString
            let found = matches.filter { $0.pages.contains(page) }.compactMap { usableBounds(of: $0, on: page) }
            var searchRange = NSRange(location: 0, length: ns.length)
            while searchRange.length > 0 {
                let hit = ns.range(of: text, options: options, range: searchRange)
                guard hit.location != NSNotFound else { break }
                if let selection = page.selection(for: hit),
                   let bounds = usableBounds(of: selection, on: page),
                   !found.contains(where: { $0.intersects(bounds) }) {
                    matches.append(selection)
                }
                let next = NSMaxRange(hit)
                searchRange = NSRange(location: next, length: ns.length - next)
            }
        }
        var added: [PDFAnnotation] = []
        var pages = Set<Int>()
        var unlocated = 0
        for match in matches {
            let marks = mark(selection: match)
            if marks.isEmpty { unlocated += 1; continue }
            added.append(contentsOf: marks)
            for page in match.pages {
                pages.insert(document.index(for: page))
            }
        }
        return (added, pages.count, unlocated)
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
        for index in pending.keys.sorted() {
            guard let page = document.page(at: index), let marks = pending[index] else { continue }
            let replacement = try redactedCopy(of: page, marks: marks, pageIndex: index)
            document.removePage(at: index)
            document.insert(replacement, at: index)
            marksApplied += marks.count
        }
        return Result(pagesRedacted: pending.count, marksApplied: marksApplied)
    }

    /// Builds the flattened replacement page.
    private static func redactedCopy(of page: PDFPage, marks: [PDFAnnotation], pageIndex: Int) throws -> PDFPage {
        let redactRects = marks.map(\.bounds)

        // 1. Collect glyphs outside the marks (page space) before anything
        //    changes, so the invisible layer reflects the original text.
        let keptGlyphs = survivingGlyphs(on: page, excluding: redactRects)

        // 2. Detach ordinary annotations so they aren't burned into the
        //    bitmap; widgets (form fields) stay and get flattened, because a
        //    re-added widget would lose its AcroForm link anyway.
        let detached = page.annotations.filter { !isMark($0) && $0.type != "Widget" && $0.type != "Link" }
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
                let run = NSAttributedString(string: glyph.text, attributes: [
                    .font: UIFont.systemFont(ofSize: fontSize),
                    .foregroundColor: UIColor.clear,
                ])
                let natural = run.size()
                guard natural.width > 0 else { continue }
                let cg = ctx.cgContext
                cg.saveGState()
                cg.translateBy(x: flipped.minX, y: flipped.minY)
                cg.scaleBy(x: flipped.width / natural.width, y: 1)
                run.draw(at: .zero)
                cg.restoreGState()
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
            annotation.bounds = annotation.bounds.applying(transform)
            newPage.addAnnotation(annotation)
        }
        return newPage
    }

    struct Glyph {
        var text: String
        var bounds: CGRect
    }

    private static func survivingGlyphs(on page: PDFPage, excluding rects: [CGRect]) -> [Glyph] {
        let lines = page.selection(for: page.bounds(for: .cropBox))?.selectionsByLine() ?? []
        let hiddenTexts = rects.compactMap { rect -> String? in
            let text = page.selection(for: rect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty == false) ? text : nil
        }
        func leaks(_ text: String) -> Bool {
            hiddenTexts.contains { text.localizedCaseInsensitiveContains($0) }
        }
        var result: [Glyph] = []
        for line in lines {
            guard let text = line.string?.trimmingCharacters(in: .newlines),
                  !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            let bounds = line.bounds(for: page)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let lineRects = rects.filter { $0.intersects(bounds) }.sorted { $0.minX < $1.minX }
            if lineRects.isEmpty {
                if !leaks(text) { result.append(Glyph(text: text, bounds: bounds)) }
                continue
            }
            var remaining = Substring(text)
            var cursorX = bounds.minX
            var pieces: [Glyph] = []
            var located = true
            for rect in lineRects {
                guard let hidden = page.selection(for: rect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !hidden.isEmpty,
                      let range = remaining.range(of: hidden)
                else { located = false; break }
                let before = String(remaining[..<range.lowerBound])
                if !before.trimmingCharacters(in: .whitespaces).isEmpty, rect.minX > cursorX {
                    pieces.append(Glyph(text: before, bounds: CGRect(x: cursorX, y: bounds.minY, width: rect.minX - cursorX, height: bounds.height)))
                }
                remaining = remaining[range.upperBound...]
                cursorX = max(cursorX, rect.maxX)
            }
            guard located else { continue }
            let after = String(remaining)
            if !after.trimmingCharacters(in: .whitespaces).isEmpty, bounds.maxX > cursorX {
                pieces.append(Glyph(text: after, bounds: CGRect(x: cursorX, y: bounds.minY, width: bounds.maxX - cursorX, height: bounds.height)))
            }
            result += pieces.filter { !leaks($0.text) }
        }
        return result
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
