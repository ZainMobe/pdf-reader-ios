import SwiftUI
import SwiftData

/// Tool sheet for compressing a PDF. Pick a document, choose a quality
/// preset, and apply. The compressed copy is added to the Library; the
/// original is untouched.
struct CompressView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Document.addedAt, order: .reverse) private var documents: [Document]

    @State private var selectedDoc: Document?
    @State private var quality: PDFOperations.CompressionQuality = .medium
    @State private var isWorking = false
    /// 0...1 while pages are being rasterised.
    @State private var progress: Double = 0
    @State private var workTask: Task<Void, Never>?
    @State private var error: String?
    @State private var success: ToolSuccessResult?

    var body: some View {
        NavigationStack {
            Group {
                if let success {
                    ToolSuccessView(result: success) { dismiss() }
                } else {
                    formContent
                }
            }
            .navigationTitle(success == nil ? "Compress PDF" : "Done")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if success != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close") { dismiss() }
                    }
                }
            }
        }
        .trackScreen(.toolCompress)
    }

    private var formContent: some View {
        Form {
                Section("Quality") {
                    ForEach(PDFOperations.CompressionQuality.allCases) { option in
                        Button {
                            withMotion(DesignSystem.Motion.selection) { quality = option }
                        } label: {
                            HStack(spacing: DesignSystem.Spacing.m) {
                                Image(systemName: quality == option ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(.tint)
                                    .contentTransition(.symbolEffect(.replace))
                                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                                    Text(option.displayName)
                                        .foregroundStyle(.primary)
                                    Text(option.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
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
                                withMotion(DesignSystem.Motion.selection) { selectedDoc = doc }
                            } label: {
                                HStack {
                                    Image(systemName: selectedDoc?.id == doc.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(.tint)
                                        .contentTransition(.symbolEffect(.replace))
                                    VStack(alignment: .leading) {
                                        Text(doc.title)
                                            .foregroundStyle(.primary)
                                        Text("\(doc.pageCountLabel)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: doc.fileSize, countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section {
                    Text("Compression rasterizes each page through JPEG. Selectable text, annotations, and form fields are flattened in the compressed copy. It helps most with scanned and photo-heavy PDFs; if the quality you pick would not shrink the file, the next smaller one is used instead.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        workTask?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Compress") { apply() }
                        .compatGlassButtonStyle(prominent: true)
                        .disabled(selectedDoc == nil || isWorking)
                }
            }
            .overlay {
                if isWorking {
                    VStack(spacing: DesignSystem.Spacing.m) {
                        if progress > 0 {
                            ProgressView(value: progress)
                                .frame(width: 200)
                            Text("Compressing… \(Int(progress * 100))%")
                                .font(.subheadline)
                                .monospacedDigit()
                        } else {
                            ProgressView()
                            Text("Checking how much can be saved…")
                                .font(.subheadline)
                        }
                        Button("Cancel", role: .cancel) {
                            workTask?.cancel()
                        }
                        .font(.subheadline)
                    }
                    .padding(DesignSystem.Spacing.xl)
                    .compatGlass(.rect(DesignSystem.Radius.medium))
                }
            }
            .motion(DesignSystem.Motion.content, value: isWorking)
            .alert(
                "Couldn't compress",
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
        let chosen = quality
        isWorking = true
        progress = 0
        let started = Date()
        // The work runs on a background thread; this task only waits for it,
        // so the progress bar and the Cancel button stay live throughout.
        workTask = Task {
            defer {
                isWorking = false
                workTask = nil
            }
            await DocumentStorage.ensureDownloaded(at: doc.fileURL)
            do {
                let result = try await PDFOperations.compress(doc, quality: chosen, in: modelContext) { value in
                    Task { @MainActor in progress = value }
                }
                try? modelContext.save()
                let compressed = result.document
                let originalSize = result.originalSize
                let saved = max(0, originalSize - compressed.fileSize)
                let pct = originalSize > 0
                    ? Int((Double(saved) / Double(originalSize)) * 100)
                    : 0
                let from = ByteCountFormatter.string(fromByteCount: originalSize, countStyle: .file)
                let to = ByteCountFormatter.string(fromByteCount: compressed.fileSize, countStyle: .file)
                AppAnalytics.toolCompleted(.compress, startedAt: started, pageCount: compressed.pageCount, [
                    .option: String(describing: result.used),
                    .savedPercent: pct,
                    .sizeBucket: AppAnalytics.sizeBucket(bytes: originalSize),
                ])
                var summary = "\(pct)% smaller: \(from) to \(to)"
                if result.used != chosen {
                    summary += ". \(result.used.displayName) was used because \(chosen.displayName) would not have made this file smaller."
                }
                success = ToolSuccessResult(
                    title: "PDF Compressed",
                    summary: summary,
                    documents: [compressed]
                )
            } catch is CancellationError {
                // Cancelled by the user: nothing was written.
            } catch {
                AppAnalytics.toolFailed(.compress, error: error)
                self.error = error.localizedDescription
            }
        }
    }
}
