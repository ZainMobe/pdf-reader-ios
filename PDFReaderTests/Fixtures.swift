import Foundation

enum Fixtures {
    private final class Token {}

    static func url(_ name: String) throws -> URL {
        let bundle = Bundle(for: Token.self)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        guard let url = bundle.url(forResource: base, withExtension: ext) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return url
    }

    static func temporaryCopy(of name: String) throws -> URL {
        let source = try url(name)
        let directory = FileManager.default.temporaryDirectory.appending(path: "tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appending(path: "\(UUID().uuidString)-\(name)")
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    static func temporaryURL(_ ext: String = "pdf") -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
    }
}
