import Foundation
import UIKit

nonisolated struct ScannedPages: Sendable {
    let directory: URL
    let pageURLs: [URL]

    var count: Int { pageURLs.count }
    var isEmpty: Bool { pageURLs.isEmpty }

    func discard() {
        try? FileManager.default.removeItem(at: directory)
    }

    static func makeDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "scan-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func writePage(_ image: UIImage, index: Int, in directory: URL) -> URL? {
        autoreleasepool {
            guard let data = image.jpegData(compressionQuality: 0.9) else { return nil }
            let url = directory.appending(path: String(format: "page-%04d.jpg", index))
            do {
                try data.write(to: url, options: [.atomic])
                return url
            } catch {
                return nil
            }
        }
    }

    static func write(_ images: [UIImage]) async -> ScannedPages {
        await Task.detached(priority: .userInitiated) { () -> ScannedPages in
            let directory = makeDirectory()
            var urls: [URL] = []
            for (index, image) in images.enumerated() {
                if let url = writePage(image, index: index, in: directory) {
                    urls.append(url)
                }
            }
            return ScannedPages(directory: directory, pageURLs: urls)
        }.value
    }
}
