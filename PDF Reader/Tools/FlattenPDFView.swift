import SwiftData
import SwiftUI

/// Tool sheet: flatten annotations and form fields into the page content.
struct FlattenPDFView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDoc: Document?
    @State private var replaceOriginal = false
    @State private var showingReplaceConfirm = false
    @State private var isWorking = false
    @State private var error: String?
    @State private var success: ToolSuccessResult?

    var body: some View {
        NavigationStack {
            Group {
                if let success {
                    ToolSuccessView(result: success) { dismiss() }
                } else {
                    Form {
                        SourceDocumentSection(selected: $selectedDoc)
                        Section {
                            Toggle("Replace original in Library", isOn: $replaceOriginal)
                        } footer: {
                            Text("Highlights, ink, signatures, stamps, notes and filled form fields become a permanent part of each page. Nobody can move, edit or delete them afterwards. Text stays selectable.")
                        }
                    }
                }
            }
            .navigationTitle(success == nil ? "Flatten PDF" : "Done")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if success != nil {
                    ToolbarItem(placement: .topBarTrailing) { Button("Close") { dismiss() } }
                } else {
                    ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() }.disabled(isWorking) }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Flatten") {
                            if replaceOriginal {
                                showingReplaceConfirm = true
                            } else {
                                apply()
                            }
                        }
                            .compatGlassButtonStyle(prominent: true)
                            .disabled(selectedDoc == nil || isWorking)
                    }
                }
            }
            .overlay {
                if isWorking {
                    VStack(spacing: DesignSystem.Spacing.s) {
                        ProgressView()
                        Text("Flattening…").font(.subheadline)
                    }
                    .padding(DesignSystem.Spacing.xl)
                    .compatGlass(.rect(DesignSystem.Radius.medium))
                }
            }
            .confirmationDialog(
                "Replace the original?",
                isPresented: $showingReplaceConfirm,
                titleVisibility: .visible
            ) {
                Button("Flatten and Delete Original", role: .destructive) { apply() }
                Button("Keep Both Copies") {
                    replaceOriginal = false
                    apply()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The original, with its editable annotations and form fields, is deleted from this device and iCloud. This can't be undone.")
            }
            .alert("Couldn't flatten", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
        .interactiveDismissDisabled(isWorking)
        .trackScreen(.toolFlatten)
    }

    private func apply() {
        guard let doc = selectedDoc, !isWorking else { return }
        isWorking = true
        let replace = replaceOriginal
        let started = Date()
        Task {
            defer { isWorking = false }
            await DocumentStorage.ensureDownloaded(at: doc.fileURL)
            do {
                let result = try await PDFOperations.flatten(doc, replaceOriginal: replace, in: modelContext)
                try? modelContext.save()
                EntitlementStore.shared.recordUse(.tool)
                AppAnalytics.toolCompleted(.flatten, startedAt: started, pageCount: result.pageCount, [.value: replace ? "replace" : "copy"])
                success = ToolSuccessResult(
                    title: "PDF Flattened",
                    summary: String(localized: "Annotations and form fields are now part of the page content."),
                    documents: [result]
                )
            } catch {
                AppAnalytics.toolFailed(.flatten, error: error)
                self.error = error.localizedDescription
            }
        }
    }
}
