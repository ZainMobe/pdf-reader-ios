import NaturalLanguage
import SwiftUI

/// Renders the light Markdown that AI answers come back in: headings,
/// bullet and numbered lists, and inline bold, italic and code.
///
/// SwiftUI's `Text(String)` shows Markdown source as-is, so summaries and
/// answers used to appear with their asterisks and pound signs visible
/// ("**Links:**"). This view is deliberately forgiving: it is fed partial text
/// while a reply streams in, and anything it can't parse is shown as written.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
            ForEach(Array(Self.blocks(from: text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let content):
                    Text(Self.inline(content))
                        .font(level <= 1 ? .title3.weight(.bold) : .headline)
                        .padding(.top, DesignSystem.Spacing.xs)
                case .bullet(let content):
                    HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.s) {
                        Text("\u{2022}")
                        Text(Self.inline(content))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .numbered(let marker, let content):
                    HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.s) {
                        Text(marker).monospacedDigit()
                        Text(Self.inline(content))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .paragraph(let content):
                    Text(Self.inline(content))
                }
            }
        }
        .font(.body)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.layoutDirection, Self.direction(of: text))
    }

    static func direction(of text: String) -> LayoutDirection {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(400)))
        guard let language = recognizer.dominantLanguage else { return .leftToRight }
        return Locale.Language(identifier: language.rawValue).characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }

    private enum Block {
        case heading(Int, String)
        case bullet(String)
        case numbered(String, String)
        case paragraph(String)
    }

    /// Splits the text into blocks, one per source line (blank lines are
    /// dropped; consecutive plain lines are joined into one paragraph).
    private static func blocks(from text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []

        func flush() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: " ")))
            paragraph.removeAll()
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix("#") {
                let level = line.prefix { $0 == "#" }.count
                let content = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
                if level <= 6, !content.isEmpty {
                    flush()
                    blocks.append(.heading(level, content))
                    continue
                }
            }
            if let marker = line.first, "-*\u{2022}+".contains(marker), line.count > 2,
               line[line.index(after: line.startIndex)] == " " {
                flush()
                blocks.append(.bullet(String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if let dot = line.firstIndex(where: { $0 == "." || $0 == ")" }),
               dot != line.startIndex,
               line[..<dot].count <= 3,
               line[..<dot].allSatisfy(\.isNumber),
               line.index(after: dot) < line.endIndex,
               line[line.index(after: dot)] == " " {
                flush()
                let content = String(line[line.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
                blocks.append(.numbered("\(line[..<dot]).", content))
                continue
            }
            // A horizontal rule carries no content.
            if line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }), line.count >= 3 {
                flush()
                continue
            }
            paragraph.append(line)
        }
        flush()
        return blocks
    }

    /// Inline Markdown (bold, italic, code, links) as an attributed string.
    /// Falls back to the plain text when the source isn't valid Markdown,
    /// which is normal halfway through a streamed reply.
    static func inline(_ source: String) -> AttributedString {
        if let parsed = try? AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return parsed
        }
        return AttributedString(source)
    }

    /// Removes block-level Markdown markers so a text can be shown in a
    /// single `Text`: headings lose their pound signs and list items get a
    /// bullet. Inline styling is left for `inline(_:)`.
    static func flattened(_ source: String) -> String {
        source
            .components(separatedBy: "\n")
            .map { rawLine -> String in
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#") {
                    let level = line.prefix { $0 == "#" }.count
                    let content = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
                    if level <= 6, !content.isEmpty { return "**\(content)**" }
                }
                if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                    return "\u{2022} " + String(line.dropFirst(2))
                }
                return rawLine
            }
            .joined(separator: "\n")
    }
}
