import Foundation
import PDFKit
import SwiftData

extension DocumentStorage {
    /// Moves an already-generated PDF at `tempURL` into managed storage and
    /// inserts a `Document` for it. Used for PDFs the app produced itself
    /// (image conversions, shared-inbox batches, tool outputs) where the
    /// source file is disposable and a copy would be wasted work.
    ///
    /// Falls back to copy + delete when a cross-volume move isn't possible
    /// (e.g. tmp on the device, storage in the iCloud container).
    @discardableResult
    static func adoptGeneratedPDF(
        at tempURL: URL,
        title: String,
        into context: ModelContext
    ) throws -> Document {
        let id = UUID()
        let filename = "\(id.uuidString).pdf"
        let destinationURL = pdfStorageDirectory.appending(path: filename)

        do {
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        } catch {
            do {
                try FileManager.default.copyItem(at: tempURL, to: destinationURL)
                try? FileManager.default.removeItem(at: tempURL)
            } catch {
                throw ImportError.copyFailed(underlying: error)
            }
        }

        let fileSize = (try? FileManager.default
            .attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? 0
        let pdfDocument = PDFDocument.opened(at: destinationURL)

        let document = Document(
            id: id,
            title: sanitizedTitle(title),
            filename: filename,
            fileSize: fileSize,
            pageCount: pdfDocument?.pageCount ?? 0
        )
        context.insert(document)
        // Text indexing and the thumbnail are filled in off the main thread.
        indexInBackground(document)
        return document
    }

    /// Normalises a filename-derived title: trims, collapses whitespace,
    /// strips characters that render badly, caps length, never empty.
    nonisolated static func sanitizedTitle(_ raw: String, fallback: String = "Document") -> String {
        var s = raw
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        s = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if s.count > 120 { s = String(s.prefix(120)).trimmingCharacters(in: .whitespaces) }
        return s.isEmpty ? fallback : s
    }

    /// Finds a document in the Library whose on-disk bytes are identical to
    /// the file at `url`. Cheap: only documents with the same byte size are
    /// compared, the comparison short-circuits on the first difference, and
    /// candidates that aren't downloaded to this device are skipped rather
    /// than waited for. Returns nil when the file is new or the comparison
    /// can't be made in about two seconds.
    @MainActor
    static func existingDuplicate(of url: URL, in context: ModelContext) async -> Document? {
        let candidates = duplicateCandidates(of: url, in: context)
        guard !candidates.isEmpty else { return nil }

        let deadline = Date().addingTimeInterval(2)
        for candidate in candidates {
            if Date() >= deadline { break }
            let candidateURL = candidate.fileURL
            guard isLocallyAvailable(candidateURL) else { continue }
            let same = await Task.detached(priority: .userInitiated) {
                FileManager.default.contentsEqual(atPath: url.path, andPath: candidateURL.path)
            }.value
            if same { return candidate }
        }
        return nil
    }

    @MainActor
    static func existingLocalDuplicate(of url: URL, in context: ModelContext) -> Document? {
        let deadline = Date().addingTimeInterval(2)
        for candidate in duplicateCandidates(of: url, in: context) {
            if Date() >= deadline { break }
            let candidateURL = candidate.fileURL
            guard isLocallyAvailable(candidateURL) else { continue }
            if FileManager.default.contentsEqual(atPath: url.path, andPath: candidateURL.path) {
                return candidate
            }
        }
        return nil
    }

    @MainActor
    private static func duplicateCandidates(of url: URL, in context: ModelContext) -> [Document] {
        guard let size = (try? FileManager.default
            .attributesOfItem(atPath: url.path)[.size] as? Int64), size > 0 else { return [] }
        let descriptor = FetchDescriptor<Document>(predicate: #Predicate { $0.fileSize == size })
        return (try? context.fetch(descriptor)) ?? []
    }

    @MainActor
    @discardableResult
    static func duplicate(_ source: Document, in context: ModelContext) async throws -> Document {
        let sourceURL = source.fileURL
        await ensureDownloaded(at: sourceURL)

        let id = UUID()
        let filename = "\(id.uuidString).pdf"
        let destinationURL = pdfStorageDirectory.appending(path: filename)
        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            }.value
        } catch {
            throw ImportError.copyFailed(underlying: error)
        }

        DocumentPasswordStore.moveSecrets(from: sourceURL, to: destinationURL)
        if let lockedText = LockedTextStore.text(for: sourceURL) {
            LockedTextStore.store(lockedText, for: destinationURL)
        }

        let copy = Document(
            id: id,
            title: sanitizedTitle(String(localized: "\(source.title) copy")),
            filename: filename,
            fileSize: source.fileSize,
            pageCount: source.pageCount
        )
        context.insert(copy)
        copy.thumbnailData = source.thumbnailData
        copy.ocrText = source.ocrText
        copy.isSigned = source.isSigned
        copy.folder = source.folder
        copy.tags = source.tags ?? []
        try? context.save()
        return copy
    }

    @MainActor
    @discardableResult
    static func adoptOrphanedFiles(in context: ModelContext) async -> Int {
        let known = Set(((try? context.fetch(FetchDescriptor<Document>())) ?? []).map(\.filename))
        let directory = pdfStorageDirectory
        let fallbackTitle = String(localized: "Recovered Document")
        let found = await Task.detached(priority: .utility) { () -> [(filename: String, title: String, size: Int64, pages: Int)] in
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            var result: [(filename: String, title: String, size: Int64, pages: Int)] = []
            for file in files where file.pathExtension.lowercased() == "pdf" && !known.contains(file.lastPathComponent) {
                guard let pdf = PDFDocument.opened(at: file) else { continue }
                let rawTitle = pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? ""
                let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
                result.append((file.lastPathComponent, sanitizedTitle(rawTitle, fallback: fallbackTitle), size, pdf.pageCount))
            }
            return result
        }.value

        for item in found {
            let id = UUID(uuidString: (item.filename as NSString).deletingPathExtension) ?? UUID()
            let document = Document(id: id, title: item.title, filename: item.filename, fileSize: item.size, pageCount: item.pages)
            context.insert(document)
            indexInBackground(document)
        }
        if !found.isEmpty { try? context.save() }
        return found.count
    }
}
