import SwiftUI
import SwiftData

/// Tool sheet for splitting a PDF: either into two documents at a chosen
/// page, or by pulling a page range out into its own document.
///
/// The options sit above the document list. They used to be the last section
/// of the form, below every document in the Library, so with more than a
/// handful of files they were off screen and the tool looked as if it split
/// in half with no way to choose where.
struct SplitPDFView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Document.addedAt, order: .reverse) private var documents: [Document]

    enum Mode: String, CaseIterable, Identifiable {
        case atPage, everyN, range
        var id: Self { self }
        var title: String {
            switch self {
            case .atPage: "Split in Two"
            case .everyN: String(localized: "Every N Pages")
            case .range: "Extract Pages"
            }
        }
    }

    @State private var selectedDoc: Document?
    @State private var mode: Mode = .atPage
    @State private var splitAfter = 1
    @State private var pagesPerPart = 1
    @State private var rangeFrom = 1
    @State private var rangeTo = 1
    @State private var error: String?
    @State private var success: ToolSuccessResult?
    @State private var isWorking = false

    private var splittable: [Document] {
        documents.filter { $0.pageCount > 1 }
    }

    /// The selected document, as long as it is still in the Library.
    private var activeDoc: Document? {
        guard let selectedDoc, splittable.contains(where: { $0.id == selectedDoc.id }) else { return nil }
        return selectedDoc
    }

    var body: some View {
        NavigationStack {
            Group {
                if let success {
                    ToolSuccessView(result: success) { dismiss() }
                } else {
                    formContent
                }
            }
            .navigationTitle(success == nil ? "Split PDF" : "Done")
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
        .trackScreen(.toolSplit)
    }

    private var formContent: some View {
        List {
            if let doc = activeDoc {
                Section("Document") {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(doc.title)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Text(doc.pageCountLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Change") {
                            withAnimation { selectedDoc = nil }
                        }
                        .font(.subheadline)
                        .disabled(isWorking)
                    }
                }
                optionsSection(for: doc)
            } else {
                Section {
                    Text("Choose the document to split. You pick the pages on the next step.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Choose document") {
                    if splittable.isEmpty {
                        Text("No multi-page documents in your library yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(splittable) { doc in
                            Button {
                                select(doc)
                            } label: {
                                HStack {
                                    Image(systemName: "circle")
                                        .foregroundStyle(.tint)
                                    Text(doc.title)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text(doc.pageCountLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        // Keep the range the right way round whichever end is moved.
        .onChange(of: rangeFrom) { _, value in
            if rangeTo < value { rangeTo = value }
        }
        .onChange(of: rangeTo) { _, value in
            if rangeFrom > value { rangeFrom = value }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancel") { dismiss() }.disabled(isWorking)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(mode == .range ? "Extract" : "Split") { split() }
                    .compatGlassButtonStyle(prominent: true)
                    .disabled(activeDoc == nil || isWorking)
            }
        }
        .overlay {
            if isWorking {
                VStack(spacing: DesignSystem.Spacing.s) {
                    ProgressView()
                    Text(mode == .range ? "Extracting…" : "Splitting…").font(.subheadline)
                }
                .padding(DesignSystem.Spacing.xl)
                .compatGlass(.rect(DesignSystem.Radius.medium))
            }
        }
        .alert(
            "Couldn't split",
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

    @ViewBuilder
    private func optionsSection(for doc: Document) -> some View {
        let lastPage = max(doc.pageCount, 2)
        Section {
            Picker("Mode", selection: $mode) {
                ForEach(Mode.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)

            switch mode {
            case .atPage:
                Stepper(value: $splitAfter, in: 1...(lastPage - 1)) {
                    Text("Split after page \(splitAfter)")
                }
                if lastPage > 2 {
                    Slider(
                        value: Binding(
                            get: { Double(splitAfter) },
                            set: { splitAfter = min(max(Int($0.rounded()), 1), lastPage - 1) }
                        ),
                        in: 1...Double(lastPage - 1),
                        step: 1
                    )
                    .accessibilityLabel("Split point")
                }
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                    Text("Part 1: pages 1 to \(splitAfter)")
                    Text("Part 2: pages \(splitAfter + 1) to \(lastPage)")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            case .everyN:
                Stepper(value: $pagesPerPart, in: 1...(lastPage - 1)) {
                    Text("\(pagesPerPart) \(pagesPerPart == 1 ? "page" : "pages") per part")
                }
                let parts = (doc.pageCount + pagesPerPart - 1) / max(pagesPerPart, 1)
                Text("Creates \(parts) documents. The original keeps all its pages.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .range:
                Stepper(value: $rangeFrom, in: 1...lastPage) {
                    Text("From page \(rangeFrom)")
                }
                Stepper(value: $rangeTo, in: 1...lastPage) {
                    Text("To page \(rangeTo)")
                }
                let count = max(rangeTo - rangeFrom + 1, 1)
                Text("\(count) \(count == 1 ? "page" : "pages") will be copied into a new document. The original keeps all its pages.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Where to split")
        }
    }

    private func select(_ doc: Document) {
        Haptics.selection()
        let lastPage = max(doc.pageCount, 2)
        splitAfter = min(max(1, doc.pageCount / 2), lastPage - 1)
        pagesPerPart = min(max(1, pagesPerPart), lastPage - 1)
        rangeFrom = 1
        rangeTo = max(1, min(splitAfter, lastPage))
        withAnimation { selectedDoc = doc }
    }

    private func split() {
        guard let doc = activeDoc, !isWorking else { return }
        let chosenMode = mode
        let at = min(max(splitAfter, 1), max(doc.pageCount - 1, 1))
        let from = min(max(rangeFrom, 1), doc.pageCount)
        let to = min(max(rangeTo, from), doc.pageCount)
        let perPart = min(max(pagesPerPart, 1), max(doc.pageCount - 1, 1))
        isWorking = true
        let started = Date()
        Task {
            defer { isWorking = false }
            await DocumentStorage.ensureDownloaded(at: doc.fileURL)
            do {
                switch chosenMode {
                case .atPage:
                    let parts = try await PDFOperations.split(doc, atPage: at, in: modelContext)
                    try? modelContext.save()
                    EntitlementStore.shared.recordUse(.tool)
                    AppAnalytics.toolCompleted(.split, startedAt: started, pageCount: doc.pageCount, fileCount: 2)
                    success = ToolSuccessResult(
                        title: "PDF Split",
                        summary: String(localized: "Created 2 parts: pages 1 to \(at) and pages \(at + 1) to \(doc.pageCount)"),
                        documents: [parts.firstPart, parts.secondPart]
                    )
                case .everyN:
                    let parts = try await PDFOperations.split(doc, every: perPart, in: modelContext)
                    try? modelContext.save()
                    EntitlementStore.shared.recordUse(.tool)
                    AppAnalytics.toolCompleted(.split, startedAt: started, pageCount: doc.pageCount, fileCount: parts.count)
                    success = ToolSuccessResult(
                        title: "PDF Split",
                        summary: String(localized: "Created \(parts.count) parts of up to \(perPart) pages each"),
                        documents: parts
                    )
                case .range:
                    let extracted = try await PDFOperations.extractPages(doc, from: from, to: to, in: modelContext)
                    try? modelContext.save()
                    EntitlementStore.shared.recordUse(.tool)
                    AppAnalytics.toolCompleted(.split, startedAt: started, pageCount: doc.pageCount, fileCount: 1)
                    success = ToolSuccessResult(
                        title: "Pages Extracted",
                        summary: from == to
                            ? String(localized: "Copied page \(from) into a new document")
                            : String(localized: "Copied pages \(from) to \(to) into a new document"),
                        documents: [extracted]
                    )
                }
            } catch is CancellationError {
            } catch {
                AppAnalytics.toolFailed(.split, error: error)
                self.error = error.localizedDescription
            }
        }
    }
}
