import CoreTransferable
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// A Library PDF as it should leave the app: under its title.
///
/// Library files are stored as `<uuid>.pdf`. Sharing the file URL directly
/// handed that name to the share sheet, so whoever received the document saw
/// a random identifier instead of "Quarterly Report.pdf".
nonisolated struct NamedPDF: Transferable, Sendable {
    let url: URL
    let fileName: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { item in
            SentTransferredFile(item.url)
        }
        .suggestedFileName { $0.fileName }
    }

    /// A file name built from a document title, minus the characters file
    /// systems reject.
    static func fileName(for title: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var cleaned = title.components(separatedBy: illegal).joined(separator: " ")
        cleaned = cleaned
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if cleaned.isEmpty { cleaned = "Document" }
        cleaned = String(cleaned.prefix(120))
        return cleaned.lowercased().hasSuffix(".pdf") ? cleaned : cleaned + ".pdf"
    }
}

extension Document {
    /// What to hand to `ShareLink` for this document.
    var shareItem: NamedPDF {
        NamedPDF(url: fileURL, fileName: NamedPDF.fileName(for: title))
    }

    /// Preview shown at the top of the share sheet.
    var sharePreview: SharePreview<Never, Never> {
        SharePreview(title)
    }

    /// Page count for lists and pickers. A password-protected PDF can't report
    /// its pages until it has been unlocked, and "0 pages" made it look empty
    /// or broken.
    var pageCountLabel: String {
        if pageCount <= 0 { return String(localized: "Password protected") }
        return pageCount == 1 ? String(localized: "1 page") : String(localized: "\(pageCount) pages")
    }
}
