import CoreGraphics
import PDFKit
import UIKit

nonisolated extension PDFPage {
    var normalizedRotation: Int {
        ((rotation % 360) + 360) % 360
    }

    func displaySize(for box: PDFDisplayBox = .cropBox) -> CGSize {
        let bounds = bounds(for: box)
        return normalizedRotation % 180 == 0
            ? bounds.size
            : CGSize(width: bounds.height, height: bounds.width)
    }

    func displayPoint(fromPage point: CGPoint, box: PDFDisplayBox = .cropBox) -> CGPoint {
        point.applying(transform(for: box))
    }

    func pagePoint(fromDisplay point: CGPoint, box: PDFDisplayBox = .cropBox) -> CGPoint {
        point.applying(transform(for: box).inverted())
    }

    func pageRect(fromDisplay rect: CGRect, box: PDFDisplayBox = .cropBox) -> CGRect {
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ].map { pagePoint(fromDisplay: $0, box: box) }
        return Self.enclosing(corners)
    }

    func displayRect(fromPage rect: CGRect, box: PDFDisplayBox = .cropBox) -> CGRect {
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ].map { displayPoint(fromPage: $0, box: box) }
        return Self.enclosing(corners)
    }

    func pagePoint(fromTopLeftDisplay point: CGPoint, box: PDFDisplayBox = .cropBox) -> CGPoint {
        let size = displaySize(for: box)
        return pagePoint(fromDisplay: CGPoint(x: point.x, y: size.height - point.y), box: box)
    }

    func pageRect(fromTopLeftDisplay rect: CGRect, box: PDFDisplayBox = .cropBox) -> CGRect {
        let size = displaySize(for: box)
        let flipped = CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
        return pageRect(fromDisplay: flipped, box: box)
    }

    func drawUpright(in context: CGContext, box: PDFDisplayBox = .cropBox) {
        context.saveGState()
        draw(with: box, to: context)
        context.restoreGState()
    }

    func renderedImage(
        maxPixelEdge: CGFloat,
        scale: CGFloat,
        box: PDFDisplayBox = .cropBox,
        background: UIColor = .white
    ) -> UIImage? {
        let size = displaySize(for: box)
        guard size.width > 0, size.height > 0 else { return nil }
        var pointScale = scale
        let longest = max(size.width, size.height) * pointScale
        if longest > maxPixelEdge { pointScale *= maxPixelEdge / longest }
        let target = CGSize(
            width: max((size.width * pointScale).rounded(.up), 1),
            height: max((size.height * pointScale).rounded(.up), 1)
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { ctx in
            background.setFill()
            ctx.fill(CGRect(origin: .zero, size: target))
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: target.height)
            cg.scaleBy(x: pointScale, y: -pointScale)
            drawUpright(in: cg, box: box)
        }
    }

    private static func enclosing(_ points: [CGPoint]) -> CGRect {
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .null }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
