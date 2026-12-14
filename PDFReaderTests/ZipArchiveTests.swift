import Foundation
import Testing
@testable import PDF_Reader

struct ZipArchiveTests {
    @Test func writerOutputReadsBack() throws {
        let writer = ZipArchive.Writer()
        let first = Data("hello".utf8)
        let second = Data((0..<10_000).map { UInt8($0 % 251) })
        writer.add("a.txt", data: first)
        writer.add("folder/b.bin", data: second)
        let reader = try ZipArchive.Reader(data: writer.finish())
        #expect(reader.contains("a.txt"))
        #expect(try reader.read("a.txt") == first)
        #expect(try reader.read("folder/b.bin") == second)
        #expect(try reader.read("missing") == nil)
    }

    @Test func readsDeflatedOfficeEntries() throws {
        let reader = try ZipArchive.Reader(url: Fixtures.url("sample.docx"))
        let xml = try #require(try reader.read("word/document.xml"))
        #expect(String(decoding: xml, as: UTF8.self).contains("Contract summary"))
    }

    @Test func refusesDecompressionBombs() throws {
        let url = try Fixtures.url("bomb.docx")
        #expect(throws: ZipArchive.ZipError.self) {
            let reader = try ZipArchive.Reader(url: url)
            _ = try reader.read("word/document.xml")
        }
    }

    @Test func rejectsDataThatIsNotAZip() {
        #expect(throws: (any Error).self) { try ZipArchive.Reader(data: Data("not a zip".utf8)) }
    }

    @Test func rejectsCorruptPackages() throws {
        let url = try Fixtures.url("corrupt.docx")
        #expect(throws: (any Error).self) { _ = try OfficeTextExtractor.attributedText(from: url) }
    }
}

struct OfficeTextExtractorTests {
    @Test func extractsWordText() throws {
        let text = try OfficeTextExtractor.attributedText(from: Fixtures.url("sample.docx")).string
        #expect(text.contains("Contract summary"))
        #expect(text.contains("Party A: Acme."))
    }

    @Test func refusesOversizedDocuments() throws {
        let url = try Fixtures.url("bomb.docx")
        #expect(throws: (any Error).self) { _ = try OfficeTextExtractor.attributedText(from: url) }
    }
}
