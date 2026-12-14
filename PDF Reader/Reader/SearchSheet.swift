import SwiftUI
import PDFKit

/// Full-text search across the open PDF. Each match shows the page number and
/// a ~80-character snippet around the matched string; tapping a row dismisses
/// the sheet and navigates the reader to that selection.
struct SearchSheet: View {
    let document: Document
    /// Called with the match's page index and its bounds in page space. The
    /// sheet searches its own `PDFDocument` instance, so it hands back
    /// geometry rather than a `PDFSelection` the reader's view can't use.
    let onSelect: (_ pageIndex: Int, _ bounds: CGRect) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Match] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var pdf: PDFDocument?
    @State private var searchTask: Task<Void, Never>?

    nonisolated private static let maxResults = 200

    nonisolated struct Match: Identifiable, Sendable {
        let id = UUID()
        let pageIndex: Int
        let snippet: AttributedString
        let bounds: CGRect
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                Divider()
                resultsList
            }
            .navigationTitle("Find in PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                if pdf == nil {
                    let url = document.fileURL
                    await DocumentStorage.ensureDownloaded(at: url)
                    pdf = await Task.detached(priority: .userInitiated) {
                        PDFDocument.opened(at: url)
                    }.value
                }
            }
            .onDisappear {
                searchTask?.cancel()
            }
        }
        .trackScreen(.searchInDocument)
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Find in this document", text: $query)
                .textFieldStyle(.plain)
                .submitLabel(.search)
                .onSubmit(runSearch)
            if !query.isEmpty {
                Button {
                    searchTask?.cancel()
                    query = ""
                    results = []
                    hasSearched = false
                    isSearching = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(DesignSystem.Spacing.m)
    }

    @ViewBuilder
    private var resultsList: some View {
        if isSearching {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if hasSearched && results.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if !results.isEmpty {
            List(results) { match in
                Button {
                    AppAnalytics.log(.readerAction, [.action: "find_result_opened"])
                    onSelect(match.pageIndex, match.bounds)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                        Text("Page \(match.pageIndex + 1)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.tint)
                        Text(match.snippet)
                            .font(.subheadline)
                            .lineLimit(3)
                    }
                    .padding(.vertical, DesignSystem.Spacing.xs)
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        } else {
            ContentUnavailableView(
                "Find in PDF",
                systemImage: "magnifyingglass",
                description: Text("Type a word or phrase and tap return to search.")
            )
        }
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let pdf else {
            searchTask?.cancel()
            results = []
            isSearching = false
            hasSearched = !trimmed.isEmpty
            return
        }
        isSearching = true
        hasSearched = true

        // One search at a time: the page text of a shared PDFDocument isn't
        // safe to read concurrently, and a slow earlier search must not
        // overwrite the results of a newer query. The previous search is
        // cancelled and awaited before this one touches the document.
        let previous = searchTask
        previous?.cancel()
        searchTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) { () -> [Match] in
                Self.matches(of: trimmed, in: pdf)
            }
            let matches = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            results = matches
            isSearching = false
            AppAnalytics.log(.readerAction, [
                .action: "find_query",
                .queryLength: AppAnalytics.countBucket(trimmed.count),
                .count: matches.count,
                .hasResults: !matches.isEmpty,
            ])
        }
    }

    nonisolated private static func matches(of query: String, in pdf: PDFDocument) -> [Match] {
        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var found: [Match] = []
        for pageIndex in 0..<pdf.pageCount {
            if Task.isCancelled || found.count >= maxResults { break }
            guard let page = pdf.page(at: pageIndex), let text = page.string, !text.isEmpty else { continue }
            let pageText = text as NSString
            var searchRange = NSRange(location: 0, length: pageText.length)
            while searchRange.length > 0, found.count < maxResults {
                let range = pageText.range(of: query, options: options, range: searchRange)
                guard range.location != NSNotFound, range.length > 0 else { break }
                if let selection = page.selection(for: range) {
                    found.append(Match(
                        pageIndex: pageIndex,
                        snippet: makeSnippet(around: range, in: pageText),
                        bounds: selection.bounds(for: page)
                    ))
                }
                let next = range.location + range.length
                searchRange = NSRange(location: next, length: pageText.length - next)
            }
        }
        return found
    }

    nonisolated private static func makeSnippet(around range: NSRange, in pageText: NSString) -> AttributedString {
        let context = 40
        let leadStart = max(0, range.location - context)
        let tailEnd = min(pageText.length, range.location + range.length + context)

        let leadEllipsis = leadStart == 0 ? "" : "…"
        let tailEllipsis = tailEnd == pageText.length ? "" : "…"

        let prefix = pageText.substring(with: NSRange(location: leadStart, length: range.location - leadStart))
            .replacingOccurrences(of: "\n", with: " ")
        let match = pageText.substring(with: range)
        let suffixStart = range.location + range.length
        let suffix = pageText.substring(with: NSRange(location: suffixStart, length: tailEnd - suffixStart))
            .replacingOccurrences(of: "\n", with: " ")

        var attributed = AttributedString(leadEllipsis + prefix)
        var highlighted = AttributedString(match)
        highlighted.backgroundColor = .yellow.opacity(0.35)
        highlighted.font = .body.bold()
        attributed += highlighted
        attributed += AttributedString(suffix + tailEllipsis)
        return attributed
    }
}
