import SwiftUI

/// Renders the light Markdown that AI answers come back in: headings,
/// bullet and numbered lists, code blocks, simple tables, and inline bold,
/// italic and code. Links are shown as text with their address and are not
/// tappable.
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
                    }
                case .numbered(let marker, let content):
                    HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.s) {
                        Text(marker).monospacedDigit()
                        Text(Self.inline(content))
                    }
                case .paragraph(let content):
                    Text(Self.inline(content))
                case .code(let content):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(content)
                            .font(.system(.callout, design: .monospaced))
                            .padding(DesignSystem.Spacing.s)
                    }
                    .background(
                        Color.secondary.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: DesignSystem.Radius.small, style: .continuous)
                    )
                case .table(let rows, let hasHeader):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Grid(alignment: .leading, horizontalSpacing: DesignSystem.Spacing.m, verticalSpacing: DesignSystem.Spacing.xs) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                                GridRow {
                                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                        Text(Self.inline(cell))
                                            .fontWeight(hasHeader && index == 0 ? .semibold : .regular)
                                    }
                                }
                                if hasHeader && index == 0 {
                                    Divider()
                                }
                            }
                        }
                        .font(.callout)
                    }
                }
            }
        }
        .font(.body)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private enum Block {
        case heading(Int, String)
        case bullet(String)
        case numbered(String, String)
        case paragraph(String)
        case code(String)
        case table([[String]], hasHeader: Bool)
    }

    /// Splits the text into blocks, one per source line (blank lines are
    /// dropped; consecutive plain lines form one paragraph and keep their
    /// line breaks).
    private static func blocks(from text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var tableRows: [[String]] = []
        var tableHasHeader = false
        var codeLines: [String] = []
        var inCode = false

        func flush() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }

        func flushTable() {
            guard !tableRows.isEmpty else { return }
            blocks.append(.table(tableRows, hasHeader: tableHasHeader))
            tableRows.removeAll()
            tableHasHeader = false
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if inCode {
                    blocks.append(.code(codeLines.joined(separator: "\n")))
                    codeLines.removeAll()
                    inCode = false
                } else {
                    flush()
                    flushTable()
                    inCode = true
                }
                continue
            }
            if inCode {
                codeLines.append(rawLine)
                continue
            }
            if line.hasPrefix("|") {
                flush()
                let cells = tableCells(line)
                if isTableSeparator(cells) {
                    if tableRows.count == 1 { tableHasHeader = true }
                } else {
                    tableRows.append(cells)
                }
                continue
            }
            flushTable()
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
        if inCode, !codeLines.isEmpty {
            blocks.append(.code(codeLines.joined(separator: "\n")))
        }
        flushTable()
        flush()
        return blocks
    }

    private static func tableCells(_ line: String) -> [String] {
        var body = line[...]
        if body.hasPrefix("|") { body = body.dropFirst() }
        if body.hasSuffix("|") { body = body.dropLast() }
        return body.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isTableSeparator(_ cells: [String]) -> Bool {
        !cells.isEmpty && cells.allSatisfy { cell in
            !cell.isEmpty && cell.allSatisfy { $0 == "-" || $0 == ":" || $0 == " " } && cell.contains("-")
        }
    }

    /// Inline Markdown (bold, italic, code) as an attributed string. Links
    /// lose their tap target; a web link keeps its full address after the
    /// text so the text can't disguise where it points.
    /// Falls back to the plain text when the source isn't valid Markdown,
    /// which is normal halfway through a streamed reply.
    static func inline(_ source: String) -> AttributedString {
        guard let parsed = try? AttributedString(
            markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            return AttributedString(source)
        }
        var result = AttributedString()
        var openLink: URL?
        var openLabel = ""

        func closeLink() {
            guard let url = openLink else { return }
            let scheme = url.scheme?.lowercased() ?? ""
            let address = url.absoluteString
            if scheme == "http" || scheme == "https",
               openLabel.trimmingCharacters(in: .whitespaces) != address {
                result += AttributedString(" (\(address))")
            }
            openLink = nil
            openLabel = ""
        }

        for run in parsed.runs {
            let link = run.link
            if link != openLink { closeLink() }
            var piece = AttributedString(parsed[run.range])
            if let link {
                piece.link = nil
                openLink = link
                openLabel += String(piece.characters)
            }
            result += piece
        }
        closeLink()
        return result
    }

    /// Removes block-level Markdown markers so a text can be shown in a
    /// single `Text`: headings lose their pound signs and list items get a
    /// bullet. Inline styling is left for `inline(_:)`.
    static func flattened(_ source: String) -> String {
        source
            .components(separatedBy: "\n")
            .map { rawLine -> String in
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("```") { return "" }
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
