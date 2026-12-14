import Foundation
import PDFKit

/// Streams an on-device summary of a `Document` using the Foundation Models framework.
///
/// Source-of-truth for the summary is the PDF's embedded text via PDFKit.
/// When that's empty (typical for image-only scans), falls back to the
/// `ocrText` we captured at scan time so AI features work end-to-end on
/// scanned documents.
@MainActor
@Observable
final class DocumentSummarizer {
    enum State {
        case idle
        case loading
        case condensing(part: Int, of: Int)
        case streaming(String)
        case done(String)
        case failed(String)
    }

    /// Character cap per request. Longer documents are summarised part by
    /// part and the part summaries are then summarised together.
    private static let onDeviceTextBudget = 6_000
    private static let cloudTextBudget = 150_000
    private static let onDeviceMaxParts = 24
    private static let cloudMaxParts = 6

    private(set) var state: State = .idle
    private(set) var coversPartOfDocument = false
    private var task: Task<Void, Never>?

    func summarize(_ document: Document) {
        task?.cancel()
        state = .loading
        coversPartOfDocument = false
        let url = document.fileURL
        let title = document.title
        let ocrFallback = document.ocrText ?? LockedTextStore.text(for: url)
        let pageCount = document.pageCount

        task = Task { [weak self] in
            guard let self else { return }
            // `PDFDocument.string` walks every page; keep it off the main thread.
            let loaded = await Task.detached(priority: .userInitiated) {
                DocumentText.load(at: url, fallback: ocrFallback)
            }.value
            if Task.isCancelled { return }
            let text = loaded.text

            guard !loaded.locked else {
                AIAnalyticsRun.unavailable(.summarize, reason: "locked")
                self.state = .failed(DocumentText.lockedMessage)
                return
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                AIAnalyticsRun.unavailable(.summarize, reason: "no_text")
                self.state = .failed("This PDF doesn't contain extractable text. Try re-scanning the document.")
                return
            }

            let generator: any AIGenerator
            do {
                generator = try AIEngine.resolve()
            } catch {
                AIAnalyticsRun.unavailable(.summarize, error: error)
                self.state = .failed(AIError.from(error).userMessage)
                return
            }
            let budget = generator.textBudget(onDevice: Self.onDeviceTextBudget, cloud: Self.cloudTextBudget)
            let analytics = AIAnalyticsRun(.summarize, backend: generator.backend, [.pageBucket: AppAnalytics.pageBucket(pageCount)])

            do {
                try await self.run(generator: generator, title: title, text: text, budget: budget)
                self.report(analytics)
            } catch is CancellationError {
                analytics.cancelled()
                return
            } catch let error as AIError {
                if Task.isCancelled { analytics.cancelled(); return }
                // Dense scripts (CJK, Arabic) can blow the token budget at
                // 6k characters; retry once with half the text.
                if case .contextTooLong = error {
                    do {
                        try await self.run(generator: generator, title: title, text: text, budget: budget / 2)
                        self.report(analytics)
                        return
                    } catch {
                        if Task.isCancelled { analytics.cancelled(); return }
                        analytics.failed(error)
                        self.state = .failed(Self.message(for: error))
                        return
                    }
                }
                analytics.failed(error)
                self.state = .failed(Self.message(for: error))
            } catch {
                if Task.isCancelled { analytics.cancelled(); return }
                analytics.failed(error)
                self.state = .failed(Self.message(for: error))
            }
        }
    }

    private func run(generator: any AIGenerator, title: String, text: String, budget: Int) async throws {
        let parts = Self.chunks(of: text, size: budget)
        let maxParts = generator.textBudget(onDevice: Self.onDeviceMaxParts, cloud: Self.cloudMaxParts)
        let used = Array(parts.prefix(maxParts))
        coversPartOfDocument = parts.count > used.count

        let instructions = """
            You are a precise document summarizer. Produce a concise summary in 3 to 5 sentences, \
            followed by 4 bullet points covering the most important takeaways. Use plain prose. \
            Do not invent facts; only summarize what's in the document.
            """

        let prompt: String
        if used.count <= 1 {
            prompt = "Title: \(title)\n\nDocument text:\n\n\(used.first ?? "")"
        } else {
            let partInstructions = """
                You condense one part of a longer document. Write a dense summary of this part \
                in at most 8 sentences, keeping names, numbers, dates and conclusions. \
                Do not invent facts.
                """
            var notes: [String] = []
            for (index, part) in used.enumerated() {
                try Task.checkCancellation()
                state = .condensing(part: index + 1, of: used.count)
                let note = try await generator.respond(
                    instructions: partInstructions,
                    prompt: "Title: \(title)\n\nPart \(index + 1) of \(used.count):\n\n\(part)"
                )
                notes.append(note.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            try Task.checkCancellation()
            let combined = notes.joined(separator: "\n\n")
            if combined.count > budget { coversPartOfDocument = true }
            prompt = "Title: \(title)\n\nSummaries of consecutive parts of the document:\n\n\(String(combined.prefix(budget)))"
        }

        var accumulated = ""
        for try await partial in generator.stream(instructions: instructions, prompt: prompt) {
            if Task.isCancelled { return }
            accumulated = partial
            state = .streaming(accumulated)
        }
        if Task.isCancelled { return }
        state = .done(accumulated)
    }

    private func report(_ analytics: AIAnalyticsRun) {
        if case .done(let text) = state {
            analytics.succeeded(outputChars: text.count)
            EntitlementStore.shared.recordUse(.aiAction)
        } else {
            analytics.cancelled()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        state = .idle
    }

    private static func message(for error: Error) -> String {
        let ai = AIError.from(error)
        switch ai {
        case .contextTooLong:
            return "This document is too long to summarize. Try a shorter PDF."
        case .refused:
            return "The model declined to summarize this document."
        default:
            return ai.userMessage
        }
    }

    nonisolated private static func chunks(of text: String, size: Int) -> [String] {
        guard size > 0, text.count > size else { return [text] }
        var result: [String] = []
        var rest = text[...]
        while !rest.isEmpty {
            var end = rest.index(rest.startIndex, offsetBy: size, limitedBy: rest.endIndex) ?? rest.endIndex
            if end < rest.endIndex,
               let space = rest[..<end].lastIndex(where: { $0.isWhitespace }),
               rest.distance(from: rest.startIndex, to: space) > size / 2 {
                end = space
            }
            result.append(String(rest[..<end]))
            rest = rest[end...]
        }
        return result
    }
}
