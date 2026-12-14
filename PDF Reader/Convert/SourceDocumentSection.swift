import PDFKit
import SwiftUI
import SwiftData

/// Form section for choosing one Library document as a tool's input.
/// Shows a search field once the library has more than a handful of
/// documents.
struct SourceDocumentSection: View {
    @Binding var selected: Document?
    var title: String = "Document"

    @Query(sort: \Document.addedAt, order: .reverse) private var documents: [Document]
    @State private var query = ""

    private var filtered: [Document] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return documents }
        return documents.filter { $0.title.lowercased().contains(q) }
    }

    var body: some View {
        Section(title) {
            if documents.isEmpty {
                Text("No documents in your library yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                if documents.count > 6 {
                    TextField("Search documents", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                ForEach(filtered) { doc in
                    SourceDocumentRow(doc: doc, isSelected: selected?.id == doc.id) {
                        selected = doc
                    }
                }
                if filtered.isEmpty {
                    Text("No matches.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct SourceDocumentRow: View {
    let doc: Document
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var isLocked = false
    @State private var showingPassword = false
    @State private var passwordError: String?

    var body: some View {
        Button {
            Haptics.selection()
            if isLocked {
                passwordError = nil
                showingPassword = true
            } else {
                onSelect()
            }
        } label: {
            HStack(spacing: DesignSystem.Spacing.m) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(.tint)
                DocumentThumbnailView(
                    documentID: doc.id,
                    documentURL: doc.fileURL,
                    thumbnailData: doc.thumbnailData,
                    placeholderIconSize: 16
                )
                .frame(width: 34, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(doc.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(doc.pageCountLabel) · \(ByteCountFormatter.string(fromByteCount: doc.fileSize, countStyle: .file))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Password protected")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: doc.id) {
            let url = doc.fileURL
            isLocked = await Task.detached(priority: .utility) {
                PDFDocument.opened(at: url)?.isLocked ?? false
            }.value
        }
        .sheet(isPresented: $showingPassword) {
            PasswordPromptSheet(error: passwordError) { password, _ in
                unlock(with: password)
            }
        }
    }

    private func unlock(with password: String) {
        let url = doc.fileURL
        Task {
            let pageCount = await Task.detached(priority: .userInitiated) { () -> Int? in
                guard let pdf = PDFDocument(url: url) else { return nil }
                guard pdf.isLocked else { return pdf.pageCount }
                guard pdf.unlock(withPassword: password) else { return nil }
                DocumentPasswordStore.store(password, for: url)
                return pdf.pageCount
            }.value
            guard let pageCount else {
                passwordError = String(localized: "Incorrect password. Try again.")
                return
            }
            if pageCount > 0, doc.pageCount != pageCount { doc.pageCount = pageCount }
            isLocked = false
            passwordError = nil
            showingPassword = false
            onSelect()
        }
    }
}
