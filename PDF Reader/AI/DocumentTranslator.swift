import Foundation
import OSLog
import PDFKit
import SwiftData
import UIKit

/// Console.app filter: `subsystem:com.pdfreader.ai category:Translator`
nonisolated private let translatorLog = Logger(subsystem: "com.pdfreader.ai", category: "Translator")

/// Translates a `Document` and produces a new PDF that mirrors the original's
/// visual layout — images, tables, page structure are preserved by drawing
/// the source page as the background; original text is masked with white and
/// the translated text is drawn into the exact same line bounding boxes.
///
/// Translation is done page-by-page using `PDFPage.selectionsByLine()` to
/// recover each line's text + bbox. Each page's lines are translated in a
/// single batch through a fresh `LanguageModelSession` (with a delimiter the
/// model is asked to preserve) so the count of input lines matches the
/// output. If counts diverge, the implementation falls back to per-line
/// translation for that page.
@MainActor
@Observable
final class DocumentTranslator {
    enum State: Equatable {
        case idle
        case extracting
        case translating(progress: Double, currentPage: Int, totalPages: Int)
        case rendering
        case ready(translatedURL: URL, pageCount: Int)
        case failed(String)
    }

    /// Per-batch character cap. Translation output often expands ~30% from the
    /// source, so this is conservative against the 4,096-token context window.
    private static let onDevicePerCallCharBudget = 2_400
    /// Kept small on purpose. A whole page per request (the old 12,000) took
    /// 15 to 20 seconds to come back and regularly overran the reply limit,
    /// which then fell back to one request per line: a three-page document sat
    /// on "Page 0 of 3 · 0%" for minutes. Small batches return in a few
    /// seconds each, so progress moves from the start.
    private static let cloudPerCallCharBudget = 1_800
    /// Upper bound on lines per request, so a page of very short lines (a
    /// table) still fits the reply limit.
    private static let maxLinesPerBatch = 30
    /// Requests in flight at once. The on-device model is single-session.
    private static let cloudConcurrency = 4
    /// With no batch finishing for this long the run is treated as stuck.
    private static let stallTimeout: TimeInterval = 75

    private(set) var state: State = .idle
    private(set) var untranslatedPageCount = 0
    private var progress: TranslationProgress?
    private var task: Task<Void, Never>?
    private var pendingURL: URL?
    private var activeRun: AIAnalyticsRun?
    private var watchdog: Task<Void, Never>?
    private var lastProgressAt = Date()

    /// One request's worth of lines from one page.
    private struct Batch {
        let page: Int
        let start: Int
        let lines: [String]
    }

    private struct TranslationProgress {
        let sourceURL: URL
        let language: TranslationLanguage
        let pageLines: [[LineInfo]]
        let batches: [Batch]
        var results: [Int: [String]]
    }

    func translate(_ document: Document, to language: TranslationLanguage, resume: Bool = false) {
        cancelCurrent()
        state = .extracting
        untranslatedPageCount = 0

        let sourceURL = document.fileURL
        let runID = String(UUID().uuidString.prefix(8))
        translatorLog.notice("[\(runID, privacy: .public)] translate start: doc=\(document.title, privacy: .public) size=\(document.fileSize) language=\(language.displayName, privacy: .public) resume=\(resume)")

        guard let pdf = PDFDocument.opened(at: sourceURL) else {
            translatorLog.error("[\(runID, privacy: .public)] PDFDocument(url:) returned nil for \(sourceURL.lastPathComponent, privacy: .public)")
            state = .failed("Couldn't read the source PDF.")
            return
        }
        guard !pdf.isLocked else {
            translatorLog.error("[\(runID, privacy: .public)] source PDF is locked")
            state = .failed(DocumentText.lockedMessage)
            return
        }
        let protection = PDFProtection(document: pdf, url: sourceURL)
        do {
            try protection.require(.copyText)
        } catch {
            translatorLog.error("[\(runID, privacy: .public)] source PDF doesn't allow copying text")
            state = .failed(error.localizedDescription)
            return
        }
        guard pdf.pageCount > 0 else {
            translatorLog.error("[\(runID, privacy: .public)] source PDF has 0 pages")
            state = .failed("This document has no pages.")
            return
        }
        let pageCount = pdf.pageCount
        translatorLog.notice("[\(runID, privacy: .public)] source PDF: pageCount=\(pageCount)")

        let languageName = language.displayName
        let isRTL = language.isRTL
        // Scratch output lives in tmp, not the iCloud-synced library folder:
        // a file there uploads during review and is orphaned forever if the
        // app is killed before Save/Discard. `saveToLibrary` copies across
        // volumes when a plain move isn't possible.
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "translation-\(UUID().uuidString).pdf")

