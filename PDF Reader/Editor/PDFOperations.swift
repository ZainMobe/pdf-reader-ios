import Foundation
import PDFKit
import SwiftData
import UIKit

/// File-level PDF utilities used by the Tools tab.
///
/// Every tool has two halves:
///
///  * a `nonisolated` function that does the PDF work on a background thread
///    and returns a plain-value `WrittenFile`, and
///  * a main-actor wrapper that resolves where the result goes, awaits the
///    background half and inserts the `Document` record.
///
/// Nothing here rasterises, merges or writes on the main thread: a 300-page
/// book used to freeze the UI for seconds and get the app killed by the
/// watchdog.
///
/// Results are written to a scratch file first, verified, and only then moved
/// into `DocumentStorage.pdfStorageDirectory`. The Library (and iCloud) never
/// see a half-written PDF, and a tool that fails leaves nothing behind.
enum PDFOperations {
    nonisolated enum OpError: Error, LocalizedError {
        case writeFailed
        case noSourceDocument
        case sourceEncrypted
        case invalidPageCount
        case invalidSplitPoint
        case invalidPageRange
        case compressionDidNotShrink
        case incorrectPassword
        case incorrectOwnerPassword
        case ownerPasswordRequired
        case notEncrypted
        case unreadableSource(String)
        case incompleteOutput(expected: Int, written: Int)

        var errorDescription: String? {
            switch self {
            case .writeFailed:
                "Couldn't save the resulting PDF. Check available storage and try again."
            case .noSourceDocument:
                "Couldn't read the source document."
            case .sourceEncrypted:
                "The source PDF is encrypted. Open it and enter its password before running this tool."
            case .invalidPageCount:
                "Page count must be at least 1."
            case .invalidSplitPoint:
                "Pick a split point inside the document."
            case .invalidPageRange:
                "Pick a page range inside the document."
            case .compressionDidNotShrink:
                "This PDF can't be made smaller. It is mostly text and vector graphics, which are already compact. Compression works best on scanned or photo-heavy PDFs."
            case .incorrectPassword:
                "That password didn't open the PDF. Check it and try again."
            case .incorrectOwnerPassword:
                String(localized: "That isn't this PDF's owner password. Its protection can only be removed with the owner password.")
            case .ownerPasswordRequired:
                String(localized: "This PDF's owner limits what can be done with it. Enter the owner password, not the open password, to remove its protection.")
            case .notEncrypted:
                "This PDF isn't password-protected, so there's nothing to remove."
            case .unreadableSource(let title):
                "\u{201C}\(title)\u{201D} couldn't be read, so nothing was created. It may be damaged or still downloading from iCloud."
            case .incompleteOutput(let expected, let written):
                "The result had \(written) of \(expected) pages, so it wasn't saved. Please try again."
            }
        }
    }

    /// Throws `sourceEncrypted` when a tool tries to operate on a PDF that is
    /// still locked. All file-level operations call this right after
    /// `PDFDocument.opened(at:)`, which has already applied a password the user
    /// entered earlier, so this only fires for documents we've never unlocked.
    nonisolated static func ensureUnlocked(_ pdf: PDFDocument) throws {
        if pdf.isLocked { throw OpError.sourceEncrypted }
    }

    nonisolated static func sourceProtection(
        of pdf: PDFDocument,
        at url: URL,
        requiring action: PDFProtection.Action
    ) throws -> PDFProtection {
        try ensureUnlocked(pdf)
        let protection = PDFProtection(document: pdf, url: url)
        try protection.require(action)
        return protection
    }

    nonisolated enum CompressionQuality: String, CaseIterable, Identifiable, Sendable {
        case low, medium, high

        var id: Self { self }
        var displayName: String {
            switch self {
            case .low: "Smallest"
            case .medium: "Balanced"
            case .high: "High Quality"
            }
        }
        var subtitle: String {
            switch self {
            case .low: "72 DPI · best for sharing"
            case .medium: "150 DPI · best for screens"
            case .high: "200 DPI · best for print"
            }
        }
        var dpi: CGFloat {
            switch self {
            case .low: 72
            case .medium: 150
            case .high: 200
            }
        }
        var jpegQuality: CGFloat {
            switch self {
            case .low: 0.5
            case .medium: 0.7
            case .high: 0.85
            }
        }
    }

    enum PageSize: String, CaseIterable, Identifiable {
        case letter, a4, legal

        var id: Self { self }
        var displayName: String {
            switch self {
            case .letter: "US Letter"
            case .a4: "A4"
            case .legal: "US Legal"
            }
        }
        /// Dimensions in PDF points (72 DPI).
        var size: CGSize {
            switch self {
            case .letter: CGSize(width: 612, height: 792)
            case .a4: CGSize(width: 595, height: 842)
            case .legal: CGSize(width: 612, height: 1008)
            }
        }
    }

    // MARK: - Shared plumbing

    /// Where a tool's output goes. Resolved on the main actor (the storage
    /// location is main-actor state) and handed to the background half as
    /// plain values.
    nonisolated struct Target: Sendable {
        let id: UUID
        let filename: String
        let url: URL
    }

