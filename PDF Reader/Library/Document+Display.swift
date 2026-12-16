import Foundation

extension Document {
    var lastActivity: Date {
        lastOpenedAt ?? addedAt
    }

    var readingProgress: Double {
        guard pageCount > 0 else { return 0 }
        return Double(min(lastPageIndex + 1, pageCount)) / Double(pageCount)
    }

    var currentPageNumber: Int {
        min(lastPageIndex + 1, max(pageCount, 1))
    }

    var metadataLabel: String {
        let when = lastActivity.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        return "\(pageCountLabel) · \(when)"
    }
}