        let generator: any AIGenerator
        do {
            generator = try AIEngine.resolve()
        } catch {
            AIAnalyticsRun.unavailable(.translate, error: error)
            state = .failed(AIError.from(error).userMessage)
            return
        }
        activeRun = AIAnalyticsRun(.translate, backend: generator.backend, [
            .language: language.rawValue,
            .pageBucket: AppAnalytics.pageBucket(pageCount),
        ])

        let saved: TranslationProgress?
        if resume, let previous = progress, previous.sourceURL == sourceURL, previous.language == language {
            saved = previous
        } else {
            saved = nil
            progress = nil
        }

        startWatchdog()
        task = Task { [weak self] in
            guard let self else { return }

            let allPageLines: [[LineInfo]]
            let batches: [Batch]
            if let saved {
                translatorLog.notice("[\(runID, privacy: .public)] resuming: \(saved.results.count)/\(saved.batches.count) batch(es) already translated")
                allPageLines = saved.pageLines
                batches = saved.batches
            } else {
                // 1. Extract line-level text + bbox from every page.
                translatorLog.notice("[\(runID, privacy: .public)] extraction phase begin")
                let extractStart = Date()
                let extracted: [[LineInfo]] = await Task.detached(priority: .userInitiated) {
                    Self.extractAllPageLines(from: sourceURL, pageCount: pageCount, runID: runID)
                }.value
                let lineCount = extracted.reduce(0) { $0 + $1.count }
                translatorLog.notice("[\(runID, privacy: .public)] extraction phase done in \(Self.elapsed(extractStart))ms — pages=\(extracted.count) lines=\(lineCount)")

                if lineCount == 0 {
                    translatorLog.error("[\(runID, privacy: .public)] no extractable text found in any page")
                    self.finishRun(label: "no_text")
                    self.state = .failed("This document has no extractable text. Try a PDF with selectable text.")
                    return
                }
                if Task.isCancelled { return }

                let budget = generator.textBudget(onDevice: Self.onDevicePerCallCharBudget, cloud: Self.cloudPerCallCharBudget)
                var made: [Batch] = []
                for (pageIndex, lines) in extracted.enumerated() {
                    made.append(contentsOf: Self.batches(for: lines.map { $0.text }, page: pageIndex, budget: budget))
                }
                allPageLines = extracted
                batches = made
                self.progress = TranslationProgress(
                    sourceURL: sourceURL, language: language,
                    pageLines: extracted, batches: made, results: [:]
                )
            }

            let totalLines = allPageLines.reduce(0) { $0 + $1.count }
            let totalChars = allPageLines.reduce(0) { acc, page in
                acc + page.reduce(0) { $0 + $1.text.count }
            }
            if Task.isCancelled { return }

            // 2. Translate in small batches, several at a time, and report
            // progress as each one lands rather than once per page. A batch
            // that still fails after its retries keeps its original text and
            // the run carries on; Try Again only redoes those batches.
            var results = self.progress?.results ?? [:]
            let pending = batches.indices.filter { results[$0] == nil }
            let concurrency = generator.backend == .cloud ? Self.cloudConcurrency : 1
            let batchTotal = batches.count
            var doneLines = batches.indices.filter { results[$0] != nil }.reduce(0) { $0 + batches[$1].lines.count }
            var furthestPage = 1
            var lastError: AIError?
            var stopError: AIError?
            self.lastProgressAt = Date()
            self.state = .translating(
                progress: min(Double(doneLines) / Double(max(totalLines, 1)), 1),
                currentPage: 1,
                totalPages: pageCount
            )
            translatorLog.notice("[\(runID, privacy: .public)] translating \(pending.count) of \(batchTotal) batch(es), \(concurrency) at a time")

            await withTaskGroup(of: (Int, [String]?, AIError?).self) { group in
                var cursor = 0
                while cursor < min(concurrency, pending.count) {
                    let index = pending[cursor]
                    let lines = batches[index].lines
                    let page = batches[index].page
                    group.addTask {
                        await Self.runBatch(
                            index: index, lines: lines, generator: generator, languageName: languageName,
                            runID: runID, pageIndex: page + 1, batchTotal: batchTotal
                        )
                    }
                    cursor += 1
                }
                while let (index, result, error) = await group.next() {
                    if Task.isCancelled {
                        group.cancelAll()
                        return
                    }
                    let batch = batches[index]
                    if let result {
                        results[index] = result
                        self.progress?.results[index] = result
                    } else if let error {
                        lastError = error
                        if Self.stopsRun(error) {
                            stopError = error
                            group.cancelAll()
                            return
                        }
                    }
                    doneLines += batch.lines.count
                    furthestPage = max(furthestPage, batch.page + 1)
                    self.lastProgressAt = Date()
                    self.state = .translating(
                        progress: min(Double(doneLines) / Double(max(totalLines, 1)), 1),
                        currentPage: min(furthestPage, pageCount),
                        totalPages: pageCount
                    )
                    if cursor < pending.count {
                        let nextIndex = pending[cursor]
                        let nextLines = batches[nextIndex].lines
                        let nextPage = batches[nextIndex].page
                        group.addTask {
                            await Self.runBatch(
                                index: nextIndex, lines: nextLines, generator: generator, languageName: languageName,
                                runID: runID, pageIndex: nextPage + 1, batchTotal: batchTotal
                            )
                        }
                        cursor += 1
                    }
                }
            }

            if Task.isCancelled {
                translatorLog.notice("[\(runID, privacy: .public)] cancelled during translation")
                return
            }
            if let failure = stopError ?? (results.isEmpty ? lastError : nil) {
                translatorLog.error("[\(runID, privacy: .public)] translation FAILED: \(String(describing: failure), privacy: .public)")
                self.finishRun(failure: failure)
                self.state = .failed(Self.message(for: failure))
                return
            }

            // Anything that didn't come back translated keeps its original text.
            var translatedTexts: [[String]] = allPageLines.map { $0.map { $0.text } }
            for (index, result) in results {
                let batch = batches[index]
                for (offset, text) in result.enumerated() where offset < batch.lines.count {
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        translatedTexts[batch.page][batch.start + offset] = text
                    }
                }
            }
            let untranslatedPages = Set(batches.indices.filter { results[$0] == nil }.map { batches[$0].page }).count