    /// A PDF a tool has finished writing into the library folder, described
    /// with plain values so it can cross back to the main actor.
    nonisolated struct WrittenFile: Sendable {
        let id: UUID
        let filename: String
        let fileSize: Int64
        let pageCount: Int
        /// First-page JPEG for the Library card. Without it the card stays a
        /// grey placeholder until the next launch.
        let thumbnailData: Data?
        /// Embedded text, so the result is searchable straight away.
        let text: String?
        let isEncrypted: Bool
    }

    static func makeTarget() -> Target {
        let id = UUID()
        let filename = "\(id.uuidString).pdf"
        return Target(
            id: id,
            filename: filename,
            url: DocumentStorage.pdfStorageDirectory.appending(path: filename)
        )
    }

    /// Runs `work` off the main thread and forwards cancellation of the
    /// calling task to it, so a Cancel button actually stops the work.
    nonisolated static func runInBackground<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let task = Task.detached(priority: .userInitiated) { try work() }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Inserts the `Document` record for a finished file.
    @discardableResult
    static func register(_ file: WrittenFile, title: String, in context: ModelContext) -> Document {
        let document = Document(
            id: file.id,
            title: title,
            filename: file.filename,
            fileSize: file.fileSize,
            pageCount: file.pageCount
        )
        document.thumbnailData = file.thumbnailData
        if file.isEncrypted {
            if let text = file.text { LockedTextStore.store(text, for: document.fileURL) }
        } else {
            document.ocrText = file.text
        }
        context.insert(document)
        return document
    }

