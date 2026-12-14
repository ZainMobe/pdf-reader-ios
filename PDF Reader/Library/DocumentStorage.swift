import Foundation
import PDFKit
import SwiftData

/// On-disk location for imported PDF copies and the entry point for importing files.
///
/// Storage prefers the app's iCloud Drive ubiquity container so PDFs sync
/// across the user's devices and surface in the Files app under
/// `iCloud Drive › PDF Editor`. When iCloud is unavailable (user signed out,
/// container provisioning failed) it falls back to device-local Application
/// Support so the app still works.
///
/// `pdfStorageDirectory` is intentionally cheap and main-thread safe: it
/// returns a cached local fallback until `bootstrapStorage()` finishes
/// resolving the iCloud container on a background thread. Apple's
/// `url(forUbiquityContainerIdentifier:)` blocks the calling thread during
/// first-launch provisioning, so we never invoke it from the main thread.
enum DocumentStorage {
    nonisolated private static let ubiquityContainerIdentifier = "iCloud.com.wappltd.PDF-Reader"

    /// Always-available local fallback. Resolved eagerly because
    /// `FileManager.urls(for:in:)` is cheap and doesn't touch iCloud.
    nonisolated static let localPDFDirectory: URL = makeLocalPDFDirectory()

    private static let stateLock = NSLock()
    nonisolated(unsafe) private static var resolvedICloudDirectory: URL?
    private static var bootstrapTask: Task<Void, Never>?
    static private(set) var isStorageReady = false

    /// Active directory for PDF reads and writes. Returns iCloud once
    /// bootstrap has resolved the ubiquity container, otherwise the local
    /// fallback. Cheap to call from any thread.
    static var pdfStorageDirectory: URL {
        stateLock.lock()
        defer { stateLock.unlock() }
        return resolvedICloudDirectory ?? localPDFDirectory
    }

    static func fileURL(for filename: String) -> URL {
        let icloud = stateLock.withLock { resolvedICloudDirectory }
        guard let icloud else { return localPDFDirectory.appending(path: filename) }
        let primary = icloud.appending(path: filename)
        if !FileManager.default.fileExists(atPath: primary.path) {
            let local = localPDFDirectory.appending(path: filename)
            if FileManager.default.fileExists(atPath: local.path) { return local }
        }
        return primary
    }

