import Foundation
import SwiftyDropbox

/// Async/await wrapper around the SwiftyDropbox callback API for the
/// operations we actually use: listing folders, downloading PDFs, and
/// uploading from a local file URL.
enum DropboxService {
    enum DBXError: LocalizedError {
        case notSignedIn
        case requestFailed(String)
        case fileMissing

        var errorDescription: String? {
            switch self {
            case .notSignedIn: String(localized: "You're not signed in to Dropbox.")
            case .requestFailed(let msg): msg
            case .fileMissing: String(localized: "Couldn't read the file from Dropbox.")
            }
        }
    }

    /// A single entry inside a Dropbox folder. Includes everything the
    /// browser sheet needs without leaking SwiftyDropbox metadata types.
    struct Entry: Identifiable, Hashable {
        let id: String
        let name: String
        let path: String
        let isFolder: Bool
        let size: Int64?
        let modified: Date?
    }

    /// Lists immediate children of `path`. Pass `""` for the user's root.
    @MainActor
    static func listFolder(at path: String) async throws -> [Entry] {
        guard let client = DropboxAuthManager.shared.client else {
            throw DBXError.notSignedIn
        }
        return try await withCheckedThrowingContinuation { continuation in
            client.files.listFolder(path: path).response { result, error in
                if let error {
                    continuation.resume(throwing: DBXError.requestFailed(error.description))
                    return
                }
                let entries = (result?.entries ?? []).compactMap(Self.entry(from:))
                continuation.resume(returning: entries)
            }
        }
    }

    /// Downloads a Dropbox file into its own temporary folder, keeping the
    /// file's Dropbox name so an import takes its title from it. Call
    /// `removeDownload(_:)` once the file has been imported.
    @MainActor
    static func download(path: String) async throws -> URL {
        guard let client = DropboxAuthManager.shared.client else {
            throw DBXError.notSignedIn
        }
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "dropbox-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appending(path: localFileName(forDropboxPath: path))
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                client.files.download(path: path, overwrite: true, destination: destination).response { result, error in
                    if let error {
                        continuation.resume(throwing: DBXError.requestFailed(error.description))
                    } else if result == nil {
                        continuation.resume(throwing: DBXError.fileMissing)
                    } else {
                        continuation.resume()
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        guard FileManager.default.fileExists(atPath: destination.path) else {
            try? FileManager.default.removeItem(at: folder)
            throw DBXError.fileMissing
        }
        return destination
    }

    static func removeDownload(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix("dropbox-") else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.removeItem(at: folder)
    }

    private static func localFileName(forDropboxPath path: String) -> String {
        let original = (path as NSString).lastPathComponent
        let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        var cleaned = original
            .components(separatedBy: invalid)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = String(localized: "Untitled") }
        if (cleaned as NSString).pathExtension.lowercased() != "pdf" {
            cleaned += ".pdf"
        }
        return cleaned
    }

    private static let singleUploadLimit: UInt64 = 140 * 1024 * 1024
    private static let chunkSize = 8 * 1024 * 1024

    /// Uploads `localURL` to `path` on Dropbox, replacing any existing file.
    /// Streams from disk; files over 140 MB go through an upload session in
    /// 8 MB chunks. Used by the manual library backup flow.
    @MainActor
    static func upload(localURL: URL, to path: String) async throws {
        guard let client = DropboxAuthManager.shared.client else {
            throw DBXError.notSignedIn
        }
        let size = (try FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        if size > singleUploadLimit {
            try await uploadInSession(client: client, localURL: localURL, to: path)
            return
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            client.files.upload(path: path, mode: .overwrite, input: localURL).response { _, error in
                if let error {
                    continuation.resume(throwing: DBXError.requestFailed(error.description))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    @MainActor
    private static func uploadInSession(client: DropboxClient, localURL: URL, to path: String) async throws {
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }

        let first = try handle.read(upToCount: chunkSize) ?? Data()
        let sessionID: String = try await withCheckedThrowingContinuation { continuation in
            client.files.uploadSessionStart(input: first).response { result, error in
                if let error {
                    continuation.resume(throwing: DBXError.requestFailed(error.description))
                } else if let result {
                    continuation.resume(returning: result.sessionId)
                } else {
                    continuation.resume(throwing: DBXError.fileMissing)
                }
            }
        }
        var offset = UInt64(first.count)

        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            let cursor = Files.UploadSessionCursor(sessionId: sessionID, offset: offset)
            if chunk.count < chunkSize {
                let commit = Files.CommitInfo(path: path, mode: .overwrite)
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    client.files.uploadSessionFinish(cursor: cursor, commit: commit, input: chunk).response { _, error in
                        if let error {
                            continuation.resume(throwing: DBXError.requestFailed(error.description))
                        } else {
                            continuation.resume()
                        }
                    }
                }
                return
            }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                client.files.uploadSessionAppendV2(cursor: cursor, input: chunk).response { _, error in
                    if let error {
                        continuation.resume(throwing: DBXError.requestFailed(error.description))
                    } else {
                        continuation.resume()
                    }
                }
            }
            offset += UInt64(chunk.count)
        }
    }

    private static func entry(from metadata: Files.Metadata) -> Entry? {
        if let folder = metadata as? Files.FolderMetadata {
            return Entry(
                id: folder.id,
                name: folder.name,
                path: folder.pathLower ?? folder.pathDisplay ?? folder.name,
                isFolder: true,
                size: nil,
                modified: nil
            )
        }
        if let file = metadata as? Files.FileMetadata {
            // Only surface PDFs in the picker — the rest are noise here.
            guard file.name.lowercased().hasSuffix(".pdf") else { return nil }
            return Entry(
                id: file.id,
                name: file.name,
                path: file.pathLower ?? file.pathDisplay ?? file.name,
                isFolder: false,
                size: Int64(file.size),
                modified: file.serverModified
            )
        }
        return nil
    }
}
