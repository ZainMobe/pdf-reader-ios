import Foundation
import PDFKit
import SwiftData
import UIKit

/// Converts an array of scanned page images into a single PDF, runs Vision OCR
/// for searchable text, draws the OCR'd glyphs as an *invisible* layer
/// underneath the page image, and inserts a `Document` record.
///
/// The invisible layer is what makes the output a true "searchable image PDF" —
/// PDFKit's `findString` and `pdf.string` both pick up the text even though
/// nothing is rendered visually.
enum ScanToPDF {
    nonisolated enum ScanError: Error, LocalizedError {
        case writeFailed
        case noPages

        var errorDescription: String? {
            switch self {
            case .writeFailed: String(localized: "Couldn't save the scanned PDF.")
            case .noPages: String(localized: "No pages were captured.")
            }
        }
    }

    @discardableResult
    static func createDocument(
        from images: [UIImage],
        in context: ModelContext,
        title: String = String(localized: "Scan")
    ) async throws -> Document {
        guard !images.isEmpty else { throw ScanError.noPages }
        let pages = await ScannedPages.write(images)
        return try await createDocument(from: pages, in: context, title: title)
    }

    /// Builds the PDF from page images saved on disk, one page at a time:
    /// each page is decoded (downsampled), recognised and released before
    /// the next, and the PDF is streamed to disk. The scanned page files are
    /// deleted when this returns, including when the task is cancelled.
    @discardableResult
    static func createDocument(
        from pages: ScannedPages,
        in context: ModelContext,
        title: String = String(localized: "Scan")
    ) async throws -> Document {
        defer { pages.discard() }
        guard !pages.isEmpty else { throw ScanError.noPages }

        var sourcePages: [ImagesToPDF.Page] = []
        for url in pages.pageURLs {
            try Task.checkCancellation()
            let boxes = await Task.detached(priority: .userInitiated) { () -> [OCRPipeline.RecognizedTextBox] in
                autoreleasepool {
                    guard let cgImage = ImagesToPDF.renderedImage(for: ImagesToPDF.Page(url: url))?.cgImage else { return [] }
                    return OCRPipeline.recognizeBoxes(in: cgImage)
                }
            }.value
            sourcePages.append(ImagesToPDF.Page(url: url, ocrBoxes: boxes))
        }
        try Task.checkCancellation()

        let id = UUID()
        let filename = "\(id.uuidString).pdf"
        let destinationURL = DocumentStorage.pdfStorageDirectory.appending(path: filename)
        let renderedURL = pages.directory.appending(path: filename)

        // Pages are sized in points via the shared `ImagesToPDF` layout
        // (longest edge 792 pt) rather than the camera's pixel dimensions,
        // and each bitmap is capped and embedded as JPEG.
        let options = ImagesToPDF.Options(pageSize: .fitImage, jpegQuality: 0.8)
        let renderPages = sourcePages
        let pageCount: Int
        do {
            pageCount = try await Task.detached(priority: .userInitiated) { () throws -> Int in
                try ImagesToPDF.write(pages: renderPages, to: renderedURL, options: options)
            }.value
        } catch {
            throw ScanError.writeFailed
        }
        try Task.checkCancellation()
        try coordinatedMove(from: renderedURL, to: destinationURL)

        let fileSize = (try? FileManager.default
            .attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? 0
        let dateLabel = Date.now.formatted(date: .abbreviated, time: .shortened)

        let aggregateText = sourcePages
            .map { ($0.ocrBoxes ?? []).map(\.string).joined(separator: "\n") }
            .joined(separator: "\n\n")

        let document = Document(
            id: id,
            title: String(localized: "\(title) · \(dateLabel)"),
            filename: filename,
            fileSize: fileSize,
            pageCount: pageCount
        )
        document.ocrText = aggregateText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : aggregateText
        document.thumbnailData = await Task.detached(priority: .utility) {
            ThumbnailGenerator.persistableThumbnailData(at: destinationURL)
        }.value
        context.insert(document)
        return document
    }

    /// Moves the finished PDF into library storage through a file
    /// coordinator, since the library may live in the iCloud container.
    nonisolated private static func coordinatedMove(from source: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var moveError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: destination,
            options: .forReplacing,
            error: &coordinationError
        ) { url in
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                try FileManager.default.moveItem(at: source, to: url)
            } catch {
                moveError = error
            }
        }
        if coordinationError != nil || moveError != nil {
            try? FileManager.default.removeItem(at: source)
            throw ScanError.writeFailed
        }
    }
}