    nonisolated static func isLocallyAvailable(_ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        if let values = try? url.resourceValues(forKeys: keys), values.isUbiquitousItem == true {
            let status = values.ubiquitousItemDownloadingStatus
            return status == .current || status == .downloaded
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// True when PDFs are being written to iCloud Drive. UI can surface
    /// this so users know whether their library propagates across devices.
    static var isUsingICloud: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return resolvedICloudDirectory != nil
    }

    /// Resolves the iCloud container on a background thread, publishes it
    /// as the active directory, and migrates any pre-iCloud local PDFs into
    /// it. Idempotent; only the first call does work, and every caller
    /// waits until that work has finished. Must be called once at app
    /// startup before any iCloud-aware UI runs.
    static func bootstrapStorage() async {
        if let bootstrapTask {
            await bootstrapTask.value
            return
        }
        let task = Task {
            await resolveStorage()
            isStorageReady = true
        }
        bootstrapTask = task
        await task.value
    }

    private static func resolveStorage() async {
        // The identity-token probe is cheap; the container URL resolution is
        // not. Both are off the main thread for safety.
        let icloud = await Task.detached(priority: .userInitiated) { () -> URL? in
            guard FileManager.default.ubiquityIdentityToken != nil else { return nil }
            return resolveICloudDirectoryBlocking()
        }.value

        guard let icloud else { return }

        // Switch storage to iCloud first so any imports that happen during
        // migration land in iCloud directly. Migration sweeps anything left
        // behind in the local fallback.
        stateLock.withLock {
            resolvedICloudDirectory = icloud
        }

        await Task.detached(priority: .utility) {
            migrateLocalPDFsIntoICloud(icloudDirectory: icloud)
        }.value
    }

    enum ImportError: Error, LocalizedError {
        case copyFailed(underlying: any Error)
        case notReadable

        var errorDescription: String? {
            switch self {
            case .copyFailed(let error): "Couldn't copy PDF: \(error.localizedDescription)"
            case .notReadable: "This file isn't a readable PDF. It may be damaged, or it may be a different kind of file."
            }
        }
    }

    /// Deletes the SwiftData record, removes the underlying PDF file from
    /// `pdfStorageDirectory`, and cascades to any bookmarks referencing the
    /// document. Call this instead of `context.delete(_:)` directly so
    /// storage and metadata don't drift apart over time.
    static func delete(_ document: Document, in context: ModelContext) {
        let url = document.fileURL
        let documentID = document.id

        let bookmarkDescriptor = FetchDescriptor<Bookmark>(
            predicate: #Predicate { $0.documentID == documentID }
        )
        if let bookmarks = try? context.fetch(bookmarkDescriptor) {
            for bookmark in bookmarks {
                context.delete(bookmark)
            }
        }

        context.delete(document)
        try? FileManager.default.removeItem(at: url)
        // Don't leave the document's password behind in the Keychain.
        DocumentPasswordStore.remove(for: url)
        LockedTextStore.remove(for: url)
    }

    /// Moves per-document reading state (bookmarks, last page, last opened)
    /// from `source` to `replacement`. Used by tools that "replace the
    /// original" with a new record; without this, `delete(_:in:)` cascades
    /// the bookmarks away and the book reopens on page 1.
    static func transferReadingState(from source: Document, to replacement: Document, in context: ModelContext) {
        let sourceID = source.id
        let descriptor = FetchDescriptor<Bookmark>(predicate: #Predicate { $0.documentID == sourceID })
        if let bookmarks = try? context.fetch(descriptor) {
            for bookmark in bookmarks where bookmark.pageIndex < max(replacement.pageCount, 1) {
                bookmark.documentID = replacement.id
            }
        }
        replacement.lastPageIndex = min(source.lastPageIndex, max(0, replacement.pageCount - 1))
        replacement.lastOpenedAt = source.lastOpenedAt

        let sourceURL = source.fileURL
        let replacementURL = replacement.fileURL
        guard PDFDocument(url: replacementURL)?.isEncrypted == true else { return }
        if !DocumentPasswordStore.hasPassword(for: replacementURL),
           DocumentPasswordStore.ownerSecret(for: replacementURL) == nil {
            DocumentPasswordStore.moveSecrets(from: sourceURL, to: replacementURL)
        }
        if LockedTextStore.text(for: replacementURL) == nil,
           let text = replacement.ocrText ?? source.ocrText ?? LockedTextStore.text(for: sourceURL),
           !text.isEmpty {
            LockedTextStore.store(text, for: replacementURL)
        }
        replacement.ocrText = nil
    }

    /// Copies the file at `sourceURL` into the app's PDF storage and inserts a
    /// `Document` record into `context`. Returns the inserted document, or the
    /// existing one when the same file is already in the Library.
    @discardableResult
    static func importPDF(from sourceURL: URL, into context: ModelContext) throws -> Document {
        let didStart = sourceURL.startAccessingSecurityScopedResource()
        defer { if didStart { sourceURL.stopAccessingSecurityScopedResource() } }

        guard PDFDocument(url: sourceURL) != nil else { throw ImportError.notReadable }
        if let duplicate = existingLocalDuplicate(of: sourceURL, in: context) {
            return duplicate
        }

        let id = UUID()
        let filename = "\(id.uuidString).pdf"
        let destinationURL = pdfStorageDirectory.appending(path: filename)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        } catch {
            throw ImportError.copyFailed(underlying: error)
        }

        let fileSize = (try? FileManager.default
            .attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? 0
        let pdfDocument = PDFDocument.opened(at: destinationURL)
        let pageCount = pdfDocument?.pageCount ?? 0
        let title = sanitizedTitle(sourceURL.deletingPathExtension().lastPathComponent)

        let document = Document(
            id: id,
            title: title,
            filename: filename,
            fileSize: fileSize,
            pageCount: pageCount
        )

        context.insert(document)
        indexInBackground(document)
        return document
    }

    /// Fills in a new document's searchable text and persisted first-page
    /// thumbnail on a background thread.
    ///
    /// Both used to run inline during import. `PDFDocument.string` walks every
    /// page, so adding a 300-page book blocked the main thread for the best
    /// part of a second or more (the red hang indicator in the QA recording).
    /// Scanned PDFs already carry `ocrText` from the OCR pipeline and are
    /// left alone.
    static func indexInBackground(_ document: Document) {
        let url = document.fileURL
        let id = document.id
        Task {
            let result = await Task.detached(priority: .utility) { () -> (extraction: SearchableTextBackfill.TextExtraction, thumbnail: Data?) in
                (SearchableTextBackfill.extract(at: url), ThumbnailGenerator.persistableThumbnailData(at: url))
            }.value
            // The document may have been deleted while this was running.
            guard document.modelContext != nil, !document.isDeleted else { return }
            SearchableTextBackfill.apply(result.extraction, to: document, url: url)
            if let thumbnail = result.thumbnail {
                document.thumbnailData = thumbnail
                ThumbnailCache.shared.invalidate(id)
            }
        }
    }

    /// Forces iCloud to materialize the file at `url` if it's only a
    /// placeholder. No-op when the file is already local or when storage
    /// is not backed by iCloud. Caller can `await` to be sure subsequent
    /// reads succeed; the wait is capped so the UI never hangs forever.
    static func ensureDownloaded(at url: URL) async {
        let keys: Set<URLResourceKey> = [.ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey]
        guard
            let values = try? url.resourceValues(forKeys: keys),
            values.isUbiquitousItem == true,
            values.ubiquitousItemDownloadingStatus != .current
        else { return }

        try? FileManager.default.startDownloadingUbiquitousItem(at: url)

        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
            let refreshed = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if refreshed?.ubiquitousItemDownloadingStatus == .current { return }
        }
    }

    nonisolated private static func resolveICloudDirectoryBlocking() -> URL? {
        guard let container = FileManager.default.url(
            forUbiquityContainerIdentifier: ubiquityContainerIdentifier
        ) else { return nil }

        // Files app surfaces the contents of `Documents/` inside the
        // ubiquity container as the visible iCloud Drive folder for the
        // app. We use a `PDFs/` subdirectory to keep the managed library
        // distinct from anything the user may add manually.
        let pdfDir = container
            .appending(path: "Documents", directoryHint: .isDirectory)
            .appending(path: "PDFs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: pdfDir, withIntermediateDirectories: true)
        return pdfDir
    }

    nonisolated private static func makeLocalPDFDirectory() -> URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
        let pdfDir = appSupport.appending(path: "PDFs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: pdfDir, withIntermediateDirectories: true)
        return pdfDir
    }

    /// Sweeps any PDFs sitting in the device-local fallback into iCloud.
    /// Idempotent: re-running just no-ops once the local directory is empty.
    nonisolated private static func migrateLocalPDFsIntoICloud(icloudDirectory: URL) {
        let local = localPDFDirectory
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: local,
            includingPropertiesForKeys: nil
        )) ?? []

        for source in contents where source.pathExtension.lowercased() == "pdf" {
            let destination = icloudDirectory.appending(path: source.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: source)
                continue
            }
            // `setUbiquitous` atomically promotes the local file into iCloud.
            // If it fails (e.g. the file is open elsewhere) we fall back to a
            // copy so the document at least syncs, even if a stale local copy
            // is left behind.
            do {
                try FileManager.default.setUbiquitous(true, itemAt: source, destinationURL: destination)
            } catch {
                try? FileManager.default.copyItem(at: source, to: destination)
            }
        }
    }
}

