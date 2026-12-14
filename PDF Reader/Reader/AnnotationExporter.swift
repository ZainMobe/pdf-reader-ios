import Foundation
import PDFKit

/// Builds a Markdown export of a document's annotations and writes it to a
/// temporary file. Returns the file URL so the caller can present a share
/// sheet over it.
enum AnnotationExporter {
    nonisolated enum ExportError: LocalizedError {
        case unreadable

        var errorDescription: String? {
            String(localized: "This PDF couldn't be read to collect its annotations.")
        }
    }

    static func export(_ document: Document) throws -> URL {
        guard let pdf = PDFDocument.opened(at: document.fileURL), !pdf.isLocked else { throw ExportError.unreadable }
        let allowsCopy = PDFProtection(document: pdf, url: document.fileURL).allows(.copyText)

        var markdown = "# \(escaped(document.title))\n\n"
        markdown += "_Annotations exported on \(Date.now.formatted(date: .long, time: .shortened))._\n\n"

        var hasContent = false
        for pageIndex in 0..<pdf.pageCount {
            guard let page = pdf.page(at: pageIndex) else { continue }
            let listable = page.annotations.filter { isListable($0) }
            guard !listable.isEmpty else { continue }

            hasContent = true
            markdown += "## Page \(pageIndex + 1)\n\n"
            for annotation in listable {
                let type = annotation.type ?? ""
                let label = annotationLabel(for: type)
                let content = text(of: annotation, type: type, on: page, allowsCopy: allowsCopy)
                if content.isEmpty {
                    markdown += "- \(label)\n"
                } else {
                    markdown += "- \(label) \(listItemBody(content))\n"
                }
            }
            markdown += "\n"
        }

        if !hasContent {
            markdown += "_This document doesn't have any annotations yet._\n"
        }

        let url = FileManager.default.temporaryDirectory.appending(path: filename(for: document.title))
        try markdown.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func text(of annotation: PDFAnnotation, type: String, on page: PDFPage, allowsCopy: Bool) -> String {
        let contents = (annotation.contents ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch type {
        case "Highlight", "Underline", "StrikeOut":
            guard allowsCopy else { return "" }
            let underlying = page.selection(for: annotation.bounds)?.string?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return underlying.isEmpty ? contents : underlying
        default:
            return contents.isEmpty ? String(localized: "(empty note)") : contents
        }
    }

    private static func listItemBody(_ content: String) -> String {
        content
            .components(separatedBy: .newlines)
            .map(escaped)
            .joined(separator: "\n  ")
    }

    private static func escaped(_ text: String) -> String {
        let special: Set<Character> = ["\\", "`", "*", "_", "[", "]", "#", "|", "<", ">", "~"]
        var result = ""
        for character in text {
            if special.contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    private static func filename(for title: String) -> String {
        let suffix = " — Annotations.md"
        let maxBytes = 200
        var base = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "Document" }
        while !base.isEmpty, (base + suffix).utf8.count > maxBytes {
            base.removeLast()
        }
        return base + suffix
    }

    private static func isListable(_ annotation: PDFAnnotation) -> Bool {
        guard let type = annotation.type else { return false }
        return ["Highlight", "Underline", "StrikeOut", "FreeText", "Text"].contains(type)
    }

    private static func annotationLabel(for type: String) -> String {
        switch type {
        case "Highlight": "**Highlight:**"
        case "Underline": "**Underline:**"
        case "StrikeOut": "**Strikethrough:**"
        case "FreeText": "**Text:**"
        case "Text": "**Note:**"
        default: "**Annotation:**"
        }
    }
}

/// Convenience wrapper that makes a `URL` `Identifiable` so it can drive a
/// `.sheet(item:)` presentation cleanly.
struct ExportedFile: Identifiable {
    let id = UUID()
    let url: URL
}