            // Pair each original bbox with its translation.
            var translatedPages: [[TranslatedSegment]] = []
            for (pageIndex, lines) in allPageLines.enumerated() {
                var segments: [TranslatedSegment] = []
                for (idx, line) in lines.enumerated() {
                    segments.append(TranslatedSegment(bbox: line.bbox, text: translatedTexts[pageIndex][idx]))
                }
                translatedPages.append(segments)
            }

            if Task.isCancelled { return }
            self.state = .rendering
            translatorLog.notice("[\(runID, privacy: .public)] render phase begin → \(tempURL.lastPathComponent, privacy: .public)")

            // 3. Render the translated PDF using the source layout as background.
            let renderStart = Date()
            let render = await Task.detached(priority: .userInitiated) {
                Self.renderPDF(
                    sourceURL: sourceURL,
                    translatedPages: translatedPages,
                    isRTL: isRTL,
                    protection: protection,
                    destinationURL: tempURL,
                    runID: runID
                )
            }.value

            if Task.isCancelled {
                translatorLog.notice("[\(runID, privacy: .public)] cancelled during render")
                if let url = render?.url {
                    try? FileManager.default.removeItem(at: url)
                    DocumentPasswordStore.remove(for: url)
                }
                return
            }
            guard let render else {
                translatorLog.error("[\(runID, privacy: .public)] renderPDF returned nil")
                self.finishRun(label: "render_failed")
                self.state = .failed("Couldn't render the translated PDF.")
                return
            }
            translatorLog.notice("[\(runID, privacy: .public)] render phase done in \(Self.elapsed(renderStart))ms — pageCount=\(render.pageCount) untranslatedPages=\(untranslatedPages)")

