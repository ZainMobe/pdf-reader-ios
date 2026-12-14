import Foundation
import PDFKit
import SwiftData

extension PDFOperations {
    nonisolated enum FlattenError: LocalizedError {
        case nothingToFlatten
        var errorDescription: String? {
            switch self {
            case .nothingToFlatten: "This PDF has no annotations or form fields to flatten."
            }
        }
    }

    nonisolated struct FlattenOutcome: Sendable {
        let fileSize: Int64
        let pageCount: Int
        let thumbnailData: Data?
        let isEncrypted: Bool
    }

    /// Burns annotations (highlights, ink, signatures, stamps, notes) and
    /// filled form fields into the page content so they can't be moved or
    /// removed by another app. Text stays selectable; only the markup
    /// becomes part of the page. Produces a copy unless `replaceOriginal`.
    @discardableResult
    static func flatten(_ source: Document, replaceOriginal: Bool, in context: ModelContext) async throws -> Document {
        let sourceURL = source.fileURL
        let sourceTitle = source.title
        let text = source.ocrText ?? LockedTextStore.text(for: sourceURL)
        let isSigned = source.isSigned
        let target = makeTarget()

        let outcome = try await runInBackground {
            try flattenFile(source: sourceURL, target: target)
        }

        let document = Document(
            id: target.id,
            title: replaceOriginal ? sourceTitle : String(localized: "\(sourceTitle) (Flattened)"),
            filename: target.filename,
            fileSize: outcome.fileSize,
            pageCount: outcome.pageCount
        )
        if outcome.isEncrypted {
            if let text { LockedTextStore.store(text, for: target.url) }
        } else {
            document.ocrText = text
        }
        document.thumbnailData = outcome.thumbnailData
        document.isSigned = isSigned
        let sourceIsLive = source.modelContext != nil && !source.isDeleted
        if replaceOriginal, sourceIsLive {
            document.folder = source.folder
            document.tags = source.tags
            document.isFavorite = source.isFavorite
            document.isUnread = source.isUnread
            document.addedAt = source.addedAt
        }
        context.insert(document)
        if replaceOriginal, sourceIsLive {
            DocumentStorage.transferReadingState(from: source, to: document, in: context)
            DocumentStorage.delete(source, in: context)
        }
        return document
    }

    nonisolated static func flattenFile(source: URL, target: Target) throws -> FlattenOutcome {
        guard let pdf = PDFDocument.opened(at: source) else { throw OpError.noSourceDocument }
        let protection = try sourceProtection(of: pdf, at: source, requiring: .modifyContent)

        var annotationCount = 0
        for i in 0..<pdf.pageCount {
            annotationCount += pdf.page(at: i)?.annotations.count ?? 0
        }
        guard annotationCount > 0 else { throw FlattenError.nothingToFlatten }
        // Through a scratch file, so the Library never holds a half-written PDF.
        try write(pdf, to: target.url, protection: protection, options: [.burnInAnnotationsOption: true])

        return FlattenOutcome(
            fileSize: fileSize(at: target.url),
            pageCount: pdf.pageCount,
            thumbnailData: ThumbnailGenerator.persistableThumbnailData(at: target.url),
            isEncrypted: protection.isEncrypted
        )
    }
}
