import Foundation
import PDFKit
import SwiftData

extension PDFOperations {
    enum FlattenError: LocalizedError {
        case nothingToFlatten
        var errorDescription: String? {
            switch self {
            case .nothingToFlatten: "This PDF has no annotations or form fields to flatten."
            }
        }
    }

    /// Burns annotations (highlights, ink, signatures, stamps, notes) and
    /// filled form fields into the page content so they can't be moved or
    /// removed by another app. Text stays selectable; only the markup
    /// becomes part of the page. Produces a copy unless `replaceOriginal`.
    @discardableResult
    static func flatten(_ source: Document, replaceOriginal: Bool, in context: ModelContext) throws -> Document {
        guard let pdf = PDFDocument.opened(at: source.fileURL) else { throw OpError.noSourceDocument }
        try ensureUnlocked(pdf)

        var annotationCount = 0
        var links: [(pageIndex: Int, annotation: PDFAnnotation)] = []
        for i in 0..<pdf.pageCount {
            guard let page = pdf.page(at: i) else { continue }
            for annotation in page.annotations {
                switch annotation.type {
                case "Link": links.append((i, annotation))
                case "Popup": break
                default: annotationCount += 1
                }
            }
        }
        guard annotationCount > 0 else { throw FlattenError.nothingToFlatten }
        for link in links {
            pdf.page(at: link.pageIndex)?.removeAnnotation(link.annotation)
        }

        let newID = UUID()
        let filename = "\(newID.uuidString).pdf"
        let url = DocumentStorage.pdfStorageDirectory.appending(path: filename)

        var options: [PDFDocumentWriteOption: Any] = [.burnInAnnotationsOption: true]
        if let password = DocumentPasswordStore.password(for: source.fileURL) {
            options[.userPasswordOption] = password
            options[.ownerPasswordOption] = password
        }
        // Through a scratch file, so the Library never holds a half-written PDF.
        try write(pdf, to: url, options: options)
        restoreLinks(links, from: pdf, into: url, password: DocumentPasswordStore.password(for: source.fileURL), options: options)

        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let document = Document(
            id: newID,
            title: replaceOriginal ? source.title : "\(source.title) (Flattened)",
            filename: filename,
            fileSize: size,
            pageCount: pdf.pageCount
        )
        document.ocrText = source.ocrText
        document.thumbnailData = ThumbnailGenerator.persistableThumbnailData(at: url)
        document.isSigned = source.isSigned
        if replaceOriginal {
            document.folder = source.folder
            document.tags = source.tags
            document.isFavorite = source.isFavorite
            document.isUnread = source.isUnread
            document.addedAt = source.addedAt
        }
        context.insert(document)
        if let password = DocumentPasswordStore.password(for: source.fileURL) {
            DocumentPasswordStore.store(password, for: url)
        }
        if replaceOriginal {
            DocumentStorage.transferReadingState(from: source, to: document, in: context)
            DocumentStorage.delete(source, in: context)
        }
        return document
    }

    private static func restoreLinks(
        _ links: [(pageIndex: Int, annotation: PDFAnnotation)],
        from source: PDFDocument,
        into url: URL,
        password: String?,
        options: [PDFDocumentWriteOption: Any]
    ) {
        guard !links.isEmpty, let output = PDFDocument(url: url) else { return }
        if output.isLocked, let password { _ = output.unlock(withPassword: password) }
        guard !output.isLocked else { return }
        for link in links {
            guard let page = output.page(at: link.pageIndex) else { continue }
            let copy = PDFAnnotation(bounds: link.annotation.bounds, forType: .link, withProperties: nil)
            if let url = link.annotation.url ?? (link.annotation.action as? PDFActionURL)?.url {
                copy.url = url
            } else if let destination = link.annotation.destination ?? (link.annotation.action as? PDFActionGoTo)?.destination,
                      let targetPage = destination.page,
                      case let index = source.index(for: targetPage), index >= 0,
                      let mapped = output.page(at: index) {
                copy.destination = PDFDestination(page: mapped, at: destination.point)
            } else {
                continue
            }
            page.addAnnotation(copy)
        }
        var rewrite = options
        rewrite.removeValue(forKey: .burnInAnnotationsOption)
        let scratch = scratchURL()
        let wrote = rewrite.isEmpty ? output.write(to: scratch) : output.write(to: scratch, withOptions: rewrite)
        guard wrote, (try? FileManager.default.replaceItemAt(url, withItemAt: scratch)) != nil else {
            try? FileManager.default.removeItem(at: scratch)
            return
        }
    }
}