            self.pendingURL = render.url
            self.untranslatedPageCount = untranslatedPages
            self.state = .ready(translatedURL: render.url, pageCount: render.pageCount)
            self.activeRun?.succeeded(outputChars: totalChars)
            self.activeRun = nil
            translatorLog.notice("[\(runID, privacy: .public)] translate complete")
        }
    }

    private static func runBatch(
        index: Int,
        lines: [String],
        generator: any AIGenerator,
        languageName: String,
        runID: String,
        pageIndex: Int,
        batchTotal: Int
    ) async -> (Int, [String]?, AIError?) {
        do {
            let result = try await translateBatch(
                lines: lines, generator: generator, languageName: languageName,
                runID: runID, pageIndex: pageIndex, batchIndex: index + 1, batchTotal: batchTotal
            )
            return (index, result, nil)
        } catch is CancellationError {
            return (index, nil, nil)
        } catch {
            translatorLog.error("[\(runID, privacy: .public)] page \(pageIndex) batch \(index + 1)/\(batchTotal) left untranslated: \(String(describing: error), privacy: .public)")
            return (index, nil, AIError.from(error))
        }
    }

    private static func stopsRun(_ error: AIError) -> Bool {
        switch error {
        case .offline, .consentRequired, .notConfigured: return true
        case .server(let status, _): return status == 401
        default: return false
        }
    }

    nonisolated private static func elapsed(_ from: Date) -> Int {
        Int(Date().timeIntervalSince(from) * 1000)
    }

    @discardableResult
    func saveToLibrary(
        sourceDocument: Document,
        language: TranslationLanguage,
        in context: ModelContext
    ) -> Document? {
        guard case .ready(let url, let pageCount) = state else { return nil }
        let id = UUID()
        let filename = "\(id.uuidString).pdf"
        let destination = DocumentStorage.pdfStorageDirectory.appending(path: filename)
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            try? FileManager.default.copyItem(at: url, to: destination)
            try? FileManager.default.removeItem(at: url)
        }
        DocumentPasswordStore.moveSecrets(from: url, to: destination)
        DocumentPasswordStore.remove(for: url)
        let fileSize = (try? FileManager.default
            .attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0

        let document = Document(
            id: id,
            title: "\(sourceDocument.title) (\(language.displayName))",
            filename: filename,
            fileSize: fileSize,
            pageCount: pageCount
        )
        if let pdf = PDFDocument.opened(at: destination), let body = pdf.string {
            if pdf.isEncrypted {
                LockedTextStore.store(body, for: destination)
            } else {
                document.ocrText = body
            }
        }
        context.insert(document)
        pendingURL = nil
        progress = nil
        untranslatedPageCount = 0
        state = .idle
        EntitlementStore.shared.recordUse(.aiAction)
        AppAnalytics.log(.aiResultAction, [.aiAction: AnalyticsAIAction.translate.rawValue, .action: "save_to_library"])
        return document
    }

    func discard() {
        if pendingURL != nil {
            AppAnalytics.log(.aiResultAction, [.aiAction: AnalyticsAIAction.translate.rawValue, .action: "discard"])
        }
        if let url = pendingURL {
            try? FileManager.default.removeItem(at: url)
            DocumentPasswordStore.remove(for: url)
            pendingURL = nil
        }
        state = .idle
    }

    func cancel() {
        cancelCurrent()
        discard()
    }

    private func finishRun(failure: Error) {
        activeRun?.failed(failure)
        activeRun = nil
    }

    private func finishRun(label: String) {
        if let run = activeRun {
            AppAnalytics.log(.aiFailed, [
                .aiAction: run.action.rawValue,
                .aiBackend: run.backend?.rawValue ?? "none",
                .errorType: label,
                .durationMs: AppAnalytics.milliseconds(since: run.start),
            ])
        }
        activeRun = nil
    }

    /// Fails a run that has stopped making progress, so the user gets an
    /// explanation and a Retry button instead of an endless spinner.
    private func startWatchdog() {
        watchdog?.cancel()
        lastProgressAt = Date()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                switch self.state {
                case .extracting, .translating:
                    if Date().timeIntervalSince(self.lastProgressAt) > Self.stallTimeout {
                        self.task?.cancel()
                        self.task = nil
                        self.finishRun(label: "stalled")
                        self.state = .failed("Translation is taking too long. Check your internet connection and try again.")
                        return
                    }
                case .rendering:
                    continue
                case .idle, .ready, .failed:
                    return
                }
            }
        }
    }

    private func cancelCurrent() {
        watchdog?.cancel()
        watchdog = nil
        task?.cancel()
        task = nil
        activeRun?.cancelled()
        activeRun = nil
        if let url = pendingURL {
            try? FileManager.default.removeItem(at: url)
            DocumentPasswordStore.remove(for: url)
            pendingURL = nil
        }
    }

    // MARK: - Extraction

    private struct LineInfo {
        let text: String
        let bbox: CGRect
    }

    private struct TranslatedSegment {
        let bbox: CGRect
        let text: String
    }

    nonisolated private static func extractAllPageLines(
        from sourceURL: URL,
        pageCount: Int,
        runID: String
    ) -> [[LineInfo]] {
        guard let pdf = PDFDocument.opened(at: sourceURL) else {
            translatorLog.error("[\(runID, privacy: .public)] extractAllPageLines: PDFDocument init failed")
            return []
        }
        var result: [[LineInfo]] = []
        for i in 0..<pageCount {
            guard let page = pdf.page(at: i) else {
                translatorLog.error("[\(runID, privacy: .public)] page \(i + 1): pdf.page(at:) returned nil")
                result.append([])
                continue
            }
            // `selectionsByLine()` lives on `PDFSelection`, so first ask the
            // page for a selection covering its full media box, then break
            // that into per-line selections.
            let pageBounds = page.bounds(for: .mediaBox)
            guard let pageSelection = page.selection(for: pageBounds) else {
                translatorLog.notice("[\(runID, privacy: .public)] page \(i + 1): page.selection(for:) returned nil — likely no selectable text")
                result.append([])
                continue
            }
            let perLine = pageSelection.selectionsByLine()
            var lines: [LineInfo] = []
            var skipped = 0
            for selection in perLine {
                guard let raw = selection.string else { skipped += 1; continue }
                let trimmed = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                guard !trimmed.isEmpty else { skipped += 1; continue }
                let bbox = selection.bounds(for: page)
                guard bbox.width > 0, bbox.height > 0 else { skipped += 1; continue }
                lines.append(LineInfo(text: trimmed, bbox: bbox))
            }
            translatorLog.debug("[\(runID, privacy: .public)] page \(i + 1): selections=\(perLine.count) kept=\(lines.count) skipped=\(skipped)")
            result.append(lines)
        }
        return result
    }

    // MARK: - Translation

    /// Marker we ask the model to keep intact between source segments. The
    /// pipe-on-its-own-line shape is rare enough in prose to survive most
    /// translations.
    private static let lineSeparator = "\n|||\n"

    /// Cuts one page's lines into requests that stay within `budget`
    /// characters and `maxLinesPerBatch` lines.
    private static func batches(for lines: [String], page: Int, budget: Int) -> [Batch] {
        var result: [Batch] = []
        var current: [String] = []
        var currentStart = 0
        var currentSize = 0
        for (index, line) in lines.enumerated() {
            let cost = line.count + lineSeparator.count
            if !current.isEmpty, currentSize + cost > budget || current.count >= maxLinesPerBatch {
                result.append(Batch(page: page, start: currentStart, lines: current))
                current = []
                currentSize = 0
                currentStart = index
            }
            current.append(line)
            currentSize += cost
        }
        if !current.isEmpty {
            result.append(Batch(page: page, start: currentStart, lines: current))
        }
        return result
    }

    /// Retries with exponential backoff the failures that usually clear on
    /// their own (a dropped connection, a busy on-device model). The cloud
    /// client already retries busy replies itself, honouring `retry-after`.
    /// Anything else is thrown straight away.
    private static func respondWithRetry(
        generator: any AIGenerator,
        instructions: String,
        prompt: String
    ) async throws -> String {
        var attempt = 0
        while true {
            attempt += 1
            do {
                return try await generator.respond(instructions: instructions, prompt: prompt)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let retryable: Bool
                switch AIError.from(error) {
                case .network: retryable = true
                case .busy: retryable = generator.backend == .onDevice
                default: retryable = false
                }
                guard retryable, attempt < 3 else { throw error }
                try await Task.sleep(for: .seconds(pow(2, Double(attempt))))
            }
        }
    }

    private static func translateBatch(
        lines: [String],
        generator: any AIGenerator,
        languageName: String,
        runID: String,
        pageIndex: Int,
        batchIndex: Int,
        batchTotal: Int
    ) async throws -> [String] {
        let tag = "[\(runID)] page \(pageIndex) batch \(batchIndex)/\(batchTotal)"
        let batchChars = lines.reduce(0) { $0 + $1.count }

        if lines.count == 1 {
            translatorLog.debug("\(tag, privacy: .public): single-line path (chars=\(batchChars))")
            let started = Date()
            do {
                let translated = try await translateSingleLine(
                    lines[0],
                    generator: generator,
                    languageName: languageName,
                    runID: runID,
                    label: "\(tag) (single)"
                )
                translatorLog.debug("\(tag, privacy: .public): single-line success in \(Self.elapsed(started))ms")
                return [translated]
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as AIError {
                // One oversized or blocked "line" (PDFKit sometimes returns a
                // whole column as a single selection) must not abort the whole
                // document. Keep the original text for it, matching the
                // per-line fallback path below.
                switch error {
                case .contextTooLong, .blocked, .refused:
                    translatorLog.error("\(tag, privacy: .public): single-line skipped (\(String(describing: error), privacy: .public)) — keeping original")
                    return [lines[0]]
                default:
                    translatorLog.error("\(tag, privacy: .public): single-line FAILED: \(String(describing: error), privacy: .public)")
                    throw error
                }
            } catch {
                translatorLog.error("\(tag, privacy: .public): single-line FAILED: \(String(describing: error), privacy: .public)")
                throw error
            }
        }

        let joined = lines.joined(separator: lineSeparator)
        translatorLog.debug("\(tag, privacy: .public): batched (lines=\(lines.count) chars=\(batchChars) prompt=\(joined.count))")

        let instructions = """
            Translate each segment of text into \(languageName). The segments are \
            separated by the marker "|||" on its own line. Output the translations \
            in the same order, separated by the same "|||" marker on its own line. \
            Reply with only the translations: no commentary, no labels, no extra \
            text. Keep proper nouns, IDs, codes, dates, and numbers unchanged.
            """

        let started = Date()
        let response: String
        do {
            response = try await respondWithRetry(generator: generator, instructions: instructions, prompt: joined)
        } catch {
            translatorLog.error("\(tag, privacy: .public): batched call FAILED in \(Self.elapsed(started))ms: \(String(describing: error), privacy: .public)")
            throw error
        }
        translatorLog.debug("\(tag, privacy: .public): batched call done in \(Self.elapsed(started))ms (responseChars=\(response.count))")

        // Split on the bare marker and trim, so a reply that puts the marker
        // on the same line as text, or ends with one, still lines up.
        var parts = response
            .components(separatedBy: "|||")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        while parts.count > lines.count, parts.last?.isEmpty == true { parts.removeLast() }
        while parts.count > lines.count, parts.first?.isEmpty == true { parts.removeFirst() }

        if parts.count == lines.count {
            return parts
        }

        // Mismatch. Halve the batch and try again before resorting to one
        // request per line: a 30-line batch costs a handful of extra requests
        // this way instead of thirty.
        if lines.count > 4 {
            translatorLog.notice("\(tag, privacy: .public): delimiter mismatch (sent=\(lines.count) got=\(parts.count)), splitting the batch")
            let middle = lines.count / 2
            let first = try await translateBatch(
                lines: Array(lines[..<middle]), generator: generator, languageName: languageName,
                runID: runID, pageIndex: pageIndex, batchIndex: batchIndex, batchTotal: batchTotal
            )
            if Task.isCancelled { throw CancellationError() }
            let second = try await translateBatch(
                lines: Array(lines[middle...]), generator: generator, languageName: languageName,
                runID: runID, pageIndex: pageIndex, batchIndex: batchIndex, batchTotal: batchTotal
            )
            return first + second
        }

        translatorLog.notice("\(tag, privacy: .public): delimiter mismatch (sent=\(lines.count) got=\(parts.count)), per-line fallback")
        var fallback: [String] = []
        for (idx, line) in lines.enumerated() {
            if Task.isCancelled { return fallback }
            do {
                let translated = try await translateSingleLine(
                    line,
                    generator: generator,
                    languageName: languageName,
                    runID: runID,
                    label: "\(tag) fallback \(idx + 1)/\(lines.count)"
                )
                fallback.append(translated)
            } catch {
                translatorLog.error("\(tag, privacy: .public) fallback line \(idx + 1) FAILED: \(String(describing: error), privacy: .public) — keeping original")
                fallback.append(line)
            }
        }
        return fallback
    }

    private static func translateSingleLine(
        _ line: String,
        generator: any AIGenerator,
        languageName: String,
        runID: String,
        label: String
    ) async throws -> String {
        let instructions = """
            Translate the user's text into \(languageName). Reply with only the \
            translation: no commentary, no labels. Keep proper nouns, codes, IDs, \
            dates, and numbers unchanged.
            """
        let started = Date()
        do {
            let response = try await respondWithRetry(generator: generator, instructions: instructions, prompt: line)
            translatorLog.debug("\(label, privacy: .public): ok in \(Self.elapsed(started))ms (in=\(line.count) out=\(response.count))")
            return response.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            translatorLog.error("\(label, privacy: .public): FAILED in \(Self.elapsed(started))ms: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    private static func message(for error: Error) -> String {
        let ai = AIError.from(error)
        switch ai {
        case .contextTooLong:
            return "A line on this page was too large to translate."
        case .blocked:
            return "Translation was blocked by the model's safety filters."
        default:
            return ai.userMessage
        }
    }

    // MARK: - Rendering

    /// Re-renders each source page into a new PDF: original page is drawn as
    /// the background (preserves images, tables, vector content), and each
    /// translated line is masked + redrawn at its source bounding box.
    nonisolated private static func renderPDF(
        sourceURL: URL,
        translatedPages: [[TranslatedSegment]],
        isRTL: Bool,
        protection: PDFProtection,
        destinationURL: URL,
        runID: String
    ) -> (url: URL, pageCount: Int)? {
        guard let pdf = PDFDocument.opened(at: sourceURL), pdf.pageCount > 0 else {
            translatorLog.error("[\(runID, privacy: .public)] renderPDF: failed to open source PDF")
            return nil
        }
        guard let firstPage = pdf.page(at: 0) else {
            translatorLog.error("[\(runID, privacy: .public)] renderPDF: first page nil")
            return nil
        }
        let firstBounds = CGRect(origin: .zero, size: firstPage.displaySize(for: .cropBox))

        let renderer = UIGraphicsPDFRenderer(bounds: firstBounds)
        let data = renderer.pdfData { ctx in
            for pageIndex in 0..<pdf.pageCount {
                guard let page = pdf.page(at: pageIndex) else {
                    translatorLog.error("[\(runID, privacy: .public)] renderPDF: page \(pageIndex + 1) nil")
                    continue
                }
                let pageSize = page.displaySize(for: .cropBox)
                ctx.beginPage(withBounds: CGRect(origin: .zero, size: pageSize), pageInfo: [:])
                let cg = ctx.cgContext

                // 1. Draw the original page upright as background. Display
                // space is bottom-up; UIGraphicsPDFRenderer's context is
                // top-down, so flip first.
                cg.saveGState()
                cg.translateBy(x: 0, y: pageSize.height)
                cg.scaleBy(x: 1, y: -1)
                page.drawUpright(in: cg, box: .cropBox)
                cg.restoreGState()

                // 2. Overlay translated text in UIKit top-down coords.
                let segments = pageIndex < translatedPages.count
                    ? translatedPages[pageIndex]
                    : []
                for segment in segments {
                    let display = page.displayRect(fromPage: segment.bbox, box: .cropBox)
                    guard !display.isNull, display.width > 0, display.height > 0 else { continue }
                    let topDown = CGRect(
                        x: display.minX,
                        y: pageSize.height - display.maxY,
                        width: display.width,
                        height: display.height
                    )
                    drawTranslatedSegment(
                        text: segment.text,
                        bbox: topDown,
                        isRTL: isRTL
                    )
                }
                translatorLog.debug("[\(runID, privacy: .public)] renderPDF: page \(pageIndex + 1) painted (\(segments.count) segments)")
            }
        }

        if protection.isEncrypted {
            guard let output = PDFDocument(data: data),
                  PDFProtection.write(output, to: destinationURL, protection: protection)
            else {
                translatorLog.error("[\(runID, privacy: .public)] renderPDF: protected write FAILED")
                return nil
            }
        } else {
            do {
                try data.write(to: destinationURL)
            } catch {
                translatorLog.error("[\(runID, privacy: .public)] renderPDF: data.write FAILED: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? 0
        translatorLog.notice("[\(runID, privacy: .public)] renderPDF: wrote \(bytes) bytes to \(destinationURL.lastPathComponent, privacy: .public)")
        return (destinationURL, pdf.pageCount)
    }

    nonisolated private static func drawTranslatedSegment(
        text: String,
        bbox: CGRect,
        isRTL: Bool
    ) {
        let mask = bbox.insetBy(dx: -1.5, dy: -1.5)

        // 1. Mask original text. White is the safest neutral cover for most
        // PDFs — tinted backgrounds (table fills) behind text get masked too,
        // but that's an unavoidable tradeoff for replacing rasterized glyphs.
        UIColor.white.setFill()
        UIBezierPath(rect: mask).fill()

        // 2. Auto-fit translated text into the original bbox.
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = isRTL ? .right : .left
        paragraph.lineBreakMode = .byClipping
        paragraph.baseWritingDirection = isRTL ? .rightToLeft : .leftToRight

        let baseFontSize = max(6, bbox.height * 0.78)
        let font = sizedFont(
            for: text,
            startingFontSize: baseFontSize,
            fittingWidth: bbox.width,
            minSize: 5
        )

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.black,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)

        // Center text vertically within the original line bbox.
        let lineHeight = font.lineHeight
        let drawY = bbox.minY + max(0, (bbox.height - lineHeight) / 2)
        let drawRect = CGRect(x: bbox.minX, y: drawY, width: bbox.width, height: lineHeight + 4)
        attributed.draw(in: drawRect)
    }

    /// Shrinks the font down to `minSize` if needed to keep the text on one
    /// line within `fittingWidth`. Translation often expands compared to the
    /// source — without this, lines would overflow into neighbours.
    nonisolated private static func sizedFont(
        for text: String,
        startingFontSize: CGFloat,
        fittingWidth: CGFloat,
        minSize: CGFloat
    ) -> UIFont {
        var size = startingFontSize
        while size > minSize {
            let font = UIFont.systemFont(ofSize: size)
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            if width <= fittingWidth { return font }
            size -= 0.5
        }
        return UIFont.systemFont(ofSize: minSize)
    }
}

enum TranslationLanguage: String, CaseIterable, Identifiable {
    case spanish, french, german, italian, portuguese
    case chinese, japanese, korean
    case hindi, arabic, russian
    case urdu, bengali, turkish, indonesian

    var id: Self { self }

    var displayName: String {
        switch self {
        case .spanish: "Spanish"
        case .french: "French"
        case .german: "German"
        case .italian: "Italian"
        case .portuguese: "Portuguese"
        case .chinese: "Chinese (Simplified)"
        case .japanese: "Japanese"
        case .korean: "Korean"
        case .hindi: "Hindi"
        case .arabic: "Arabic"
        case .russian: "Russian"
        case .urdu: "Urdu"
        case .bengali: "Bengali"
        case .turkish: "Turkish"
        case .indonesian: "Indonesian"
        }
    }

    var flag: String {
        switch self {
        case .spanish: "🇪🇸"
        case .french: "🇫🇷"
        case .german: "🇩🇪"
        case .italian: "🇮🇹"
        case .portuguese: "🇵🇹"
        case .chinese: "🇨🇳"
        case .japanese: "🇯🇵"
        case .korean: "🇰🇷"
        case .hindi: "🇮🇳"
        case .arabic: "🇸🇦"
        case .russian: "🇷🇺"
        case .urdu: "🇵🇰"
        case .bengali: "🇧🇩"
        case .turkish: "🇹🇷"
        case .indonesian: "🇮🇩"
        }
    }

    var isRTL: Bool {
        switch self {
        case .arabic, .urdu: true
        default: false
        }
    }
}