    nonisolated static func scratchURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "tool-\(UUID().uuidString).pdf")
    }

    nonisolated static func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    /// Verifies the scratch file really is a PDF with the pages we meant to
    /// write, then moves it into the library. On any failure the scratch file
    /// is removed and nothing reaches the library.
    nonisolated static func place(_ scratch: URL, at destination: URL, expectedPages: Int? = nil) throws {
        let fm = FileManager.default
        guard let check = PDFDocument(url: scratch), check.isLocked || check.pageCount > 0 else {
            try? fm.removeItem(at: scratch)
            throw OpError.writeFailed
        }
        if let expectedPages, !check.isLocked, check.pageCount != expectedPages {
            try? fm.removeItem(at: scratch)
            throw OpError.incompleteOutput(expected: expectedPages, written: check.pageCount)
        }
        do {
            try fm.moveItem(at: scratch, to: destination)
        } catch {
            // A move across volumes (tmp to the iCloud container) can fail
            // where a copy succeeds.
            do {
                try fm.copyItem(at: scratch, to: destination)
                try? fm.removeItem(at: scratch)
            } catch {
                try? fm.removeItem(at: scratch)
                try? fm.removeItem(at: destination)
                throw OpError.writeFailed
            }
        }
    }

    /// Writes `pdf` through a scratch file. See `place`.
    nonisolated static func write(
        _ pdf: PDFDocument,
        to destination: URL,
        options: [PDFDocumentWriteOption: Any] = [:],
        expectedPages: Int? = nil
    ) throws {
        let scratch = scratchURL()
        let ok = options.isEmpty ? pdf.write(to: scratch) : pdf.write(to: scratch, withOptions: options)
        guard ok else {
            try? FileManager.default.removeItem(at: scratch)
            throw OpError.writeFailed
        }
        try place(scratch, at: destination, expectedPages: expectedPages)
    }

    nonisolated static func write(
        _ pdf: PDFDocument,
        to destination: URL,
        protection: PDFProtection,
        options extra: [PDFDocumentWriteOption: Any] = [:],
        expectedPages: Int? = nil
    ) throws {
        let resolved = protection.resolvedForWriting()
        let options = resolved.writeOptions.merging(extra) { current, _ in current }
        try write(pdf, to: destination, options: options, expectedPages: expectedPages)
        resolved.persist(for: destination)
    }

    nonisolated static func place(
        _ scratch: URL,
        at destination: URL,
        protection: PDFProtection,
        expectedPages: Int? = nil
    ) throws {
        guard protection.isEncrypted else {
            try place(scratch, at: destination, expectedPages: expectedPages)
            return
        }
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard let rendered = PDFDocument(url: scratch) else { throw OpError.writeFailed }
        try write(rendered, to: destination, protection: protection, expectedPages: expectedPages)
    }

    /// Reads back what was written: size, page count, searchable text and a
    /// thumbnail.
    nonisolated static func describe(_ target: Target, pageCount: Int? = nil, includeText: Bool = true) -> WrittenFile {
        let pdf = PDFDocument.opened(at: target.url)
        var text: String?
        if includeText, let pdf, !pdf.isLocked, let body = pdf.string,
           !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = body
        }
        return WrittenFile(
            id: target.id,
            filename: target.filename,
            fileSize: fileSize(at: target.url),
            pageCount: pageCount ?? pdf?.pageCount ?? 0,
            thumbnailData: ThumbnailGenerator.persistableThumbnailData(at: target.url),
            text: text,
            isEncrypted: pdf?.isEncrypted ?? false
        )
    }

    // MARK: - New blank PDF

    @discardableResult
    static func createBlank(
        pageCount: Int,
        pageSize: PageSize,
        title: String,
        in context: ModelContext
    ) async throws -> Document {
        guard pageCount > 0 else { throw OpError.invalidPageCount }
        let target = makeTarget()
        let size = pageSize.size
        let written = try await runInBackground {
            try createBlankFile(pageCount: pageCount, size: size, target: target)
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return register(written, title: trimmed.isEmpty ? "Untitled" : trimmed, in: context)
    }

    nonisolated static func createBlankFile(pageCount: Int, size: CGSize, target: Target) throws -> WrittenFile {
        let bounds = CGRect(origin: .zero, size: size)
        let scratch = scratchURL()
        do {
            try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: scratch) { ctx in
                for _ in 0..<pageCount {
                    ctx.beginPage(withBounds: bounds, pageInfo: [:])
                    UIColor.white.setFill()
                    UIBezierPath(rect: bounds).fill()
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw OpError.writeFailed
        }
        try place(scratch, at: target.url, expectedPages: pageCount)
        return describe(target, pageCount: pageCount, includeText: false)
    }

    // MARK: - Merge

    nonisolated struct MergeSource: Sendable {
        let url: URL
        let title: String
    }

    nonisolated struct MergeOutcome: Sendable {
        let file: WrittenFile
        let protectionSourceTitle: String?
    }

    @discardableResult
    static func merge(
        _ documents: [Document],
        title: String,
        in context: ModelContext
    ) async throws -> (document: Document, protectionSourceTitle: String?) {
        guard !documents.isEmpty else { throw OpError.noSourceDocument }
        let sources = documents.map { MergeSource(url: $0.fileURL, title: $0.title) }
        let target = makeTarget()
        let outcome = try await runInBackground {
            try mergeFiles(sources, target: target)
        }
        return (register(outcome.file, title: title, in: context), outcome.protectionSourceTitle)
    }

    /// Appends every page of every source, in order.
    ///
    /// A source that can't be read, or a single page that can't be carried
    /// across, fails the whole merge. The previous version skipped such pages
    /// with `continue`, which produced a shorter file and still reported
    /// success.
    nonisolated static func mergeFiles(_ sources: [MergeSource], target: Target) throws -> MergeOutcome {
        let merged = PDFDocument()
        // Pages inserted without copying still belong to their source
        // document, so the sources must outlive the write.
        var keepAlive: [PDFDocument] = []
        var expected = 0
        var protection: PDFProtection?
        var protectionSourceTitle: String?
        let root = PDFOutline()
        merged.outlineRoot = root

        for source in sources {
            if Task.isCancelled { throw CancellationError() }
            guard let pdf = PDFDocument.opened(at: source.url) else {
                throw OpError.unreadableSource(source.title)
            }
            let found = try sourceProtection(of: pdf, at: source.url, requiring: .assemblePages)
            guard pdf.pageCount > 0 else { throw OpError.unreadableSource(source.title) }
            if protection == nil, found.isEncrypted {
                protection = found
                protectionSourceTitle = source.title
            }
            if keepAlive.isEmpty, let attributes = pdf.documentAttributes {
                merged.documentAttributes = attributes
            }

            let indices = Array(0..<pdf.pageCount)
            let map = try appendPages(of: pdf, indices: indices, to: merged)
            retargetLinks(on: indices.compactMap { map[$0] }, source: pdf, map: map)
            if let first = map[0] {
                let entry = PDFOutline()
                entry.label = source.title
                entry.destination = PDFDestination(
                    page: first,
                    at: CGPoint(x: 0, y: first.bounds(for: .cropBox).maxY)
                )
                root.insertChild(entry, at: root.numberOfChildren)
                if let sourceRoot = pdf.outlineRoot {
                    copyOutline(children: sourceRoot, source: pdf, map: map, into: entry)
                }
            }
            expected += pdf.pageCount
            keepAlive.append(pdf)

            guard merged.pageCount == expected else {
                throw OpError.incompleteOutput(expected: expected, written: merged.pageCount)
            }
        }

        try write(merged, to: target.url, protection: protection ?? .unprotected, expectedPages: expected)
        keepAlive.removeAll()
        return MergeOutcome(
            file: describe(target, pageCount: expected),
            protectionSourceTitle: protectionSourceTitle
        )
    }

    nonisolated private static func appendPages(
        of pdf: PDFDocument,
        indices: [Int],
        to output: PDFDocument
    ) throws -> [Int: PDFPage] {
        var map: [Int: PDFPage] = [:]
        for index in indices {
            if Task.isCancelled { throw CancellationError() }
            guard let page = pdf.page(at: index) else {
                throw OpError.incompleteOutput(expected: indices.count, written: map.count)
            }
            // `copy()` returns nil for some pages (seen with annotated
            // pages); the page itself can be inserted instead.
            let carried = (page.copy() as? PDFPage) ?? page
            output.insert(carried, at: output.pageCount)
            map[index] = carried
        }
        return map
    }

    nonisolated private static func goToDestination(of annotation: PDFAnnotation) -> PDFDestination? {
        annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination
    }

    nonisolated private static func mappedPage(
        for destination: PDFDestination,
        in source: PDFDocument,
        map: [Int: PDFPage]
    ) -> PDFPage? {
        guard let page = destination.page else { return nil }
        let index = source.index(for: page)
        if index != NSNotFound, let mapped = map[index] { return mapped }
        return map.values.first { $0 === page }
    }

    nonisolated private static func retargetLinks(
        on pages: [PDFPage],
        source: PDFDocument,
        map: [Int: PDFPage]
    ) {
        for page in pages {
            for annotation in page.annotations where annotation.type == "Link" {
                guard let destination = goToDestination(of: annotation) else { continue }
                guard let target = mappedPage(for: destination, in: source, map: map) else {
                    page.removeAnnotation(annotation)
                    continue
                }
                let moved = PDFDestination(page: target, at: destination.point)
                if annotation.destination != nil {
                    annotation.destination = moved
                } else {
                    annotation.action = PDFActionGoTo(destination: moved)
                }
            }
        }
    }

    nonisolated private static func copyOutline(
        children item: PDFOutline,
        source: PDFDocument,
        map: [Int: PDFPage],
        into parent: PDFOutline
    ) {
        for childIndex in 0..<item.numberOfChildren {
            guard let child = item.child(at: childIndex) else { continue }
            let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
            if let destination, let page = mappedPage(for: destination, in: source, map: map) {
                let copy = PDFOutline()
                copy.label = child.label
                copy.destination = PDFDestination(page: page, at: destination.point)
                copy.isOpen = child.isOpen
                parent.insertChild(copy, at: parent.numberOfChildren)
                copyOutline(children: child, source: source, map: map, into: copy)
            } else {
                copyOutline(children: child, source: source, map: map, into: parent)
            }
        }
    }

    nonisolated private static func assemble(_ pdf: PDFDocument, indices: [Int]) throws -> PDFDocument {
        let part = PDFDocument()
        let map = try appendPages(of: pdf, indices: indices, to: part)
        retargetLinks(on: indices.compactMap { map[$0] }, source: pdf, map: map)
        if let attributes = pdf.documentAttributes {
            part.documentAttributes = attributes
        }
        if let sourceRoot = pdf.outlineRoot {
            let root = PDFOutline()
            part.outlineRoot = root
            copyOutline(children: sourceRoot, source: pdf, map: map, into: root)
            if root.numberOfChildren == 0 { part.outlineRoot = nil }
        }
        return part
    }

    // MARK: - Compress

    nonisolated struct CompressionOutcome: Sendable {
        let file: WrittenFile
        /// The preset that was actually applied. Lower than the one asked for
        /// when the requested preset would not have made the file smaller.
        let used: CompressionQuality
        let originalSize: Int64
    }

    /// Rasterises each page at the chosen DPI and embeds it back as a JPEG.
    ///
    /// Before the full pass, a handful of pages are measured to predict the
    /// output size. A document that can't shrink (text-only PDFs) is turned
    /// away in about a second instead of after rasterising every page, and
    /// when the requested preset wouldn't help but a smaller one would, the
    /// smaller one is used and reported back.
    @discardableResult
    static func compress(
        _ source: Document,
        quality: CompressionQuality,
        in context: ModelContext,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> (document: Document, used: CompressionQuality, originalSize: Int64) {
        let sourceURL = source.fileURL
        let title = source.title
        let target = makeTarget()
        let outcome = try await runInBackground {
            try compressFile(source: sourceURL, quality: quality, target: target, progress: progress)
        }
        let document = register(outcome.file, title: "\(title) (Compressed)", in: context)
        return (document, outcome.used, outcome.originalSize)
    }

    nonisolated static func compressFile(
        source: URL,
        quality: CompressionQuality,
        target: Target,
        progress: @escaping @Sendable (Double) -> Void
    ) throws -> CompressionOutcome {
        guard let pdf = PDFDocument.opened(at: source) else { throw OpError.noSourceDocument }
        let protection = try sourceProtection(of: pdf, at: source, requiring: .modifyContent)
        let total = pdf.pageCount
        guard total > 0 else { throw OpError.noSourceDocument }
        let originalSize = max(fileSize(at: source), 1)

        // The requested preset first, then every smaller one.
        let descending: [CompressionQuality] = [.high, .medium, .low]
        let startIndex = descending.firstIndex(of: quality) ?? 0
        let candidates = Array(descending[startIndex...])

        // 1. Predict. Stop at the first preset expected to save at least 5%.
        let sample = sampleIndices(pageCount: total)
        var firstViable: Int?
        for (offset, candidate) in candidates.enumerated() {
            if Task.isCancelled { throw CancellationError() }
            var bytes = 0
            var measured = 0
            for index in sample {
                autoreleasepool {
                    if let page = pdf.page(at: index), let data = jpegData(for: page, quality: candidate) {
                        bytes += data.count
                        measured += 1
                    }
                }
            }
            guard measured > 0 else { continue }
            let perPage = Double(bytes) / Double(measured)
            // ~1.5 KB of PDF structure per page on top of the image stream.
            let estimate = perPage * Double(total) + Double(total) * 1_500
            if estimate < Double(originalSize) * 0.95 {
                firstViable = offset
                break
            }
        }
        guard let firstViable else { throw OpError.compressionDidNotShrink }

        // 2. Full pass. If the prediction was optimistic, fall through to the
        // next smaller preset rather than giving up.
        for candidate in candidates[firstViable...] {
            let scratch = scratchURL()
            try rasterise(pdf, quality: candidate, to: scratch, progress: progress)
            let size = fileSize(at: scratch)
            if size > 0, size < originalSize {
                try place(scratch, at: target.url, protection: protection, expectedPages: total)
                return CompressionOutcome(
                    file: describe(target, pageCount: total, includeText: false),
                    used: candidate,
                    originalSize: originalSize
                )
            }
            try? FileManager.default.removeItem(at: scratch)
        }
        throw OpError.compressionDidNotShrink
    }

    /// Up to five page indices spread evenly through the document.
    nonisolated private static func sampleIndices(pageCount: Int) -> [Int] {
        guard pageCount > 5 else { return Array(0..<pageCount) }
        var indices: [Int] = []
        for step in 0..<5 {
            let index = step * (pageCount - 1) / 4
            if indices.last != index { indices.append(index) }
        }
        return indices
    }

    /// Longest edge, in pixels, of a rasterised page. A poster-size page at
    /// 200 DPI would otherwise ask for a bitmap of several hundred megabytes.
    nonisolated private static let maxRasterEdge: CGFloat = 6_000

    nonisolated private static func jpegData(for page: PDFPage, quality: CompressionQuality) -> Data? {
        let box = page.displaySize(for: .cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        var scale = quality.dpi / 72.0
        let longest = max(box.width, box.height) * scale
        if longest > maxRasterEdge { scale *= maxRasterEdge / longest }
        let imageSize = CGSize(
            width: max((box.width * scale).rounded(.up), 1),
            height: max((box.height * scale).rounded(.up), 1)
        )
        // Scale 1: the default format uses the screen scale, which made
        // "72 DPI" really 216 DPI on a 3x phone.
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: imageSize, format: format).image { imgCtx in
            let cg = imgCtx.cgContext
            cg.setFillColor(UIColor.white.cgColor)
            cg.fill(CGRect(origin: .zero, size: imageSize))
            cg.translateBy(x: 0, y: imageSize.height)
            cg.scaleBy(x: scale, y: -scale)
            page.drawUpright(in: cg, box: .cropBox)
        }
        return image.jpegData(compressionQuality: quality.jpegQuality)
    }

    /// Uses Core Graphics' PDF context (rather than `UIGraphicsPDFRenderer`)
    /// so each page image is stored as its JPEG bytes. One page is in memory
    /// at a time: the autorelease pool is drained per page, which is what
    /// keeps a 300-page book from exhausting memory.
    nonisolated private static func rasterise(
        _ pdf: PDFDocument,
        quality: CompressionQuality,
        to url: URL,
        progress: @Sendable (Double) -> Void
    ) throws {
        guard let firstPage = pdf.page(at: 0) else { throw OpError.noSourceDocument }
        var initialMediaBox = CGRect(origin: .zero, size: firstPage.displaySize(for: .cropBox))
        guard let cgContext = CGContext(url as CFURL, mediaBox: &initialMediaBox, nil) else {
            throw OpError.writeFailed
        }
        let total = pdf.pageCount
        for index in 0..<total {
            if Task.isCancelled {
                cgContext.closePDF()
                try? FileManager.default.removeItem(at: url)
                throw CancellationError()
            }
            autoreleasepool {
                guard let page = pdf.page(at: index) else { return }
                var pageMediaBox = CGRect(origin: .zero, size: page.displaySize(for: .cropBox))
                let mediaBoxData = NSData(bytes: &pageMediaBox, length: MemoryLayout<CGRect>.size)
                let pageInfo: [String: Any] = [
                    kCGPDFContextMediaBox as String: mediaBoxData
                ]
                cgContext.beginPDFPage(pageInfo as CFDictionary)
                // A CGImage backed by the JPEG bytes is stored verbatim, with
                // no decode and re-encode.
                if let jpeg = jpegData(for: page, quality: quality),
                   let provider = CGDataProvider(data: jpeg as CFData),
                   let image = CGImage(
                        jpegDataProviderSource: provider,
                        decode: nil,
                        shouldInterpolate: true,
                        intent: .defaultIntent
                   ) {
                    cgContext.draw(image, in: pageMediaBox)
                }
                cgContext.endPDFPage()
            }
            progress(Double(index + 1) / Double(total))
        }
        cgContext.closePDF()
    }

    // MARK: - Watermark and page numbers

    nonisolated enum Overlay: Sendable {
        case watermark(text: String, opacity: CGFloat)
        case pageNumbers(PageNumberStyle)
    }

    nonisolated struct PageNumberStyle: Sendable {
        nonisolated enum Format: String, CaseIterable, Identifiable, Sendable {
            case slashTotal, number, pageNumber, numberOfTotal, pageNumberOfTotal

            var id: Self { self }

            var label: String {
                switch self {
                case .slashTotal: String(localized: "1 / N")
                case .number: String(localized: "1")
                case .pageNumber: String(localized: "Page 1")
                case .numberOfTotal: String(localized: "1 of N")
                case .pageNumberOfTotal: String(localized: "Page 1 of N")
                }
            }

            func text(_ number: Int, last: Int) -> String {
                switch self {
                case .slashTotal: "\(number) / \(last)"
                case .number: "\(number)"
                case .pageNumber: String(localized: "Page \(number)")
                case .numberOfTotal: String(localized: "\(number) of \(last)")
                case .pageNumberOfTotal: String(localized: "Page \(number) of \(last)")
                }
            }
        }

        nonisolated enum Position: String, CaseIterable, Identifiable, Sendable {
            case bottomRight, bottomCenter, bottomLeft, topRight, topCenter, topLeft

            var id: Self { self }

            var label: String {
                switch self {
                case .bottomRight: String(localized: "Bottom right")
                case .bottomCenter: String(localized: "Bottom centre")
                case .bottomLeft: String(localized: "Bottom left")
                case .topRight: String(localized: "Top right")
                case .topCenter: String(localized: "Top centre")
                case .topLeft: String(localized: "Top left")
                }
            }

            var isTop: Bool {
                self == .topRight || self == .topCenter || self == .topLeft
            }
        }

        var startNumber = 1
        var format: Format = .slashTotal
        var position: Position = .bottomRight
    }

    /// Adds a diagonal text watermark to every page. Pages are re-rendered
    /// into a fresh PDF, so original annotations and form fields are flattened.
    @discardableResult
    static func watermark(
        _ source: Document,
        text: String,
        opacity: CGFloat,
        in context: ModelContext
    ) async throws -> Document {
        try await overlay(source, .watermark(text: text, opacity: opacity), titleSuffix: "(Watermarked)", in: context)
    }

    /// Adds a page number to each page, by default "N / Total" in the
    /// bottom-right.
    @discardableResult
    static func addPageNumbers(
        _ source: Document,
        style: PageNumberStyle = PageNumberStyle(),
        in context: ModelContext
    ) async throws -> Document {
        try await overlay(source, .pageNumbers(style), titleSuffix: "(Numbered)", in: context)
    }

    private static func overlay(
        _ source: Document,
        _ overlay: Overlay,
        titleSuffix: String,
        in context: ModelContext
    ) async throws -> Document {
        let sourceURL = source.fileURL
        let title = source.title
        let target = makeTarget()
        let written = try await runInBackground {
            try overlayFile(source: sourceURL, overlay: overlay, target: target)
        }
        return register(written, title: "\(title) \(titleSuffix)", in: context)
    }

    /// Re-renders each page into a new PDF and draws the overlay on top,
    /// after restoring UIKit-style coordinates.
    nonisolated static func overlayFile(source: URL, overlay: Overlay, target: Target) throws -> WrittenFile {
        guard
            let pdf = PDFDocument.opened(at: source),
            let firstPage = pdf.page(at: 0)
        else {
            throw OpError.noSourceDocument
        }
        let protection = try sourceProtection(of: pdf, at: source, requiring: .modifyContent)

        let totalPages = pdf.pageCount
        let scratch = scratchURL()
        var cancelled = false
        do {
            let firstBounds = uprightBounds(of: firstPage)
            try UIGraphicsPDFRenderer(bounds: firstBounds).writePDF(to: scratch) { ctx in
                for index in 0..<totalPages {
                    if Task.isCancelled {
                        cancelled = true
                        return
                    }
                    autoreleasepool {
                        guard let page = pdf.page(at: index) else { return }
                        let pageBounds = uprightBounds(of: page)
                        ctx.beginPage(withBounds: pageBounds, pageInfo: [:])

                        let cgContext = ctx.cgContext
                        // PDF coordinates are bottom-up; the renderer's
                        // context is top-down. Flip while drawing the page.
                        cgContext.saveGState()
                        cgContext.translateBy(x: 0, y: pageBounds.height)
                        cgContext.scaleBy(x: 1, y: -1)
                        page.drawUpright(in: cgContext, box: .cropBox)
                        cgContext.restoreGState()

                        switch overlay {
                        case .watermark(let text, let opacity):
                            drawWatermark(text: text, opacity: opacity, in: pageBounds)
                        case .pageNumbers(let style):
                            let label = style.format.text(
                                style.startNumber + index,
                                last: style.startNumber + totalPages - 1
                            )
                            drawPageNumber(label, position: style.position, in: pageBounds)
                        }
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw OpError.writeFailed
        }
        if cancelled {
            try? FileManager.default.removeItem(at: scratch)
            throw CancellationError()
        }
        try place(scratch, at: target.url, protection: protection, expectedPages: totalPages)
        return describe(target, pageCount: totalPages)
    }

    nonisolated private static func uprightBounds(of page: PDFPage) -> CGRect {
        let size = page.displaySize(for: .cropBox)
        return CGRect(x: 0, y: 0, width: max(size.width, 1), height: max(size.height, 1))
    }

    nonisolated private static func drawWatermark(text: String, opacity: CGFloat, in pageRect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        // Fixed colours: dynamic system colours resolve against the current
        // trait collection, which is dark-mode aware and would draw a
        // near-white watermark on a white page.
        var fontSize = max(min(pageRect.width, pageRect.height) * 0.12, 24)
        let diagonal = (pageRect.width * pageRect.width + pageRect.height * pageRect.height).squareRoot()
        func attributed(_ size: CGFloat) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [
                .font: UIFont.boldSystemFont(ofSize: size),
                .foregroundColor: UIColor(white: 0.5, alpha: opacity),
            ])
        }
        // A long watermark must still fit along the diagonal instead of
        // running off both corners.
        var string = attributed(fontSize)
        var size = string.size()
        if size.width > diagonal * 0.85, size.width > 0 {
            fontSize = max(fontSize * (diagonal * 0.85) / size.width, 8)
            string = attributed(fontSize)
            size = string.size()
        }

        context.saveGState()
        context.translateBy(x: pageRect.midX, y: pageRect.midY)
        context.rotate(by: -.pi / 4)
        string.draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2))
        context.restoreGState()
    }

    nonisolated private static func drawPageNumber(
        _ label: String,
        position: PageNumberStyle.Position,
        in pageRect: CGRect
    ) {
        let shortSide = min(pageRect.width, pageRect.height)
        guard shortSide >= 36 else { return }
        // `UIColor.label` is white in dark mode, which made page numbers
        // invisible on white pages when the tool ran on a dark-mode device.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: min(max(shortSide * 0.018, 4), 48), weight: .medium),
            .foregroundColor: UIColor.black.withAlphaComponent(0.7),
        ]
        let attributed = NSAttributedString(string: label, attributes: attributes)
        let size = attributed.size()
        let margin = shortSide * 0.04
        let x: CGFloat
        switch position {
        case .bottomLeft, .topLeft: x = pageRect.minX + margin
        case .bottomCenter, .topCenter: x = pageRect.midX - size.width / 2
        case .bottomRight, .topRight: x = pageRect.maxX - size.width - margin
        }
        let y = position.isTop ? pageRect.minY + margin : pageRect.maxY - size.height - margin
        attributed.draw(at: CGPoint(x: x, y: y))
    }

    // MARK: - Split and extract

    /// Splits `source` into pages 1...`splitAfter` and the rest.
    @discardableResult
    static func split(
        _ source: Document,
        atPage splitAfter: Int,
        in context: ModelContext
    ) async throws -> (firstPart: Document, secondPart: Document) {
        let sourceURL = source.fileURL
        let title = source.title
        let firstTarget = makeTarget()
        let secondTarget = makeTarget()
        let parts = try await runInBackground { () throws -> [WrittenFile] in
            guard let pdf = PDFDocument.opened(at: sourceURL) else { throw OpError.noSourceDocument }
            let protection = try sourceProtection(of: pdf, at: sourceURL, requiring: .assemblePages)
            guard splitAfter > 0, splitAfter < pdf.pageCount else { throw OpError.invalidSplitPoint }
            let first = try extractFile(from: pdf, pages: 0...(splitAfter - 1), target: firstTarget, protection: protection)
            do {
                let second = try extractFile(
                    from: pdf,
                    pages: splitAfter...(pdf.pageCount - 1),
                    target: secondTarget,
                    protection: protection
                )
                return [first, second]
            } catch {
                // Never leave half a split behind.
                try? FileManager.default.removeItem(at: firstTarget.url)
                throw error
            }
        }
        let firstDoc = register(parts[0], title: "\(title) (Part 1)", in: context)
        let secondDoc = register(parts[1], title: "\(title) (Part 2)", in: context)
        return (firstDoc, secondDoc)
    }

    @discardableResult
    static func split(
        _ source: Document,
        every pagesPerPart: Int,
        in context: ModelContext
    ) async throws -> [Document] {
        guard pagesPerPart >= 1 else { throw OpError.invalidSplitPoint }
        let sourceURL = source.fileURL
        let title = source.title
        let directory = DocumentStorage.pdfStorageDirectory
        let parts = try await runInBackground { () throws -> [WrittenFile] in
            guard let pdf = PDFDocument.opened(at: sourceURL) else { throw OpError.noSourceDocument }
            let protection = try sourceProtection(of: pdf, at: sourceURL, requiring: .assemblePages)
            let total = pdf.pageCount
            guard pagesPerPart < total else { throw OpError.invalidSplitPoint }
            var written: [WrittenFile] = []
            do {
                for start in stride(from: 0, to: total, by: pagesPerPart) {
                    let end = min(start + pagesPerPart, total) - 1
                    let id = UUID()
                    let filename = "\(id.uuidString).pdf"
                    let target = Target(id: id, filename: filename, url: directory.appending(path: filename))
                    written.append(try extractFile(from: pdf, pages: start...end, target: target, protection: protection))
                }
            } catch {
                for file in written {
                    try? FileManager.default.removeItem(at: directory.appending(path: file.filename))
                }
                throw error
            }
            return written
        }
        return parts.enumerated().map { offset, file in
            register(file, title: "\(title) (Part \(offset + 1))", in: context)
        }
    }

    /// Copies pages `first`...`last` (1-based, inclusive) into a new document.
    @discardableResult
    static func extractPages(
        _ source: Document,
        from first: Int,
        to last: Int,
        in context: ModelContext
    ) async throws -> Document {
        let sourceURL = source.fileURL
        let title = source.title
        let target = makeTarget()
        let written = try await runInBackground { () throws -> WrittenFile in
            guard let pdf = PDFDocument.opened(at: sourceURL) else { throw OpError.noSourceDocument }
            let protection = try sourceProtection(of: pdf, at: sourceURL, requiring: .assemblePages)
            guard first >= 1, last >= first, last <= pdf.pageCount else { throw OpError.invalidPageRange }
            return try extractFile(from: pdf, pages: (first - 1)...(last - 1), target: target, protection: protection)
        }
        let label = first == last ? "Page \(first)" : "Pages \(first)-\(last)"
        return register(written, title: "\(title) (\(label))", in: context)
    }

    nonisolated private static func extractFile(
        from pdf: PDFDocument,
        pages: ClosedRange<Int>,
        target: Target,
        protection: PDFProtection
    ) throws -> WrittenFile {
        let part = try assemble(pdf, indices: Array(pages))
        try write(part, to: target.url, protection: protection, expectedPages: pages.count)
        return describe(target, pageCount: pages.count)
    }

    // MARK: - Remove password

    /// Writes a decrypted copy of `source`, given its password.
    ///
    /// The copy is built page-by-page into a brand-new `PDFDocument` rather than
    /// re-saving the unlocked original. `PDFDocument.write(to:)` keeps the
    /// source's encryption dictionary, so the "unlocked" file it produces is
    /// still locked. Copying pages into a fresh document leaves the encryption
    /// behind for good.
    ///
    /// The original is left untouched, exactly like every other tool here.
    @discardableResult
    static func removePassword(
        _ source: Document,
        password: String,
        in context: ModelContext
    ) async throws -> Document {
        let sourceURL = source.fileURL
        let title = source.title
        let target = makeTarget()
        let outcome = try await runInBackground {
            try removePasswordFile(source: sourceURL, password: password, target: target)
        }
        // The user just proved they know the original's password; remember it so
        // the source opens without another prompt too.
        if outcome.sourceWasLocked {
            DocumentPasswordStore.store(password, for: sourceURL)
        }
        return register(outcome.file, title: "\(title) (Unlocked)", in: context)
    }

    nonisolated struct UnlockOutcome: Sendable {
        let file: WrittenFile
        let sourceWasLocked: Bool
    }

    nonisolated static func removePasswordFile(source: URL, password: String, target: Target) throws -> UnlockOutcome {
        guard let pdf = PDFDocument(url: source) else { throw OpError.noSourceDocument }
        guard pdf.isEncrypted else { throw OpError.notEncrypted }
        let wasLocked = pdf.isLocked
        if wasLocked {
            guard pdf.unlock(withPassword: password) else { throw OpError.incorrectPassword }
            if pdf.permissionsStatus != .owner, let secret = DocumentPasswordStore.ownerSecret(for: source) {
                _ = pdf.unlock(withPassword: secret.ownerPassword)
            }
            if pdf.permissionsStatus != .owner, !allowsEverything(pdf) {
                throw OpError.ownerPasswordRequired
            }
        } else {
            guard pdf.unlock(withPassword: password), pdf.permissionsStatus == .owner else {
                throw OpError.incorrectOwnerPassword
            }
        }

        let total = pdf.pageCount
        guard total > 0 else { throw OpError.noSourceDocument }
        // Carries the title/author/subject metadata, outline and internal
        // links across.
        let decrypted = try assemble(pdf, indices: Array(0..<total))

        try write(decrypted, to: target.url, expectedPages: total)
        // Make sure the protection really is gone before reporting success.
        guard let check = PDFDocument(url: target.url), !check.isEncrypted else {
            try? FileManager.default.removeItem(at: target.url)
            throw OpError.writeFailed
        }
        DocumentPasswordStore.remove(for: target.url)
        return UnlockOutcome(file: describe(target, pageCount: total), sourceWasLocked: wasLocked)
    }

    nonisolated private static func allowsEverything(_ pdf: PDFDocument) -> Bool {
        pdf.allowsPrinting && pdf.allowsCopying && pdf.allowsDocumentChanges
            && pdf.allowsDocumentAssembly && pdf.allowsContentAccessibility
            && pdf.allowsCommenting && pdf.allowsFormFieldEntry
    }

    /// True when `document` is encrypted, either needing a password to open or
    /// carrying owner restrictions. Used by the Remove Password tool to mark
    /// which library entries are worth picking.
    static func isPasswordProtected(_ document: Document) -> Bool {
        PDFDocument(url: document.fileURL)?.isEncrypted ?? false
    }
}
