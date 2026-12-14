import Foundation
import PDFKit

/// Multi-turn on-device chat session scoped to a single `Document`.
///
/// The session is seeded with the document text (PDF body, falling back to
/// `ocrText` or device-only text) when it fits the model's budget; longer
/// documents send the most relevant excerpts with each question instead.
/// Partial snapshots update the active assistant message so the UI sees the
/// response build up live.
@MainActor
@Observable
final class DocumentChat {
    enum Status: Equatable {
        case idle
        case sending
        case error(String)
    }

    struct Message: Identifiable, Equatable {
        let id = UUID()
        let role: Role
        var text: String
        var isStreaming: Bool = false
        var coversPartOfDocument = false

        enum Role: Equatable { case user, assistant }
    }

    private(set) var messages: [Message] = []
    private(set) var status: Status = .idle
    private(set) var hasRecordedUse: Bool
    private var session: (any AIChatSession)?
    private var unavailable: AIError?
    private var task: Task<Void, Never>?
    private var activeRun: AIAnalyticsRun?
    private let generator: (any AIGenerator)?
    private let title: String
    private let documentText: String
    private var seedBudget: Int
    private var excerptBudget: Int

    private static let onDeviceDocumentBudget = 6_000
    private static let cloudDocumentBudget = 120_000
    private static let onDeviceExcerptBudget = 3_000
    private static let cloudExcerptBudget = 24_000
    private static let minimumBudget = 1_000

    var backend: AIBackend? { session?.backend }

    private var usesExcerpts: Bool { documentText.count > seedBudget }

    /// Builds the chat from already-extracted text. Returns nil when the
    /// document has no usable text. Use `DocumentText.load(at:fallback:)` off
    /// the main thread to obtain `documentText`.
    init?(document: Document, documentText: String, useAlreadyRecorded: Bool = false) {
        guard !documentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        var resolved: (any AIGenerator)?
        var failure: AIError?
        do {
            resolved = try AIEngine.resolve()
        } catch {
            failure = AIError.from(error)
            AIAnalyticsRun.unavailable(.chat, error: error)
        }
        self.generator = resolved
        self.unavailable = failure
        self.title = document.title
        self.documentText = documentText
        self.hasRecordedUse = useAlreadyRecorded
        self.seedBudget = resolved?.textBudget(onDevice: Self.onDeviceDocumentBudget, cloud: Self.cloudDocumentBudget)
            ?? Self.onDeviceDocumentBudget
        self.excerptBudget = resolved?.textBudget(onDevice: Self.onDeviceExcerptBudget, cloud: Self.cloudExcerptBudget)
            ?? Self.onDeviceExcerptBudget
        makeSession()
    }

    private func makeSession() {
        guard let generator else {
            session = nil
            return
        }
        let context = usesExcerpts
            ? "The document is too long to include in full. Each question arrives with the most relevant excerpts from it; answer from those."
            : "Document content:\n\(documentText)"
        let instructions = """
            You are a precise assistant answering questions about a PDF document.
            Use ONLY the document content provided. If something isn't answerable from \
            the document, say so plainly — don't invent facts. Keep answers concise \
            unless the user asks for detail.

            Document title: \(title)

            \(context)
            """
        session = generator.makeChat(instructions: instructions)
    }

    private func shrinkContext() -> Bool {
        let seed = max(seedBudget / 2, Self.minimumBudget)
        let excerpt = max(excerptBudget / 2, Self.minimumBudget)
        guard seed < seedBudget || excerpt < excerptBudget else { return false }
        seedBudget = seed
        excerptBudget = excerpt
        makeSession()
        return true
    }

