import Foundation
import PDFKit
import SwiftData
import UIKit

/// Mutates a `PDFDocument` in memory for page-level edits — reorder, delete,
/// rotate — then writes the result back to disk on `save()`.
///
/// Holds a single in-memory `PDFDocument`; views observe `refreshToken` to
/// pick up changes after each mutation.
@MainActor
@Observable
final class PageEditor {
    enum EditError: Error, LocalizedError {
        case noPages
        case writeFailed
        case sourceEncrypted

        var errorDescription: String? {
            switch self {
            case .noPages: "A document must have at least one page."
            case .writeFailed: "Couldn't save edits to disk."
            case .sourceEncrypted: "This PDF is encrypted. Unlock it in the Reader first."
            }
        }
    }

    let originalURL: URL
    private let document: PDFDocument
    private(set) var refreshToken = UUID()
    let isEncrypted: Bool
    let protection: PDFProtection
    private(set) var movedCount = 0
    private(set) var deletedCount = 0
    private(set) var rotatedCount = 0
    private(set) var insertedCount = 0
    private(set) var isSaving = false
    @ObservationIgnored private var originalIndexes: [Int?]
    @ObservationIgnored private var scratchDocuments: [PDFDocument] = []

    init?(url: URL) {
        guard let pdf = PDFDocument.opened(at: url) else { return nil }
        self.originalURL = url
        self.document = pdf
        self.isEncrypted = pdf.isLocked
        self.protection = PDFProtection(document: pdf, url: url)
        self.originalIndexes = (0..<pdf.pageCount).map { Optional($0) }
    }

    var pageCount: Int { document.pageCount }

    var canEdit: Bool { protection.allows(.assemblePages) }

    var hasChanges: Bool { movedCount + deletedCount + rotatedCount + insertedCount > 0 }

    var pageIndexMap: [Int: Int] {
        var map: [Int: Int] = [:]
        for (newIndex, original) in originalIndexes.enumerated() {
            if let original, map[original] == nil { map[original] = newIndex }
        }
        return map
    }

    func page(at index: Int) -> PDFPage? { document.page(at: index) }

    func move(from source: Int, to destination: Int) {
        guard !isSaving, source != destination, let page = document.page(at: source) else { return }
        document.removePage(at: source)
        let adjustedDestination = destination > source ? destination - 1 : destination
        document.insert(page, at: adjustedDestination)
        if originalIndexes.indices.contains(source) {
            let moved = originalIndexes.remove(at: source)
            originalIndexes.insert(moved, at: min(adjustedDestination, originalIndexes.count))
        }
        movedCount += 1
        refreshToken = UUID()
    }

    func delete(at index: Int) {
        guard !isSaving, index < document.pageCount else { return }
        document.removePage(at: index)
        if originalIndexes.indices.contains(index) { originalIndexes.remove(at: index) }
        deletedCount += 1
        refreshToken = UUID()
    }

    func duplicate(at index: Int) {
        guard !isSaving, let page = document.page(at: index), let copy = page.copy() as? PDFPage else { return }
        insert(copy, at: index + 1)
    }

    func insertBlankPage(after index: Int) {
        guard !isSaving, let neighbour = document.page(at: index) else { return }
        let size = neighbour.displaySize(for: .cropBox)
        let bounds = CGRect(x: 0, y: 0, width: max(size.width, 1), height: max(size.height, 1))
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { ctx in
            ctx.beginPage()
            UIColor.white.setFill()
            ctx.fill(bounds)
        }
        guard let blankDocument = PDFDocument(data: data), let blank = blankDocument.page(at: 0) else { return }
        scratchDocuments.append(blankDocument)
        insert((blank.copy() as? PDFPage) ?? blank, at: index + 1)
    }

    private func insert(_ page: PDFPage, at index: Int) {
        let position = min(index, document.pageCount)
        document.insert(page, at: position)
        originalIndexes.insert(nil, at: min(position, originalIndexes.count))
        insertedCount += 1
        refreshToken = UUID()
    }

    func rotate(at index: Int) {
        guard !isSaving, let page = document.page(at: index) else { return }
        page.rotation = (page.rotation + 90) % 360
        rotatedCount += 1
        refreshToken = UUID()
    }

    func save() async throws {
        guard document.pageCount > 0 else { throw EditError.noPages }
        try protection.require(.assemblePages)
        isSaving = true
        defer { isSaving = false }

        let box = PageEditorDocumentBox(document: document)
        let url = originalURL
        let resolved = protection.resolvedForWriting()
        let success = await Task.detached(priority: .userInitiated) {
            PageEditor.replaceFile(at: url, with: box.document, options: resolved.writeOptions)
        }.value
        guard success else { throw EditError.writeFailed }
        resolved.persist(for: url)
    }

    func extract(pages indices: [Int], title: String, in context: ModelContext) async throws -> Document {
        try protection.require(.assemblePages)
        let output = PDFDocument()
        for index in indices.sorted() {
            guard let page = document.page(at: index), let copy = page.copy() as? PDFPage else {
                throw EditError.writeFailed
            }
            output.insert(copy, at: output.pageCount)
        }
        guard output.pageCount > 0 else { throw EditError.noPages }
        isSaving = true
        defer { isSaving = false }

        let box = PageEditorDocumentBox(document: output)
        let target = PDFOperations.makeTarget()
        let sourceProtection = self.protection
        let expected = output.pageCount
        let written = try await PDFOperations.runInBackground {
            try PDFOperations.write(box.document, to: target.url, protection: sourceProtection, expectedPages: expected)
            return PDFOperations.describe(target, pageCount: expected)
        }
        return PDFOperations.register(written, title: title, in: context)
    }

    nonisolated private static func replaceFile(
        at originalURL: URL,
        with document: PDFDocument,
        options writeOptions: [PDFDocumentWriteOption: Any]
    ) -> Bool {
        // Coordinate the write so any open Reader windows on this URL
        // pick up the change (via their NSFilePresenter) without racing
        // with a debounced annotation save.
        //
        // Write to a temp file first and swap it in: `PDFDocument.write(to:)`
        // streams straight onto the target, so a failure mid-write (disk
        // full, suspension) would leave the only copy truncated.
        let coordinator = NSFileCoordinator()
        var success = false
        var coordinationError: NSError?
        coordinator.coordinate(
            writingItemAt: originalURL,
            options: .forReplacing,
            error: &coordinationError
        ) { coordinatedURL in
            let temp = FileManager.default.temporaryDirectory
                .appending(path: "\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: temp) }
            let wrote = writeOptions.isEmpty
                ? document.write(to: temp)
                : document.write(to: temp, withOptions: writeOptions)
            guard wrote else { return }
            do {
                _ = try FileManager.default.replaceItemAt(coordinatedURL, withItemAt: temp)
                success = true
            } catch {
                success = false
            }
        }

        return success && coordinationError == nil
    }
}

private nonisolated struct PageEditorDocumentBox: @unchecked Sendable {
    let document: PDFDocument
}
