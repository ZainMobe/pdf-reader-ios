import SwiftUI
import SwiftData

/// Lightweight folder admin — create, rename, and delete folders and
/// subfolders, and rename or delete tags.
/// Folder ↔ document associations are managed inline via the document's
/// context menu in `LibraryHomeView`.
struct FolderManagerView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Folder.createdAt, order: .reverse) private var folders: [Folder]
    @Query(sort: \Tag.name) private var tags: [Tag]

    @State private var newName = ""
    @State private var renameText = ""
    @State private var renamingFolder: Folder?
    @State private var deletingFolder: Folder?
    @State private var subfolderParent: Folder?
    @State private var subfolderName = ""
    @State private var renamingTag: Tag?
    @State private var tagRenameText = ""
    @State private var deletingTag: Tag?

    var body: some View {
        NavigationStack {
            List {
                Section("New Folder") {
                    HStack(spacing: DesignSystem.Spacing.s) {
                        TextField("Folder name", text: $newName)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            createFolder()
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.title2)
                                .foregroundStyle(canCreate ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canCreate)
                    }
                    if nameTaken(newName, excluding: nil) {
                        Label("A folder with this name already exists", systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if folders.isEmpty {
                    Section {
                        Text("No folders yet. Add one above to start organizing documents.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("Folders") {
                        ForEach(orderedFolders) { entry in
                            let folder = entry.folder
                            Button {
                                renamingFolder = folder
                                renameText = folder.name
                            } label: {
                                HStack {
                                    Image(systemName: entry.depth == 0 ? "folder" : "folder.fill")
                                        .foregroundStyle(.tint)
                                    Text(folder.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\((folder.documents ?? []).count)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.leading, CGFloat(entry.depth) * DesignSystem.Spacing.l)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    deletingFolder = folder
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    subfolderName = ""
                                    subfolderParent = folder
                                } label: {
                                    Label("New Subfolder", systemImage: "folder.badge.plus")
                                }
                                .tint(.accentColor)
                            }
                            .contextMenu {
                                Button {
                                    subfolderName = ""
                                    subfolderParent = folder
                                } label: {
                                    Label("New Subfolder…", systemImage: "folder.badge.plus")
                                }
                                Button {
                                    renamingFolder = folder
                                    renameText = folder.name
                                } label: {
                                    Label("Rename…", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    deletingFolder = folder
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                if !tags.isEmpty {
                    Section("Tags") {
                        ForEach(tags) { tag in
                            Button {
                                tagRenameText = tag.name
                                renamingTag = tag
                            } label: {
                                HStack {
                                    Image(systemName: "tag")
                                        .foregroundStyle(.tint)
                                    Text(tag.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\((tag.documents ?? []).count)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    deletingTag = tag
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Folders & Tags")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog(
                "Delete \u{201C}\(deletingFolder?.name ?? "")\u{201D}?",
                isPresented: Binding(
                    get: { deletingFolder != nil },
                    set: { if !$0 { deletingFolder = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Folder", role: .destructive) {
                    if let folder = deletingFolder {
                        // Documents keep their files; they just leave the folder.
                        for item in [folder] + descendants(of: folder) {
                            for document in item.documents ?? [] { document.folder = nil }
                        }
                        modelContext.delete(folder)
                        AppAnalytics.libraryAction(.folders, [.option: "delete"])
                    }
                    deletingFolder = nil
                }
                Button("Cancel", role: .cancel) { deletingFolder = nil }
            } message: {
                let count = deletingFolder?.documents?.count ?? 0
                if let deletingFolder, !(deletingFolder.children ?? []).isEmpty {
                    Text("Its subfolders are removed too. Documents inside stay in your Library.")
                } else {
                    Text(count == 0
                         ? "The folder will be removed."
                         : "The \(count) \(count == 1 ? "document" : "documents") inside stay in your Library; only the folder is removed.")
                }
            }
            .confirmationDialog(
                "Delete \u{201C}\(deletingTag?.name ?? "")\u{201D}?",
                isPresented: Binding(
                    get: { deletingTag != nil },
                    set: { if !$0 { deletingTag = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Tag", role: .destructive) {
                    if let tag = deletingTag {
                        for document in tag.documents ?? [] {
                            document.tags = (document.tags ?? []).filter { $0.id != tag.id }
                        }
                        modelContext.delete(tag)
                        AppAnalytics.libraryAction(.tags, [.option: "delete"])
                    }
                    deletingTag = nil
                }
                Button("Cancel", role: .cancel) { deletingTag = nil }
            } message: {
                Text("The tag is removed from every document. The documents stay in your Library.")
            }
            .alert(
                "New Subfolder",
                isPresented: Binding(
                    get: { subfolderParent != nil },
                    set: { if !$0 { subfolderParent = nil; subfolderName = "" } }
                )
            ) {
                TextField("Folder name", text: $subfolderName)
                Button("Cancel", role: .cancel) {
                    subfolderParent = nil
                    subfolderName = ""
                }
                Button("Create") {
                    let trimmed = subfolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let parent = subfolderParent, !trimmed.isEmpty, !nameTaken(trimmed, excluding: nil) {
                        let folder = Folder(name: trimmed, parent: parent)
                        modelContext.insert(folder)
                        AppAnalytics.libraryAction(.folders, [.option: "create_subfolder"])
                    }
                    subfolderParent = nil
                    subfolderName = ""
                }
                .disabled(
                    subfolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || nameTaken(subfolderName, excluding: nil)
                )
            } message: {
                Text(nameTaken(subfolderName, excluding: nil)
                     ? "A folder with this name already exists."
                     : "The new folder goes inside \u{201C}\(subfolderParent?.name ?? "")\u{201D}.")
            }
            .alert(
                "Rename Tag",
                isPresented: Binding(
                    get: { renamingTag != nil },
                    set: { if !$0 { renamingTag = nil; tagRenameText = "" } }
                )
            ) {
                TextField("Name", text: $tagRenameText)
                Button("Cancel", role: .cancel) {
                    renamingTag = nil
                    tagRenameText = ""
                }
                Button("Save") {
                    let trimmed = tagRenameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let tag = renamingTag, !trimmed.isEmpty, !tagNameTaken(trimmed, excluding: tag) {
                        tag.name = trimmed
                        AppAnalytics.libraryAction(.tags, [.option: "rename"])
                    }
                    renamingTag = nil
                    tagRenameText = ""
                }
                .disabled(
                    tagRenameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || tagNameTaken(tagRenameText, excluding: renamingTag)
                )
            } message: {
                Text(tagNameTaken(tagRenameText, excluding: renamingTag)
                     ? "A tag with this name already exists."
                     : "Choose a name that no other tag uses.")
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .alert(
                "Rename Folder",
                isPresented: Binding(
                    get: { renamingFolder != nil },
                    set: { if !$0 { renamingFolder = nil; renameText = "" } }
                )
            ) {
                TextField("Name", text: $renameText)
                Button("Cancel", role: .cancel) {
                    renamingFolder = nil
                    renameText = ""
                }
                Button("Save") {
                    let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let folder = renamingFolder, !trimmed.isEmpty, !nameTaken(trimmed, excluding: folder) {
                        folder.name = trimmed
                        AppAnalytics.libraryAction(.folders, [.option: "rename"])
                    }
                    renamingFolder = nil
                    renameText = ""
                }
                .disabled(
                    renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || nameTaken(renameText, excluding: renamingFolder)
                )
            } message: {
                Text(nameTaken(renameText, excluding: renamingFolder)
                     ? "A folder with this name already exists."
                     : "Choose a name that no other folder uses.")
            }
        }
        .trackScreen(.folderManager)
    }

    private struct FolderEntry: Identifiable {
        let folder: Folder
        let depth: Int
        var id: UUID { folder.id }
    }

    private var orderedFolders: [FolderEntry] {
        let ids = Set(folders.map(\.id))
        let roots = folders
            .filter { folder in folder.parent.map { !ids.contains($0.id) } ?? true }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var result: [FolderEntry] = []
        var visited = Set<UUID>()
        func append(_ folder: Folder, depth: Int) {
            guard visited.insert(folder.id).inserted else { return }
            result.append(FolderEntry(folder: folder, depth: depth))
            let children = (folder.children ?? [])
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for child in children { append(child, depth: depth + 1) }
        }
        for root in roots { append(root, depth: 0) }
        for folder in folders where !visited.contains(folder.id) { append(folder, depth: 0) }
        return result
    }

    private func descendants(of folder: Folder) -> [Folder] {
        var result: [Folder] = []
        var queue = folder.children ?? []
        var visited: Set<UUID> = [folder.id]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            guard visited.insert(next.id).inserted else { continue }
            result.append(next)
            queue.append(contentsOf: next.children ?? [])
        }
        return result
    }

    private func tagNameTaken(_ name: String, excluding: Tag?) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return tags.contains { tag in
            tag.id != excluding?.id
                && tag.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    private var canCreate: Bool {
        !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !nameTaken(newName, excluding: nil)
    }

    /// True when another folder already has this name, ignoring case and
    /// surrounding spaces. Two folders called the same thing can't be told
    /// apart when moving a document.
    private func nameTaken(_ name: String, excluding: Folder?) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return folders.contains { folder in
            folder.id != excluding?.id
                && folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    private func createFolder() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !nameTaken(trimmed, excluding: nil) else { return }
        let folder = Folder(name: trimmed)
        modelContext.insert(folder)
        AppAnalytics.libraryAction(.folders, [.option: "create"])
        newName = ""
    }
}