    /// Sends a user message and streams the assistant's response.
    func send(_ text: String, suggested: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if session == nil {
            status = .error((unavailable ?? .notConfigured).userMessage)
            return
        }
        activeRun?.cancelled()
        let userTurns = messages.filter { $0.role == .user }.count + 1
        activeRun = AIAnalyticsRun(.chat, backend: session?.backend, [
            .messageIndex: userTurns,
            .suggested: suggested,
            .queryLength: AppAnalytics.countBucket(trimmed.count),
        ])
        messages.append(Message(role: .user, text: trimmed))
        let assistant = Message(role: .assistant, text: "", isStreaming: true)
        messages.append(assistant)
        let assistantID = assistant.id

        status = .sending
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            await self.respond(to: trimmed, into: assistantID, retriesLeft: 3)
        }
    }

    private func respond(to question: String, into assistantID: UUID, retriesLeft: Int) async {
        var prompt = question
        let partial = usesExcerpts
        if partial {
            let text = documentText
            let budget = excerptBudget
            let excerpts = await Task.detached(priority: .userInitiated) {
                Self.excerpts(for: question, in: text, budget: budget)
            }.value
            if Task.isCancelled { return }
            prompt = "Relevant excerpts from the document:\n\n\(excerpts)\n\nQuestion: \(question)"
        }
        guard let session else { return }
        do {
            var accumulated = ""
            for try await partialText in session.stream(prompt) {
                if Task.isCancelled { return }
                accumulated = partialText
                updateMessage(id: assistantID) { $0.text = accumulated }
            }
            if Task.isCancelled { return }
            updateMessage(id: assistantID) {
                $0.isStreaming = false
                $0.coversPartOfDocument = partial
            }
            status = .idle
            activeRun?.succeeded(outputChars: accumulated.count)
            activeRun = nil
            if !hasRecordedUse, !accumulated.isEmpty {
                hasRecordedUse = true
                EntitlementStore.shared.recordUse(.aiAction)
            }
        } catch is CancellationError {
            return
        } catch let error as AIError {
            if Task.isCancelled { return }
            if case .contextTooLong = error, retriesLeft > 0, shrinkContext() {
                // The prompt or transcript outgrew the context window. A fresh
                // session with half as much document text drops older turns
                // and retries, down to a floor.
                updateMessage(id: assistantID) { $0.text = "" }
                await respond(to: question, into: assistantID, retriesLeft: retriesLeft - 1)
                return
            }
            removeMessage(id: assistantID)
            status = .error(Self.message(for: error))
            activeRun?.failed(error)
            activeRun = nil
        } catch {
            if Task.isCancelled { return }
            removeMessage(id: assistantID)
            status = .error(error.localizedDescription)
            activeRun?.failed(error)
            activeRun = nil
        }
    }

    func clearError() {
        if case .error = status { status = .idle }
    }

    /// Stops the in-flight reply. Leaves whatever streamed so far in place
    /// (or removes the empty bubble) and returns the composer to idle;
    /// otherwise the Stop button, disabled composer and blinking cursor
    /// stayed stuck until "New Conversation".
    func cancel() {
        task?.cancel()
        task = nil
        activeRun?.cancelled()
        activeRun = nil
        if let index = messages.lastIndex(where: { $0.isStreaming }) {
            if messages[index].text.isEmpty {
                messages.remove(at: index)
            } else {
                messages[index].isStreaming = false
            }
        }
        if status == .sending { status = .idle }
    }

    private func updateMessage(id: UUID, transform: (inout Message) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        transform(&messages[index])
    }

    private func removeMessage(id: UUID) {
        messages.removeAll { $0.id == id }
    }

    private static func message(for error: AIError) -> String {
        switch error {
        case .contextTooLong:
            return String(localized: "This question needs more of the document than the AI model can handle at once. Try a more specific question or start a new conversation.")
        case .refused:
            return "The model declined to answer that question."
        default:
            return error.userMessage
        }
    }

    nonisolated static func excerpts(for question: String, in text: String, budget: Int) -> String {
        let chunkSize = 1_500
        var chunks: [String] = []
        var rest = text[...]
        while !rest.isEmpty {
            let end = rest.index(rest.startIndex, offsetBy: chunkSize, limitedBy: rest.endIndex) ?? rest.endIndex
            chunks.append(String(rest[..<end]))
            rest = rest[end...]
        }
        let slots = max(1, budget / chunkSize)
        guard chunks.count > slots else { return String(text.prefix(budget)) }

        let terms = Set(LibrarySearchIndex.tokenize(question))
        let scores: [Int] = chunks.map { chunk in
            guard !terms.isEmpty else { return 0 }
            let tokens = LibrarySearchIndex.tokenize(chunk)
            let total = tokens.filter { terms.contains($0) }.count
            let distinct = Set(tokens).intersection(terms).count
            return distinct * 1_000 + total
        }
        let chosen: [Int]
        if scores.allSatisfy({ $0 == 0 }) {
            chosen = (0..<slots).map { $0 * chunks.count / slots }
        } else {
            chosen = chunks.indices
                .sorted { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
                .prefix(slots)
                .sorted()
        }
        let joined = chosen.map { chunks[$0] }.joined(separator: "\n[…]\n")
        return String(joined.prefix(budget))
    }
}

nonisolated enum DocumentText {
    static var lockedMessage: String {
        String(localized: "This PDF is password-protected. Open it in the Reader and unlock it first.")
    }

    static func load(at url: URL, fallback: String?) -> (text: String, locked: Bool) {
        guard let pdf = PDFDocument.opened(at: url) else { return (fallback ?? "", false) }
        if pdf.isLocked { return ("", true) }
        if let body = pdf.string, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (body, false)
        }
        return (fallback ?? "", false)
    }
}
