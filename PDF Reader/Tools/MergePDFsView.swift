import SwiftUI
import SwiftData

/// Tool sheet for combining multiple PDFs into one. Tap documents to select
/// them; merge order matches tap order (shown as numbered badges).
struct MergePDFsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Document.addedAt, order: .reverse) private var documents: [Document]

    @State private var selected: [Document] = []
    @State private var title = "Merged PDF"
    @State private var error: String?
    @State private var success: ToolSuccessResult?
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            Group {
                if let success {
                    ToolSuccessView(result: success) { dismiss() }
                } else {
                    formContent
                }
            }
            .navigationTitle(success == nil ? "Merge PDFs" : "Done")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if success != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close") { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(isWorking)
        .trackScreen(.toolMerge)
    }

    private var formContent: some View {
        List {
                Section("Title") {
                    TextField("Title", text: $title)
                }
                Section {
                    Text("Tap documents in the order you want them merged. Tap again to deselect.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !selected.isEmpty {
                        // Says up front what the result will contain, so a
                        // missing document is obvious before merging.
                        Label(selectionSummary, systemImage: "doc.on.doc")
                            .font(.subheadline.weight(.medium))
                    }
                }
                Section("Documents") {
                    if documents.isEmpty {
                        Text("No documents in your library yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(documents) { doc in
                            Button {
                                toggle(doc)
                            } label: {
                                row(for: doc)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.disabled(isWorking)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(mergeLabel) { merge() }
                        .compatGlassButtonStyle(prominent: true)
                        .disabled(selected.count < 2 || isWorking)
                }
            }
            .overlay {
                if isWorking {
                    VStack(spacing: DesignSystem.Spacing.s) {
                        ProgressView()
                        Text("Merging…").font(.subheadline)
                    }
                    .padding(DesignSystem.Spacing.xl)
                    .compatGlass(.rect(DesignSystem.Radius.medium))
                }
            }
            .alert(
                "Couldn't merge",
                isPresented: Binding(
                    get: { error != nil },
                    set: { if !$0 { error = nil } }
                )
            ) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
    }

    private var selectionSummary: String {
        let pages = selected.reduce(0) { $0 + $1.pageCount }
        return "\(selected.count) \(selected.count == 1 ? "document" : "documents") selected, \(pages) \(pages == 1 ? "page" : "pages") in total"
    }

    private var mergeLabel: String {
        selected.count < 2 ? "Select 2+" : "Merge \(selected.count)"
    }

    private func row(for doc: Document) -> some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            if let order = selectedIndex(of: doc) {
                Text("\(order + 1)")
                    .font(.caption.weight(.bold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(.tint))
                    .foregroundStyle(.white)
            } else {
                Image(systemName: "circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            VStack(alignment: .leading) {
                Text(doc.title)
                    .foregroundStyle(.primary)
                Text("\(doc.pageCountLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func selectedIndex(of doc: Document) -> Int? {
        selected.firstIndex(where: { $0.id == doc.id })
    }

    private func toggle(_ doc: Document) {
        if let index = selected.firstIndex(where: { $0.id == doc.id }) {
            selected.remove(at: index)
        } else {
            selected.append(doc)
        }
    }

    private func merge() {
        guard !isWorking else { return }
        // A document deleted elsewhere while this sheet was open must not be
        // merged from a dead record.
        let sources = selected.filter { doc in documents.contains(where: { $0.id == doc.id }) }
        guard sources.count >= 2 else {
            selected = sources
            error = "Select at least two documents to merge."
            return
        }
        let sourceCount = sources.count
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty ? "Merged PDF" : trimmedTitle
        isWorking = true
        let started = Date()
        Task {
            defer { isWorking = false }
            // Evicted iCloud files open as nil; make every source local first
            // so a merge never silently drops a document.
            for doc in sources {
                await DocumentStorage.ensureDownloaded(at: doc.fileURL)
            }
            do {
                let outcome = try await PDFOperations.merge(sources, title: finalTitle, in: modelContext)
                let merged = outcome.document
                try? modelContext.save()
                EntitlementStore.shared.recordUse(.tool)
                AppAnalytics.toolCompleted(.merge, startedAt: started, pageCount: merged.pageCount, fileCount: sourceCount)
                var summary = String(localized: "Combined \(sourceCount) documents into 1, ^[\(merged.pageCount) page](inflect: true) total")
                if let protectedTitle = outcome.protectionSourceTitle {
                    summary += " " + String(localized: "The merged PDF uses the password and permissions of \u{201C}\(protectedTitle)\u{201D}.")
                }
                success = ToolSuccessResult(
                    title: "PDFs Merged",
                    summary: summary,
                    documents: [merged]
                )
            } catch is CancellationError {
            } catch {
                AppAnalytics.toolFailed(.merge, error: error)
                self.error = error.localizedDescription
            }
        }
    }
}
