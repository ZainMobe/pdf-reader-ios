import Foundation
import PDFKit
import SwiftData

extension PDFOperations {
    nonisolated struct ProtectRequest: Sendable {
        var userPassword: String
        var ownerPassword: String?
        /// Bitmask of `PDFAccessPermissions` raw values.
        var permissions: UInt
        var replaceOriginal: Bool
        var rememberPassword: Bool
    }

    nonisolated enum ProtectError: LocalizedError {
        case alreadyProtected
        case emptyPassword
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .alreadyProtected: "This PDF already has a password. Remove it first, or open it once so the password is remembered, then try again."
            case .emptyPassword: "Enter a password."
            case .writeFailed: "The protected PDF couldn't be written."
            }
        }
    }

    /// Encrypts `source` with the given passwords and permissions.
    ///
    /// Writes a new file (PDFKit re-encrypts on write), inserts a `Document`
    /// for it and, when requested, removes the original and moves its
    /// folder, tags and favourite state across so the Library looks
    /// unchanged apart from the lock.
    @discardableResult
    static func protect(_ source: Document, request: ProtectRequest, in context: ModelContext) async throws -> Document {
        guard !request.userPassword.isEmpty else { throw ProtectError.emptyPassword }
        let sourceURL = source.fileURL
        let sourceTitle = source.title
        let pageCount = source.pageCount
        let thumbnailData = source.thumbnailData
        let text = source.ocrText ?? LockedTextStore.text(for: sourceURL)
        let isSigned = source.isSigned
        let target = makeTarget()

        let size = try await runInBackground {
            try protectFile(source: sourceURL, request: request, target: target)
        }

        let document = Document(
            id: target.id,
            title: request.replaceOriginal ? sourceTitle : "\(sourceTitle) (Protected)",
            filename: target.filename,
            fileSize: size,
            pageCount: pageCount
        )
        document.thumbnailData = thumbnailData
        if let text { LockedTextStore.store(text, for: target.url) }
        document.isSigned = isSigned
        let sourceIsLive = source.modelContext != nil && !source.isDeleted
        if request.replaceOriginal, sourceIsLive {
            document.folder = source.folder
            document.tags = source.tags
            document.isFavorite = source.isFavorite
            document.isUnread = source.isUnread
            document.addedAt = source.addedAt
        }
        context.insert(document)

        if request.rememberPassword {
            DocumentPasswordStore.store(request.userPassword, for: target.url)
        }

        if request.replaceOriginal, sourceIsLive {
            DocumentStorage.transferReadingState(from: source, to: document, in: context)
            DocumentStorage.delete(source, in: context)
        }
        return document
    }

    nonisolated static func protectFile(source: URL, request: ProtectRequest, target: Target) throws -> Int64 {
        guard let pdf = PDFDocument.opened(at: source) else { throw OpError.noSourceDocument }
        if pdf.isLocked { throw ProtectError.alreadyProtected }
        let existing = PDFProtection(document: pdf, url: source)
        if existing.isRestricted, !existing.hasOwnerRights { throw ProtectError.alreadyProtected }

        let separateOwner = request.ownerPassword.flatMap { $0.isEmpty ? nil : $0 }
        let restricted = request.permissions != PDFProtection.allPermissions
        let ownerPassword = separateOwner ?? (restricted ? UUID().uuidString : request.userPassword)
        let options: [PDFDocumentWriteOption: Any] = [
            .userPasswordOption: request.userPassword,
            .ownerPasswordOption: ownerPassword,
            .accessPermissionsOption: NSNumber(value: request.permissions),
        ]

        // Through a scratch file, so the Library never holds a half-written PDF.
        do {
            try write(pdf, to: target.url, options: options)
        } catch {
            throw ProtectError.writeFailed
        }

        // Verify the file really is locked before touching the original.
        guard let check = PDFDocument(url: target.url), check.isLocked else {
            try? FileManager.default.removeItem(at: target.url)
            throw ProtectError.writeFailed
        }

        if separateOwner != nil || restricted {
            DocumentPasswordStore.storeOwnerSecret(
                .init(ownerPassword: ownerPassword, permissions: request.permissions),
                for: target.url
            )
        }
        return fileSize(at: target.url)
    }
}