/// One-shot backfill that indexes embedded PDF text for any document whose
/// `ocrText` is still `nil`. Runs lazily from the Library so older imports
/// (and documents synced in from other devices) become searchable without a
/// migration.
@MainActor
enum SearchableTextBackfill {
    private static var didRun = false
    private static let attemptsKey = "library.textIndexAttempts"

    nonisolated struct TextExtraction: Sendable {
        var text: String?
        var isEncrypted: Bool
        var isLocked: Bool
        var isReadable: Bool
    }

    static func runIfNeeded(in context: ModelContext) async {
        guard !didRun else { return }
        didRun = true

        await LockedTextMigration.runIfNeeded(in: context)

        let descriptor = FetchDescriptor<Document>(
            predicate: #Predicate { $0.ocrText == nil }
        )
        guard let pending = try? context.fetch(descriptor), !pending.isEmpty else { return }

        var attempted = attemptedKeys()
        for document in pending {
            if Task.isCancelled { break }
            let key = attemptKey(for: document)
            if attempted.contains(key) { continue }
            let url = document.fileURL
            await DocumentStorage.ensureDownloaded(at: url)
            guard DocumentStorage.isLocallyAvailable(url) else { continue }
            let extraction = await Task.detached(priority: .utility) {
                extract(at: url)
            }.value
            guard document.modelContext != nil, !document.isDeleted else { continue }
            if store(extraction, in: document, url: url) {
                attempted.insert(key)
            }
            await Task.yield()
        }
        UserDefaults.standard.set(Array(attempted), forKey: attemptsKey)
    }

