import Foundation
import UIKit

/// Pulls readable text out of Office Open XML packages without any
/// third-party library. Used as the fallback when WebKit can't paginate a
/// document, and as the source for PDF-to-Word round trips' opposite.
///
/// Output is an attributed string with light structure (headings, table
/// rows, slide titles) so the rendered PDF looks intentional rather than
/// like a dump of plain text.
nonisolated enum OfficeTextExtractor {
    nonisolated enum Kind {
        case word, excel, powerpoint
    }

    nonisolated enum ExtractError: LocalizedError {
        case notOffice
        case noText

        var errorDescription: String? {
            switch self {
            case .notOffice: "This isn't a Word, Excel or PowerPoint file."
            case .noText: "No readable text was found in this file."
            }
        }
    }

    static func kind(of url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "docx", "docm", "dotx": .word
        case "xlsx", "xlsm", "xltx": .excel
        case "pptx", "pptm", "potx": .powerpoint
        default: nil
        }
    }

    /// Extracts styled text. Throws when the package can't be read or has
    /// no text at all (e.g. a presentation made only of pictures).
    static func attributedText(from url: URL) throws -> NSAttributedString {
        guard let kind = kind(of: url) else { throw ExtractError.notOffice }
        let zip = try ZipArchive.Reader(url: url)
        let result: NSAttributedString
        switch kind {
        case .word: result = try word(zip)
        case .excel: result = try excel(zip)
        case .powerpoint: result = try powerpoint(zip)
        }
        guard !result.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExtractError.noText
        }
        return result
    }

    // MARK: - Styles

    private static let bodyFont = UIFont.systemFont(ofSize: 11)
    private static let titleFont = UIFont.systemFont(ofSize: 20, weight: .bold)
    private static let headingFont = UIFont.systemFont(ofSize: 14, weight: .semibold)
    private static let monoFont = UIFont.monospacedSystemFont(ofSize: 10, weight: .regular)

    private static func paragraph(_ text: String, font: UIFont, spacingAfter: CGFloat = 6) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = spacingAfter
        style.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text + "\n", attributes: [
            .font: font,
            .foregroundColor: UIColor.black,
            .paragraphStyle: style,
        ])
    }

    static func pageBreak() -> NSAttributedString {
        // Form feed is honoured as a page break by UISimpleTextPrintFormatter.
        NSAttributedString(string: "\u{0C}", attributes: [.font: bodyFont])
    }

    // MARK: - Word

    private static func word(_ zip: ZipArchive.Reader) throws -> NSAttributedString {
        guard let xml = try zip.read("word/document.xml") else { throw ExtractError.notOffice }
        let collector = WordCollector()
        let parser = XMLParser(data: xml)
        parser.delegate = collector
        parser.parse()
        let out = NSMutableAttributedString()
        for p in collector.paragraphs {
            let font: UIFont
            switch p.style {
            case let s where s.hasPrefix("Title"): font = titleFont
            case let s where s.hasPrefix("Heading"): font = headingFont
            default: font = bodyFont
            }
            let text = p.text.trimmingCharacters(in: .newlines)
            out.append(paragraph(text, font: font, spacingAfter: font == bodyFont ? 6 : 10))
        }
        return out
    }

    /// SAX collector for `w:p` paragraphs: concatenates `w:t` runs, maps
    /// `w:tab` and `w:br` to tab / newline, keeps the paragraph style name,
    /// and flattens tables into tab-separated rows.
    private nonisolated final class WordCollector: NSObject, XMLParserDelegate {
        nonisolated struct Para { var text: String; var style: String; var inCell: Bool }
        nonisolated struct RowState { var cells: [String] = []; var cell: String? }
        nonisolated enum Container { case cell, textBox }

        var paragraphs: [Para] = []
        private var stack: [Para] = []
        private var containers: [Container] = []
        private var rows: [RowState] = []
        private var inText = false
        private var runDepth = 0
        private var tabStopDepth = 0
        private var depth = 0
        private var alternateChoiceSeen: [Bool] = []
        private var skipUntilDepth: Int?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            depth += 1
            if skipUntilDepth != nil { return }
            switch name {
            case "mc:AlternateContent":
                alternateChoiceSeen.append(false)
            case "mc:Fallback":
                if alternateChoiceSeen.last == true { skipUntilDepth = depth }
            case "w:p":
                stack.append(Para(text: "", style: "", inCell: containers.last == .cell))
            case "w:pStyle":
                if let val = attributes["w:val"], let last = stack.indices.last, !stack[last].inCell {
                    stack[last].style = val
                }
            case "w:r":
                runDepth += 1
            case "w:t":
                inText = true
            case "w:tabs":
                tabStopDepth += 1
            case "w:tab":
                if runDepth > 0, tabStopDepth == 0 { append("\t") }
            case "w:br", "w:cr":
                if runDepth > 0 { append(stack.last?.inCell == true ? " " : "\n") }
            case "w:tr":
                rows.append(RowState())
            case "w:tc":
                containers.append(.cell)
                if let last = rows.indices.last { rows[last].cell = "" }
            case "w:txbxContent":
                containers.append(.textBox)
            case "pic:pic", "v:imagedata":
                append("[Image] ")
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard skipUntilDepth == nil, inText else { return }
            append(string)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { depth -= 1 }
            if let skip = skipUntilDepth {
                if depth == skip { skipUntilDepth = nil }
                return
            }
            switch name {
            case "mc:AlternateContent":
                if !alternateChoiceSeen.isEmpty { alternateChoiceSeen.removeLast() }
            case "mc:Choice":
                if let last = alternateChoiceSeen.indices.last { alternateChoiceSeen[last] = true }
            case "w:r":
                runDepth = max(0, runDepth - 1)
            case "w:tabs":
                tabStopDepth = max(0, tabStopDepth - 1)
            case "w:t":
                inText = false
            case "w:p":
                guard let p = stack.popLast() else { break }
                if p.inCell, let last = rows.indices.last, let cell = rows[last].cell {
                    let text = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { rows[last].cell = cell.isEmpty ? text : cell + " " + text }
                } else {
                    paragraphs.append(p)
                }
            case "w:tc":
                if containers.last == .cell { containers.removeLast() }
                if let last = rows.indices.last {
                    rows[last].cells.append(rows[last].cell ?? "")
                    rows[last].cell = nil
                }
            case "w:txbxContent":
                if containers.last == .textBox { containers.removeLast() }
            case "w:tr":
                guard let row = rows.popLast() else { break }
                var cells = row.cells
                while cells.last?.isEmpty == true { cells.removeLast() }
                let line = cells.joined(separator: "\t")
                if let outer = rows.indices.last, let cell = rows[outer].cell {
                    if !line.isEmpty { rows[outer].cell = cell.isEmpty ? line : cell + " " + line }
                } else if !line.isEmpty {
                    paragraphs.append(Para(text: line, style: "TableRow", inCell: false))
                }
            case "w:tbl":
                if rows.isEmpty { paragraphs.append(Para(text: "", style: "", inCell: false)) }
            default:
                break
            }
        }

        private func append(_ string: String) {
            guard let last = stack.indices.last else { return }
            stack[last].text += string
        }
    }

    private static func localName(_ name: String) -> String {
        guard let colon = name.lastIndex(of: ":") else { return name }
        return String(name[name.index(after: colon)...])
    }

    private static func relationshipID(in attributes: [String: String]) -> String? {
        attributes.first { $0.key != "id" && localName($0.key) == "id" }?.value
    }

    private static func relationships(_ zip: ZipArchive.Reader, at path: String, base: String) throws -> [String: String] {
        guard let xml = try zip.read(path) else { return [:] }
        let c = RelationshipsCollector()
        let p = XMLParser(data: xml)
        p.delegate = c
        p.parse()
        var resolved: [String: String] = [:]
        for (id, target) in c.targets {
            resolved[id] = resolve(target, base: base)
        }
        return resolved
    }

    private static func resolve(_ target: String, base: String) -> String {
        var parts: [Substring] = target.hasPrefix("/") ? [] : base.split(separator: "/")
        for piece in target.split(separator: "/") {
            switch piece {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(piece)
            }
        }
        return parts.joined(separator: "/")
    }

    private nonisolated final class RelationshipsCollector: NSObject, XMLParserDelegate {
        var targets: [String: String] = [:]
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            guard OfficeTextExtractor.localName(name) == "Relationship",
                  let id = attributes["Id"], let target = attributes["Target"],
                  attributes["TargetMode"] != "External" else { return }
            targets[id] = target
        }
    }

    // MARK: - Excel

    private static func excel(_ zip: ZipArchive.Reader) throws -> NSAttributedString {
        var shared: [String] = []
        if let sst = try zip.read("xl/sharedStrings.xml") {
            let c = SharedStringsCollector()
            let p = XMLParser(data: sst)
            p.delegate = c
            p.parse()
            shared = c.strings
        }
        let styles = StylesCollector()
        if let xml = try zip.read("xl/styles.xml") {
            let p = XMLParser(data: xml)
            p.delegate = styles
            p.parse()
        }
        // Sheet names from workbook.xml, in order; fall back to file order.
        var sheetNames: [String] = []
        var orderedFiles: [String] = []
        var uses1904 = false
        if let wb = try zip.read("xl/workbook.xml") {
            let c = WorkbookCollector()
            let p = XMLParser(data: wb)
            p.delegate = c
            p.parse()
            uses1904 = c.uses1904
            let rels = try relationships(zip, at: "xl/_rels/workbook.xml.rels", base: "xl")
            let mapped = c.sheets.compactMap { sheet -> (String, String)? in
                guard let id = sheet.relationshipID, let file = rels[id], zip.contains(file) else { return nil }
                return (sheet.name, file)
            }
            if !mapped.isEmpty, mapped.count == c.sheets.count {
                sheetNames = mapped.map { $0.0 }
                orderedFiles = mapped.map { $0.1 }
            } else {
                sheetNames = c.sheets.map(\.name)
            }
        }
        let sheetFiles = !orderedFiles.isEmpty ? orderedFiles : zip.names
            .filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }
            .sorted { sheetNumber($0) < sheetNumber($1) }
        guard !sheetFiles.isEmpty else { throw ExtractError.notOffice }

        let dateStyles = styles.dateStyleIndices()
        let out = NSMutableAttributedString()
        for (index, file) in sheetFiles.enumerated() {
            guard let xml = try zip.read(file) else { continue }
            let c = SheetCollector(shared: shared, dateStyles: dateStyles, uses1904: uses1904)
            let p = XMLParser(data: xml)
            p.delegate = c
            p.parse()
            guard !c.rows.isEmpty else { continue }
            if out.length > 0 { out.append(pageBreak()) }
            let name = index < sheetNames.count ? sheetNames[index] : "Sheet \(index + 1)"
            out.append(paragraph(name, font: headingFont, spacingAfter: 8))
            for row in c.rows {
                out.append(paragraph(row.joined(separator: "    "), font: monoFont, spacingAfter: 2))
            }
        }
        return out
    }

    private static func sheetNumber(_ name: String) -> Int {
        Int(name.replacingOccurrences(of: "xl/worksheets/sheet", with: "").replacingOccurrences(of: ".xml", with: "")) ?? 0
    }

    private nonisolated final class SharedStringsCollector: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var current = ""
        private var inT = false
        private var inSI = false
        private var inPhonetic = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch OfficeTextExtractor.localName(name) {
            case "si": inSI = true; current = ""
            case "t": inT = !inPhonetic
            case "rPh": inPhonetic = true
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if inT { current += string } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch OfficeTextExtractor.localName(name) {
            case "t": inT = false
            case "rPh": inPhonetic = false
            case "si": strings.append(current); inSI = false
            default: break
            }
        }
    }

    private nonisolated final class WorkbookCollector: NSObject, XMLParserDelegate {
        nonisolated struct Sheet { var name: String; var relationshipID: String? }
        var sheets: [Sheet] = []
        var uses1904 = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch OfficeTextExtractor.localName(name) {
            case "sheet":
                if let n = attributes["name"] {
                    sheets.append(Sheet(name: n, relationshipID: OfficeTextExtractor.relationshipID(in: attributes)))
                }
            case "workbookPr":
                let value = attributes["date1904"]?.lowercased()
                uses1904 = value == "1" || value == "true"
            default:
                break
            }
        }
    }

    private nonisolated final class StylesCollector: NSObject, XMLParserDelegate {
        nonisolated enum DateKind { case date, time, dateTime }
        private var customFormats: [Int: String] = [:]
        private var cellFormatIDs: [Int] = []
        private var inCellXfs = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch OfficeTextExtractor.localName(name) {
            case "numFmt":
                if let id = attributes["numFmtId"].flatMap(Int.init), let code = attributes["formatCode"] {
                    customFormats[id] = code
                }
            case "cellXfs":
                inCellXfs = true
            case "xf":
                if inCellXfs { cellFormatIDs.append(attributes["numFmtId"].flatMap(Int.init) ?? 0) }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if OfficeTextExtractor.localName(name) == "cellXfs" { inCellXfs = false }
        }

        func dateStyleIndices() -> [Int: DateKind] {
            var result: [Int: DateKind] = [:]
            for (index, id) in cellFormatIDs.enumerated() {
                if let kind = kind(forFormat: id) { result[index] = kind }
            }
            return result
        }

        private func kind(forFormat id: Int) -> DateKind? {
            switch id {
            case 14...17: return .date
            case 18...21, 45...47: return .time
            case 22: return .dateTime
            default: break
            }
            guard let code = customFormats[id] else { return nil }
            var cleaned = ""
            var inQuote = false
            var inBracket = false
            var escaped = false
            for ch in code.lowercased() {
                if escaped { escaped = false; continue }
                switch ch {
                case "\\": escaped = true
                case "\"": inQuote.toggle()
                case "[": if !inQuote { inBracket = true }
                case "]": if !inQuote { inBracket = false }
                default: if !inQuote && !inBracket { cleaned.append(ch) }
                }
            }
            if let semicolon = cleaned.firstIndex(of: ";") { cleaned = String(cleaned[..<semicolon]) }
            let hasDate = cleaned.contains("y") || cleaned.contains("d")
            let hasTime = cleaned.contains("h") || cleaned.contains("s")
            let hasMonth = cleaned.contains("m")
            if hasDate { return hasTime ? .dateTime : .date }
            if hasTime { return .time }
            return hasMonth ? .date : nil
        }
    }

    private nonisolated final class SheetCollector: NSObject, XMLParserDelegate {
        let shared: [String]
        let dateStyles: [Int: StylesCollector.DateKind]
        let uses1904: Bool
        var rows: [[String]] = []
        private var row: [String] = []
        private var cellType = ""
        private var cellColumn: Int?
        private var cellStyle: Int?
        private var value = ""
        private var formula = ""
        private var inV = false
        private var inF = false
        private var inIS = false
        private var inlineText = ""
        private lazy var dateFormatter: DateFormatter = {
            let f = DateFormatter()
            f.timeZone = TimeZone(identifier: "UTC")
            return f
        }()

        init(shared: [String], dateStyles: [Int: StylesCollector.DateKind], uses1904: Bool) {
            self.shared = shared
            self.dateStyles = dateStyles
            self.uses1904 = uses1904
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch OfficeTextExtractor.localName(name) {
            case "row": row = []
            case "c":
                cellType = attributes["t"] ?? ""
                cellColumn = attributes["r"].flatMap(Self.columnIndex)
                cellStyle = attributes["s"].flatMap(Int.init)
                value = ""
                formula = ""
                inlineText = ""
            case "v": inV = true
            case "f": inF = true
            case "is": inIS = true
            case "t": if inIS { inV = true }
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inF { formula += string; return }
            if inV { if inIS { inlineText += string } else { value += string } }
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch OfficeTextExtractor.localName(name) {
            case "v": inV = false
            case "f": inF = false
            case "t": if inIS { inV = false }
            case "is": inIS = false
            case "c":
                var text: String
                switch cellType {
                case "s": text = Int(value).flatMap { $0 >= 0 && $0 < shared.count ? shared[$0] : nil } ?? ""
                case "inlineStr": text = inlineText
                case "b": text = value.isEmpty ? "" : (value == "1" ? "TRUE" : "FALSE")
                case "str", "e": text = value
                default: text = formattedNumber(value)
                }
                if text.isEmpty, cellType != "inlineStr", !formula.isEmpty {
                    text = "=" + formula
                }
                if let column = cellColumn, column >= row.count {
                    while row.count < column { row.append("") }
                    row.append(text)
                } else {
                    row.append(text)
                }
            case "row":
                // Trim trailing empties; skip fully empty rows.
                while row.last?.isEmpty == true { row.removeLast() }
                if !row.isEmpty { rows.append(row) }
            default: break
            }
        }

        private func formattedNumber(_ raw: String) -> String {
            guard let style = cellStyle, let kind = dateStyles[style], let serial = Double(raw) else { return raw }
            let epoch: TimeInterval = uses1904 ? -2_082_844_800 : -2_209_161_600
            let date = Date(timeIntervalSince1970: epoch + serial * 86_400)
            switch kind {
            case .date:
                dateFormatter.dateStyle = .medium
                dateFormatter.timeStyle = .none
            case .time:
                dateFormatter.dateStyle = .none
                dateFormatter.timeStyle = .short
            case .dateTime:
                dateFormatter.dateStyle = .medium
                dateFormatter.timeStyle = .short
            }
            return dateFormatter.string(from: date)
        }

        private static func columnIndex(_ reference: String) -> Int? {
            var column = 0
            var sawLetter = false
            for scalar in reference.unicodeScalars {
                let v = scalar.value
                if v >= 65 && v <= 90 {
                    column = column * 26 + Int(v - 64)
                } else if v >= 97 && v <= 122 {
                    column = column * 26 + Int(v - 96)
                } else {
                    break
                }
                sawLetter = true
                if column > 16_384 { return nil }
            }
            return sawLetter ? column - 1 : nil
        }
    }

    // MARK: - PowerPoint

    private static func powerpoint(_ zip: ZipArchive.Reader) throws -> NSAttributedString {
        var slides: [String] = []
        if let xml = try zip.read("ppt/presentation.xml") {
            let c = PresentationCollector()
            let p = XMLParser(data: xml)
            p.delegate = c
            p.parse()
            let rels = try relationships(zip, at: "ppt/_rels/presentation.xml.rels", base: "ppt")
            slides = c.slideRelationshipIDs.compactMap { rels[$0] }.filter { zip.contains($0) }
        }
        if slides.isEmpty {
            slides = zip.names
                .filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
                .sorted { slideNumber($0) < slideNumber($1) }
        }
        guard !slides.isEmpty else { throw ExtractError.notOffice }
        let out = NSMutableAttributedString()
        for (index, file) in slides.enumerated() {
            guard let xml = try zip.read(file) else { continue }
            let c = SlideCollector()
            let p = XMLParser(data: xml)
            p.delegate = c
            p.parse()
            if index > 0 { out.append(pageBreak()) }
            out.append(paragraph("Slide \(index + 1)", font: UIFont.systemFont(ofSize: 9, weight: .medium), spacingAfter: 4))
            for para in c.paragraphs where !para.text.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(paragraph(para.text, font: para.isTitle ? titleFont : bodyFont, spacingAfter: para.isTitle ? 12 : 5))
            }
        }
        return out
    }

    private static func slideNumber(_ name: String) -> Int {
        Int(name.replacingOccurrences(of: "ppt/slides/slide", with: "").replacingOccurrences(of: ".xml", with: "")) ?? 0
    }

    private nonisolated final class PresentationCollector: NSObject, XMLParserDelegate {
        var slideRelationshipIDs: [String] = []
        private var inList = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch OfficeTextExtractor.localName(name) {
            case "sldIdLst": inList = true
            case "sldId":
                if inList, let id = OfficeTextExtractor.relationshipID(in: attributes) { slideRelationshipIDs.append(id) }
            default: break
            }
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if OfficeTextExtractor.localName(name) == "sldIdLst" { inList = false }
        }
    }

    private nonisolated final class SlideCollector: NSObject, XMLParserDelegate {
        nonisolated struct Para { var text: String; var isTitle: Bool }
        var paragraphs: [Para] = []
        private var current = ""
        private var inT = false
        private var shapeIsTitle = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            switch OfficeTextExtractor.localName(name) {
            case "sp": shapeIsTitle = false
            case "ph":
                let type = attributes["type"]
                if type == "title" || type == "ctrTitle" { shapeIsTitle = true }
            case "p": if name.hasPrefix("a:") || !name.contains(":") { current = "" }
            case "t": inT = true
            case "br": current += "\n"
            default: break
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if inT { current += string } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch OfficeTextExtractor.localName(name) {
            case "t": inT = false
            case "p": if name.hasPrefix("a:") || !name.contains(":") { paragraphs.append(Para(text: current, isTitle: shapeIsTitle)) }
            case "sp": shapeIsTitle = false
            default: break
            }
        }
    }
}
