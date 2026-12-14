import SwiftUI
import SwiftData

/// Tool sheet for stamping page numbers ("N / Total" in the bottom-right by
/// default) on every page in a selected document.
struct PageNumbersView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Document.addedAt, order: .reverse) private var documents: [Document]

    @State private var selectedDoc: Document?
    @State private var style = PDFOperations.PageNumberStyle()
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
        .interactiveDismissDisabled(isWorking)
        .trackScreen(.toolPageNumbers)
    }

    private var formContent: some View {
        Form {
                Section("Numbering") {
                    Picker("Format", selection: $style.format) {
                        ForEach(PDFOperations.PageNumberStyle.Format.allCases) { format in
                            Text(format.label).tag(format)
                        }
                    }
                    Picker("Position", selection: $style.position) {
                        ForEach(PDFOperations.PageNumberStyle.Position.allCases) { position in
                            Text(position.label).tag(position)
                        }
                    }
                    Stepper(value: $style.startNumber, in: 1...9999) {
                        Text("Start at \(style.startNumber)")
                    }
                }
                Section("Apply to") {
                    if documents.isEmpty {
                        Text("No documents in your library yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(documents) { doc in
                            Button {
                                selectedDoc = doc
                            } label: {
                                HStack {
                                    Image(systemName: selectedDoc?.id == doc.id ? "checkmark.circle.fill" : "circle")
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
                Section {
                    Text("Numbers are drawn on every page in the position you choose. Original annotations and form fields are flattened in the numbered copy.")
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
        guard let doc = selectedDoc, !isWorking else { return }
        let chosenStyle = style
        isWorking = true
        let started = Date()
        Task {
            defer { isWorking = false }
            await DocumentStorage.ensureDownloaded(at: doc.fileURL)
            do {
                let numbered = try await PDFOperations.addPageNumbers(doc, style: chosenStyle, in: modelContext)
                try? modelContext.save()
                EntitlementStore.shared.recordUse(.tool)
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