    static func apply(_ extraction: TextExtraction, to document: Document, url: URL) {
        guard store(extraction, in: document, url: url) else { return }
        var attempted = attemptedKeys()
        attempted.insert(attemptKey(for: document))
        UserDefaults.standard.set(Array(attempted), forKey: attemptsKey)
    }

    private static func store(_ extraction: TextExtraction, in document: Document, url: URL) -> Bool {
        if extraction.isEncrypted {
            if let existing = document.ocrText {
                if !existing.isEmpty, LockedTextStore.text(for: url) == nil {
                    LockedTextStore.store(existing, for: url)
                }
                document.ocrText = nil
            }
            guard let text = extraction.text else { return !extraction.isLocked }
            LockedTextStore.store(text, for: url)
            return true
        }
        if let text = extraction.text {
            if document.ocrText == nil { document.ocrText = text }
            return false
        }
        return true
    }

    private static func attemptKey(for document: Document) -> String {
        "\(document.id.uuidString)-\(document.fileSize)"
    }

    private static func attemptedKeys() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: attemptsKey) ?? [])
    }

    nonisolated static func extract(at url: URL) -> TextExtraction {
        guard let pdf = PDFDocument.opened(at: url) else {
            return TextExtraction(text: nil, isEncrypted: false, isLocked: false, isReadable: false)
        }
        let encrypted = pdf.isEncrypted
        guard !pdf.isLocked else {
            return TextExtraction(text: nil, isEncrypted: encrypted, isLocked: true, isReadable: true)
        }
        var text: String?
        if let body = pdf.string, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = body
        }
        return TextExtraction(text: text, isEncrypted: encrypted, isLocked: false, isReadable: true)
    }
}

@MainActor
enum LockedTextMigration {
    private static let doneKey = "library.lockedTextMigration.v1"

    static func runIfNeeded(in context: ModelContext) async {
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }
        let descriptor = FetchDescriptor<Document>(
            predicate: #Predicate { $0.ocrText != nil }
        )
        guard let candidates = try? context.fetch(descriptor) else { return }

        var complete = true
        for document in candidates {
            if Task.isCancelled { return }
            let url = document.fileURL
            let encrypted = await Task.detached(priority: .utility) { () -> Bool? in
                guard DocumentStorage.isLocallyAvailable(url) else { return nil }
                return PDFDocument(url: url)?.isEncrypted ?? false
            }.value
            guard let encrypted else {
                complete = false
                continue
            }
            guard encrypted, document.modelContext != nil, !document.isDeleted else { continue }
            if let text = document.ocrText, !text.isEmpty, LockedTextStore.text(for: url) == nil {
                LockedTextStore.store(text, for: url)
            }
            document.ocrText = nil
        }
        try? context.save()
        if complete {
            UserDefaults.standard.set(true, forKey: doneKey)
        }
    }
}

/// One-shot backfill that snapshots a first-page thumbnail into
/// `Document.thumbnailData` for any document whose thumbnail hasn't been
/// persisted yet. Without this, the Library has to crack open the PDF on
/// every launch — which fails offline and for iCloud-placeholder files.
@MainActor
enum ThumbnailBackfill {
    private static var didRun = false

    static func runIfNeeded(in context: ModelContext) async {
        guard !didRun else { return }
        didRun = true

        let descriptor = FetchDescriptor<Document>(
            predicate: #Predicate { $0.thumbnailData == nil }
        )
        guard let pending = try? context.fetch(descriptor), !pending.isEmpty else { return }

        for document in pending {
            if Task.isCancelled { return }
            let url = document.fileURL
            await DocumentStorage.ensureDownloaded(at: url)
            let data = await Task.detached(priority: .utility) {
                ThumbnailGenerator.persistableThumbnailData(at: url)
            }.value
            if let data {
                document.thumbnailData = data
            }
            await Task.yield()
        }
    }
}
