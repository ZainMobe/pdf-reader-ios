import SwiftUI
import SwiftData
import PDFKit

/// Sheet for editing the page order, rotation, and inclusion of a document's
/// pages. Changes accumulate in memory; "Done" writes back to disk.
struct PageEditorView: View {
    @Bindable var document: Document
    var onSave: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var editor: PageEditor?
    @State private var isLoading = true
    @State private var saveError: String?
    @State private var selection: Set<Int> = []
    @State private var showingDiscardConfirm = false
    @State private var showingPaywall = false
    @State private var extractedPageCount: Int?

    private var isBusy: Bool { editor?.isSaving == true }

    var body: some View {
        NavigationStack {
            Group {
                if let editor {
                    if editor.isEncrypted {
                        ContentUnavailableView(
                            "Encrypted PDF",
                            systemImage: "lock.fill",
                            description: Text("Open this PDF in the Reader, enter the password, and try again.")
                        )
                    } else if !editor.canEdit {
                        ContentUnavailableView(
                            "Editing not allowed",
                            systemImage: "lock.fill",
                            description: Text("The owner of this PDF doesn't allow pages to be added, removed or rearranged.")
                        )
                    } else {
                        pageList(editor)
                    }
                } else if isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView(
                        "Couldn't open document",
                        systemImage: "exclamationmark.triangle"
                    )
                }
            }
            .navigationTitle("Edit Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        if editor?.hasChanges == true {
                            showingDiscardConfirm = true
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(isBusy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { saveAndDismiss() }
                        .compatGlassButtonStyle(prominent: true)
                        .disabled(isBusy)
                }
                if let editor, !selection.isEmpty, editor.canEdit, !editor.isEncrypted {
                    ToolbarItem(placement: .bottomBar) {
                        Button {
                            extractSelected(editor)
                        } label: {
                            Label("Extract \(selection.count) to New Document", systemImage: "doc.on.doc")
                        }
                        .disabled(isBusy)
                    }
                }
            }
            .overlay {
                if isBusy {
                    ProgressView()
                        .padding(DesignSystem.Spacing.xl)
                        .compatGlass(.rect(DesignSystem.Radius.medium))
                }
            }
            .confirmationDialog(
                "Discard your changes?",
                isPresented: $showingDiscardConfirm,
                titleVisibility: .visible
            ) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("The pages you moved, rotated, added or deleted won't be saved.")
            }
            .alert(
                "Pages extracted",
                isPresented: Binding(
                    get: { extractedPageCount != nil },
                    set: { if !$0 { extractedPageCount = nil } }
                )
            ) {
                Button("OK") { extractedPageCount = nil }
            } message: {
                Text("A new document with \(extractedPageCount ?? 0) pages was added to your Library.")
            }
            .sheet(isPresented: $showingPaywall) {
                PaywallView(source: .reader)
            }
            .alert(
                "Couldn't save",
                isPresented: Binding(
                    get: { saveError != nil },
                    set: { if !$0 { saveError = nil } }
                )
            ) {
                Button("OK") { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
        .interactiveDismissDisabled(editor?.hasChanges == true || isBusy)
        .task {
            guard editor == nil else { return }
            let url = document.fileURL
            await DocumentStorage.ensureDownloaded(at: url)
            editor = PageEditor(url: url)
            isLoading = false
        }
        .trackScreen(.pageEditor)
    }

    @ViewBuilder
    private func pageList(_ editor: PageEditor) -> some View {
        let _ = editor.refreshToken
        let canDelete = editor.pageCount > 1
        List(selection: $selection) {
            ForEach(0..<editor.pageCount, id: \.self) { index in
                HStack(spacing: DesignSystem.Spacing.m) {
                    PageThumbnail(page: editor.page(at: index))
                        .frame(width: 44, height: 56)
                    Text("Page \(index + 1)")
                        .font(.headline)
                    Spacer()
                    Button {
                        Haptics.impact(.light)
                        editor.rotate(at: index)
                    } label: {
                        Image(systemName: "rotate.right")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.tint)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Rotate page \(index + 1)")

                    Button(role: .destructive) {
                        Haptics.impact(.medium)
                        editor.delete(at: index)
                    } label: {
                        Image(systemName: "trash")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(canDelete ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tertiary))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canDelete)
                    .accessibilityLabel("Delete page \(index + 1)")
                }
                .contextMenu {
                    Button {
                        editor.rotate(at: index)
                    } label: {
                        Label("Rotate", systemImage: "rotate.right")
                    }
                    Button {
                        editor.duplicate(at: index)
                    } label: {
                        Label("Duplicate Page", systemImage: "plus.square.on.square")
                    }
                    Button {
                        editor.insertBlankPage(after: index)
                    } label: {
                        Label("Insert Blank Page After", systemImage: "doc.badge.plus")
                    }
                    Button(role: .destructive) {
                        editor.delete(at: index)
                    } label: {
                        Label("Delete Page", systemImage: "trash")
                    }
                    .disabled(!canDelete)
                }
                .disabled(editor.isSaving)
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        editor.delete(at: index)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .disabled(!canDelete)
                }
                .swipeActions(edge: .leading) {
                    Button {
                        editor.rotate(at: index)
                    } label: {
                        Label("Rotate", systemImage: "rotate.right")
                    }
                    .tint(.blue)
                }
            }
            .onMove { source, destination in
                guard let from = source.first else { return }
                editor.move(from: from, to: destination)
            }
        }
        .environment(\.editMode, .constant(.active))
        .onChange(of: editor.refreshToken) { _, _ in
            selection.removeAll()
        }
    }

    private func extractSelected(_ editor: PageEditor) {
        guard !selection.isEmpty, !editor.isSaving else { return }
        guard EntitlementStore.shared.canUse(.tool) else {
            showingPaywall = true
            return
        }
        let indices = selection.sorted()
        let title = String(localized: "\(document.title) (Extracted)")
        Task {
            do {
                let extracted = try await editor.extract(pages: indices, title: title, in: modelContext)
                try? modelContext.save()
                EntitlementStore.shared.recordUse(.tool)
                selection.removeAll()
                extractedPageCount = extracted.pageCount
            } catch {
                AppAnalytics.log(.toolFailed, [.tool: "extract_pages", .errorType: AppAnalytics.errorLabel(error)])
                saveError = error.localizedDescription
            }
        }
    }

    private func saveAndDismiss() {
        guard let editor else { dismiss(); return }
        guard !editor.isSaving else { return }
        guard editor.hasChanges else { dismiss(); return }
        Task { await save(editor) }
    }

    private func save(_ editor: PageEditor) async {
        do {
            try await editor.save()
            let newPageCount = editor.pageCount
            AppAnalytics.log(.pagesEdited, [
                .pageBucket: AppAnalytics.pageBucket(newPageCount),
                .value: "moved:\(editor.movedCount) deleted:\(editor.deletedCount) rotated:\(editor.rotatedCount) inserted:\(editor.insertedCount)",
                .count: editor.movedCount + editor.deletedCount + editor.rotatedCount + editor.insertedCount,
            ])
            AppAnalytics.feature(.editPages, source: AnalyticsSource.reader.rawValue)
            document.pageCount = newPageCount
            // Keep Library metadata and the cached first-page thumbnail in
            // step with the rewritten file.
            let url = document.fileURL
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64 {
                document.fileSize = size
            }
            let indexMap = editor.pageIndexMap
            remapBookmarks(using: indexMap)
            document.lastPageIndex = indexMap[document.lastPageIndex]
                ?? min(document.lastPageIndex, max(0, newPageCount - 1))
            ThumbnailCache.shared.invalidate(document.id)
            Task { [document] in
                let data = await Task.detached(priority: .utility) {
                    ThumbnailGenerator.persistableThumbnailData(at: url)
                }.value
                if let data { document.thumbnailData = data }
            }
            onSave()
            dismiss()
        } catch {
            AppAnalytics.log(.toolFailed, [.tool: "edit_pages", .errorType: AppAnalytics.errorLabel(error)])
            saveError = error.localizedDescription
        }
    }

    private func remapBookmarks(using indexMap: [Int: Int]) {
        let documentID = document.id
        let descriptor = FetchDescriptor<Bookmark>(predicate: #Predicate { $0.documentID == documentID })
        guard let bookmarks = try? modelContext.fetch(descriptor) else { return }
        for bookmark in bookmarks {
            if let newIndex = indexMap[bookmark.pageIndex] {
                bookmark.pageIndex = newIndex
            } else {
                modelContext.delete(bookmark)
            }
        }
    }
}
