import SwiftUI
import SwiftData

/// Tool sheet for stamping "N / Total" page numbers on the bottom-right of
/// every page in a selected document.
struct PageNumbersView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Document.addedAt, order: .reverse) private var documents: [Document]

    @State private var selectedDoc: Document?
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
            .navigationTitle(success == nil ? "Add Page Numbers" : "Done")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if success != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close") { dismiss() }
                    }
                }
            }
        }
        .trackScreen(.toolPageNumbers)
    }

    private var formContent: some View {
        Form {
                Section("Apply to") {
                    if documents.isEmpty {
                        Text("No documents in your library yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(documents) { doc in
                            Button {
                                withMotion(DesignSystem.Motion.selection) { selectedDoc = doc }
                            } label: {
                                HStack {
                                    Image(systemName: selectedDoc?.id == doc.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(.tint)
                                        .contentTransition(.symbolEffect(.replace))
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
                Section {
                    Text("Numbers are drawn in the bottom-right corner of each page. Original annotations and form fields are flattened in the numbered copy.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }.disabled(isWorking)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Apply") { apply() }
                        .compatGlassButtonStyle(prominent: true)
                        .disabled(selectedDoc == nil || isWorking)
                }
            }
            .overlay {
                if isWorking {
                    VStack(spacing: DesignSystem.Spacing.s) {
                        ProgressView()
                        Text("Numbering pages…").font(.subheadline)
                    }
                    .padding(DesignSystem.Spacing.xl)
                    .compatGlass(.rect(DesignSystem.Radius.medium))
                }
            }
            .motion(DesignSystem.Motion.content, value: isWorking)
            .alert(
                "Couldn't add page numbers",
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

    private func apply() {
        guard let doc = selectedDoc else { return }
        isWorking = true
        let started = Date()
        Task {
            defer { isWorking = false }
            await DocumentStorage.ensureDownloaded(at: doc.fileURL)
            do {
                let numbered = try await PDFOperations.addPageNumbers(doc, in: modelContext)
                try? modelContext.save()
                AppAnalytics.toolCompleted(.pageNumbers, startedAt: started, pageCount: numbered.pageCount)
                success = ToolSuccessResult(
                    title: "Page Numbers Added",
                    summary: "Numbered all \(numbered.pageCount) \(numbered.pageCount == 1 ? "page" : "pages")",
                    documents: [numbered]
                )
            } catch {
                AppAnalytics.toolFailed(.pageNumbers, error: error)
                self.error = error.localizedDescription
            }
        }
    }
}
