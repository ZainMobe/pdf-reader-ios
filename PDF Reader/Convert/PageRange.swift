import Foundation

/// Parses user-typed page ranges like "1-3, 5, 8-" against a page count.
/// Pages are 1-based in the input and 0-based in the result.
enum PageRange {
    enum ParseError: LocalizedError {
        case empty
        case invalid(String)
        case outOfRange(Int, Int)

        var errorDescription: String? {
            switch self {
            case .empty: String(localized: "Enter at least one page.")
            case .invalid(let token): String(localized: "\u{201C}\(token)\u{201D} isn't a valid page or range.")
            case .outOfRange(let page, let max): String(localized: "Page \(page) doesn't exist. This document has ^[\(max) page](inflect: true).")
            }
        }
    }

    /// Returns sorted, de-duplicated zero-based page indices.
    static func parse(_ text: String, pageCount: Int) throws -> [Int] {
        let cleaned = normalized(text)
        guard !cleaned.isEmpty else { throw ParseError.empty }
        var result = Set<Int>()
        for token in cleaned.split(separator: ",").map(String.init) where !token.isEmpty {
            let parts = token.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            switch parts.count {
            case 1:
                guard let p = number(parts[0]) else { throw ParseError.invalid(token) }
                try check(p, pageCount)
                result.insert(p - 1)
            case 2:
                let startText = parts[0], endText = parts[1]
                let start = startText.isEmpty ? 1 : number(startText)
                let end = endText.isEmpty ? pageCount : number(endText)
                guard let first = start, let second = end else { throw ParseError.invalid(token) }
                let s = min(first, second), e = max(first, second)
                try check(s, pageCount)
                try check(e, pageCount)
                for p in s...e { result.insert(p - 1) }
            default:
                throw ParseError.invalid(token)
            }
        }
        guard !result.isEmpty else { throw ParseError.empty }
        return result.sorted()
    }

    private static let dashes: Set<Character> = ["\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2212}"]

    private static func normalized(_ text: String) -> String {
        var output = ""
        for character in text {
            if character.isWhitespace { continue }
            if dashes.contains(character) {
                output.append("-")
            } else if character == "\u{060C}" {
                output.append(",")
            } else if character.unicodeScalars.count == 1,
                      character.unicodeScalars.first?.properties.numericType == .decimal,
                      let value = character.wholeNumberValue {
                output.append(String(value))
            } else {
                output.append(character)
            }
        }
        return output
    }

    private static func number(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    private static func check(_ page: Int, _ count: Int) throws {
        guard page >= 1, page <= count else { throw ParseError.outOfRange(page, count) }
    }

    /// Human summary for a selection, e.g. "Pages 1-3, 5".
    static func describe(_ indices: [Int]) -> String {
        guard !indices.isEmpty else { return String(localized: "No pages") }
        var parts: [String] = []
        var start = indices[0], prev = indices[0]
        for i in indices.dropFirst() {
            if i == prev + 1 { prev = i; continue }
            parts.append(start == prev ? "\(start + 1)" : "\(start + 1)-\(prev + 1)")
            start = i; prev = i
        }
        parts.append(start == prev ? "\(start + 1)" : "\(start + 1)-\(prev + 1)")
        let list = parts.joined(separator: ", ")
        return indices.count == 1 ? String(localized: "Page \(list)") : String(localized: "Pages \(list)")
    }
}
