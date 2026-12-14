import Testing
@testable import PDF_Reader

struct PageRangeTests {
    @Test func parsesListsAndRanges() throws {
        #expect(try PageRange.parse("1-3, 5", pageCount: 10) == [0, 1, 2, 4])
    }

    @Test func parsesOpenEndedRanges() throws {
        #expect(try PageRange.parse("8-", pageCount: 10) == [7, 8, 9])
        #expect(try PageRange.parse("-2", pageCount: 10) == [0, 1])
    }

    @Test func removesDuplicates() throws {
        #expect(try PageRange.parse("2,2,1-2", pageCount: 5) == [0, 1])
    }

    @Test(arguments: ["2\u{2013}4", "2\u{2014}4", "2\u{2212}4", " 2 - 4 "])
    func acceptsTypographicDashesAndSpaces(_ input: String) throws {
        #expect(try PageRange.parse(input, pageCount: 5) == [1, 2, 3])
    }

    @Test func swapsReversedRanges() throws {
        #expect(try PageRange.parse("5-3", pageCount: 5) == [2, 3, 4])
    }

    @Test func acceptsArabicIndicDigitsAndComma() throws {
        #expect(try PageRange.parse("\u{0661}-\u{0662}\u{060C}\u{0664}", pageCount: 5) == [0, 1, 3])
    }

    @Test func rejectsEmptyInput() {
        #expect(throws: PageRange.ParseError.self) { try PageRange.parse("  ", pageCount: 5) }
    }

    @Test(arguments: ["abc", "1-2-3", "1.5"])
    func rejectsInvalidTokens(_ input: String) {
        #expect(throws: PageRange.ParseError.self) { try PageRange.parse(input, pageCount: 5) }
    }

    @Test(arguments: ["0", "6", "4-9"])
    func rejectsPagesOutsideTheDocument(_ input: String) {
        #expect(throws: PageRange.ParseError.self) { try PageRange.parse(input, pageCount: 5) }
    }

    @Test func describesSelections() {
        #expect(PageRange.describe([0, 1, 2, 4]) == "Pages 1-3, 5")
        #expect(PageRange.describe([6]) == "Page 7")
    }
}
