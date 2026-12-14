import Foundation
import PDFKit
import Vision
import UIKit

/// Async OCR wrapper around Vision's `VNRecognizeTextRequest`.
enum OCRPipeline {
    /// One recognized text region with its normalized bounding box (Vision
    /// origin: bottom-left, 0-1 in image coordinates).
    struct RecognizedTextBox: Sendable {
        let string: String
        let boundingBox: CGRect
    }

    /// Upper bound on simultaneous `.accurate` recognitions. Each one holds
    /// a full-resolution bitmap plus Vision's working set; running every
    /// page of a 25-page scan at once spikes memory and throttles the device.
    private static let maxConcurrentRecognitions = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))

    /// Returns per-region recognition results, preserving bounding boxes
    /// (needed for the invisible-text overlay in scanned PDFs).
    static func recognizeDetailed(_ image: UIImage) async -> [RecognizedTextBox] {
        guard let cgImage = image.cgImage else { return [] }

        // Run synchronously on a background thread and read `results` after
        // `perform` returns. The completion-handler form resumed the
        // continuation from both the handler and the `catch` when Vision
        // reported an error through both channels, which traps.
        return await Task.detached(priority: .userInitiated) { () -> [RecognizedTextBox] in
            recognizeBoxes(in: cgImage)
        }.value
    }

    nonisolated static func recognizeBoxes(in cgImage: CGImage) -> [RecognizedTextBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        if let supported = try? request.supportedRecognitionLanguages() {
            let languages = preferredRecognitionLanguages(supported: supported)
            if !languages.isEmpty {
                request.recognitionLanguages = languages
            }
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let observations = request.results ?? []
        return observations.compactMap { observation -> RecognizedTextBox? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return RecognizedTextBox(string: candidate.string, boundingBox: observation.boundingBox)
        }
    }

    nonisolated private static func preferredRecognitionLanguages(supported: [String]) -> [String] {
        var chosen: [String] = []
        for identifier in Locale.preferredLanguages {
            let code = Locale(identifier: identifier).language.languageCode
            let match = supported.first { $0.caseInsensitiveCompare(identifier) == .orderedSame }
                ?? supported.first { Locale(identifier: $0).language.languageCode == code }
            if let match, !chosen.contains(match) {
                chosen.append(match)
            }
        }
        if let english = supported.first(where: { $0 == "en-US" }), !chosen.isEmpty, !chosen.contains(english) {
            chosen.append(english)
        }
        return chosen
    }

    /// Returns concatenated text only — convenience for callers that don't
    /// care about bounding boxes.
    static func recognize(_ image: UIImage) async -> String {
        let boxes = await recognizeDetailed(image)
        return boxes.map(\.string).joined(separator: "\n")
    }

    /// Recognizes text in many images with bounded concurrency, preserving
    /// page order.
    static func recognizeAllDetailed(_ images: [UIImage]) async -> [[RecognizedTextBox]] {
        guard !images.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, [RecognizedTextBox]).self) { group in
            var results = [[RecognizedTextBox]](repeating: [], count: images.count)
            var next = 0

            func enqueue() {
                guard next < images.count else { return }
                let index = next
                let image = images[index]
                next += 1
                group.addTask { (index, await recognizeDetailed(image)) }
            }

            for _ in 0..<min(maxConcurrentRecognitions, images.count) {
                enqueue()
            }
            for await (index, boxes) in group {
                results[index] = boxes
                enqueue()
            }
            return results
        }
    }

    nonisolated enum OCRError: LocalizedError {
        case unreadable
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .unreadable: String(localized: "This PDF couldn't be opened for text recognition.")
            case .writeFailed: String(localized: "Couldn't save the recognized text into the PDF.")
            }
        }
    }

    /// Adds an invisible, searchable text layer to an existing image-only
    /// PDF. Each page is drawn upright into a new file with the OCR text
    /// underneath, pages that already carry text are kept without OCR, and
    /// the output is written to `outputURL` with `protection`. Returns the
    /// recognized text, pages separated by blank lines.
    static func addTextLayer(
        toPDFAt sourceURL: URL,
        writingTo outputURL: URL,
        protection: PDFProtection
    ) async throws -> String {
        try protection.require(.modifyContent)
        let task = Task.detached(priority: .userInitiated) { () throws -> String in
            guard let source = PDFDocument.opened(at: sourceURL), !source.isLocked, source.pageCount > 0 else {
                throw OCRError.unreadable
            }
            let tempURL = FileManager.default.temporaryDirectory.appending(path: "ocr-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            var pageTexts: [String] = []
            var cancelled = false
            let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
            try renderer.writePDF(to: tempURL) { ctx in
                for index in 0..<source.pageCount {
                    if Task.isCancelled {
                        cancelled = true
                        return
                    }
                    autoreleasepool {
                        guard let page = source.page(at: index) else { return }
                        let size = page.displaySize(for: .cropBox)
                        let bounds = CGRect(origin: .zero, size: size)
                        ctx.beginPage(withBounds: bounds, pageInfo: [:])
                        let cg = ctx.cgContext
                        cg.saveGState()
                        cg.translateBy(x: 0, y: size.height)
                        cg.scaleBy(x: 1, y: -1)
                        page.drawUpright(in: cg, box: .cropBox)
                        cg.restoreGState()

                        let existing = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        guard existing.isEmpty else {
                            pageTexts.append(existing)
                            return
                        }
                        let boxes = page.renderedImage(maxPixelEdge: 3000, scale: 3)?.cgImage.map { recognizeBoxes(in: $0) } ?? []
                        ImagesToPDF.drawInvisibleText(boxes, in: bounds)
                        pageTexts.append(boxes.map(\.string).joined(separator: "\n"))
                    }
                }
            }
            if cancelled { throw CancellationError() }
            guard let output = PDFDocument(url: tempURL), output.pageCount > 0 else { throw OCRError.writeFailed }
            output.documentAttributes = source.documentAttributes
            guard PDFProtection.write(output, to: outputURL, protection: protection) else { throw OCRError.writeFailed }
            return pageTexts.joined(separator: "\n\n")
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Concatenated plain text for all pages in order.
    static func recognizeAll(_ images: [UIImage]) async -> String {
        let detailed = await recognizeAllDetailed(images)
        return detailed
            .map { $0.map(\.string).joined(separator: "\n") }
            .joined(separator: "\n\n")
    }
}
