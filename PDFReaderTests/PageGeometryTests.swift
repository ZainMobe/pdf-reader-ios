import CoreGraphics
import PDFKit
import Testing
@testable import PDF_Reader

struct PageGeometryTests {
    private func firstPage() throws -> PDFPage {
        let document = try #require(PDFDocument(url: try Fixtures.url("01_text_3pages.pdf")))
        return try #require(document.page(at: 0))
    }

    @Test(arguments: [0, 90, 180, 270])
    func displaySizeFollowsRotation(_ rotation: Int) throws {
        let page = try firstPage()
        let bounds = page.bounds(for: .cropBox)
        page.rotation = rotation
        let size = page.displaySize(for: .cropBox)
        if rotation % 180 == 0 {
            #expect(size == bounds.size)
        } else {
            #expect(size == CGSize(width: bounds.height, height: bounds.width))
        }
    }

    @Test(arguments: [0, 90, 180, 270])
    func pointsRoundTripBetweenPageAndDisplay(_ rotation: Int) throws {
        let page = try firstPage()
        page.rotation = rotation
        let point = CGPoint(x: 100, y: 250)
        let back = page.pagePoint(fromDisplay: page.displayPoint(fromPage: point, box: .cropBox), box: .cropBox)
        #expect(abs(back.x - point.x) < 0.001)
        #expect(abs(back.y - point.y) < 0.001)
    }

    @Test func rectanglesStayInsideTheDisplayedPage() throws {
        let page = try firstPage()
        page.rotation = 90
        let size = page.displaySize(for: .cropBox)
        let displayRect = CGRect(x: 10, y: 20, width: 50, height: 30)
        let pageRect = page.pageRect(fromDisplay: displayRect, box: .cropBox)
        let back = page.displayRect(fromPage: pageRect, box: .cropBox)
        #expect(abs(back.width - displayRect.width) < 0.001)
        #expect(abs(back.height - displayRect.height) < 0.001)
        #expect(CGRect(origin: .zero, size: size).contains(back))
    }

    @Test func renderedImagesAreCappedAndUpright() throws {
        let page = try firstPage()
        page.rotation = 90
        let image = try #require(page.renderedImage(maxPixelEdge: 500, scale: 3))
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        #expect(max(pixels.width, pixels.height) <= 500.5)
        #expect(pixels.width > pixels.height)
    }

    @Test func mixedSizesAndRotationsRender() throws {
        let document = try #require(PDFDocument(url: try Fixtures.url("03_mixed_sizes_rotations.pdf")))
        for index in 0..<document.pageCount {
            let page = try #require(document.page(at: index))
            let size = page.displaySize(for: .cropBox)
            #expect(size.width > 0 && size.height > 0)
            #expect(page.renderedImage(maxPixelEdge: 300, scale: 2) != nil)
        }
    }
}
