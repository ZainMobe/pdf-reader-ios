import SwiftUI
import SwiftData
import StoreKit
import UniformTypeIdentifiers
import VisionKit

/// Library — Document index with search, smart filters, folders, tags,
/// import + scan, grid/list view toggle.
struct LibraryHomeView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.requestReview) private var requestReview
    @Query(sort: \Document.addedAt, order: .reverse) private var documents: [Document]
    @Query(sort: \Folder.createdAt, order: .reverse) private var folders: [Folder]
    @Query(sort: \Tag.name) private var tags: [Tag]

    @AppStorage("settings.libraryViewMode")
    private var libraryViewModeRaw: String = LibraryViewMode.grid.rawValue
    @AppStorage("settings.librarySort")
    private var librarySortRaw: String = LibrarySort.dateAdded.rawValue

    @State private var showingImporter = false
    @State private var showingScanner = false
    @State private var showingFolderManager = false
    @State private var importError: String?
    @State private var isProcessingScan = false
    @State private var scanTask: Task<Void, Never>?
    @State private var searchText = ""
    @State private var activeFilter: SmartFilter = .all
    @State private var selectedFolder: Folder?
    @State private var renamingDoc: Document?
    @State private var renameText = ""
    @State private var newTagDocument: Document?
    @State private var newTagName = ""
    /// Document waiting to be moved into a folder that is about to be created.
    @State private var newFolderDocument: Document?
    @State private var newFolderName = ""
    @State private var showingPaywall = false
    @State private var path = NavigationPath()
    @State private var showingAskLibrary = false
    @State private var isDropTargeted = false
    @State private var deletingDoc: Document?
    @State private var paywallSource: AnalyticsSource = .library
    @State private var scanSource: AnalyticsSource = .library
    @State private var isStorageReady = DocumentStorage.isStorageReady
    @State private var lockedTexts: [UUID: String] = [:]

    private let entitlements = EntitlementStore.shared
    private let incomingRouter = IncomingFileRouter.shared
    private let syncMonitor = ICloudSyncMonitor.shared

    private let columns = [GridItem(.adaptive(minimum: 180), spacing: DesignSystem.Spacing.l)]

    private var viewMode: LibraryViewMode {
        LibraryViewMode(rawValue: libraryViewModeRaw) ?? .grid
    }

    private var syncStatusText: String {
        let count = syncMonitor.inProgressCount
        return count == 1 ? "Syncing 1 document…" : "Syncing \(count) documents…"
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                if !entitlements.isPro {
                    UpgradeBanner {
                        paywallSource = .upgradeBanner
                        showingPaywall = true
                    }
                    .padding(.horizontal, DesignSystem.Spacing.l)
                    .padding(.top, DesignSystem.Spacing.s)
                }
                filterChips
                contentArea
            }
            // iPad / Mac: drop PDFs and images from Files, Photos, Mail.
            .onDrop(of: [.pdf, .image, .fileURL], isTargeted: $isDropTargeted) { providers in
                incomingRouter.handle(providers: providers, folder: selectedFolder)
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: DesignSystem.Radius.large, style: .continuous)
                        .strokeBorder(.tint, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                        .background(.tint.opacity(0.06), in: RoundedRectangle(cornerRadius: DesignSystem.Radius.large, style: .continuous))
                        .overlay {
                            Label("Drop to add to Library", systemImage: "arrow.down.doc")
                                .font(.headline)
                                .padding()
                                .compatGlass(.capsule)
                        }
                        .padding(DesignSystem.Spacing.m)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.snappy, value: isDropTargeted)
            // Files arriving from Open-in / Share Extension / drop ask to be shown.
            .onChange(of: incomingRouter.documentToOpen) { _, newValue in
                guard newValue != nil else { return }
                openIncomingDocumentIfNeeded()
            }
            .onAppear {
                openIncomingDocumentIfNeeded()
            }
            .navigationTitle(navTitle)
            .searchable(text: $searchText, prompt: "Search title or contents")
            .task(id: searchText) {
                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else { return }
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                AppAnalytics.log(.librarySearch, [
                    .queryLength: AppAnalytics.countBucket(query.count),
                    .count: filteredDocuments.count,
                    .hasResults: !filteredDocuments.isEmpty,
                ])
                AppAnalytics.feature(.librarySearch, source: AnalyticsSource.library.rawValue)
            }
            .trackScreen(.library)
            .task {
                await DocumentStorage.bootstrapStorage()
                isStorageReady = true
                openIncomingDocumentIfNeeded()
                syncMonitor.start()
                WidgetPublisher.schedule(from: documents)
                await ThumbnailBackfill.runIfNeeded(in: modelContext)
                await SearchableTextBackfill.runIfNeeded(in: modelContext)
            }
            .task(id: searchText.isEmpty) {
                guard !searchText.isEmpty else { return }
                await loadLockedTexts()
            }
            // Republish when anything the widget shows changes (open order,
            // titles, thumbnails), not only when a document is added/removed.
            .onChange(of: widgetFingerprint) { _, _ in
                WidgetPublisher.schedule(from: documents)
            }
            // Deleting the folder being viewed (from the Folder Manager)
            // would otherwise leave the Library filtering on a dead model.
            .onChange(of: folders.count) { _, _ in
                if let selected = selectedFolder, !folders.contains(where: { $0.id == selected.id }) {
                    selectedFolder = nil
                }
            }
            .onChange(of: syncMonitor.conflictCopies, initial: true) { _, copies in
                importConflictCopies(copies)
            }
            .confirmationDialog(
                "Delete \u{201C}\(deletingDoc?.title ?? "")\u{201D}?",
                isPresented: Binding(
                    get: { deletingDoc != nil },
                    set: { if !$0 { deletingDoc = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let doc = deletingDoc {
                        DocumentStorage.delete(doc, in: modelContext)
                        try? modelContext.save()
                        AppAnalytics.libraryAction(.deleteDocument)
                        AnalyticsUserProperties.refreshLibrary(in: modelContext)
                    }
                    deletingDoc = nil
                }
                Button("Cancel", role: .cancel) { deletingDoc = nil }
            } message: {
                Text(DocumentStorage.isUsingICloud
                     ? "The PDF is removed from your Library on all your devices. This can't be undone."
                     : "The PDF is removed from your Library. This can't be undone.")
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    folderMenu
                }
                ToolbarItem(placement: .topBarTrailing) {
                    sortMenu
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        libraryViewModeRaw = viewMode == .grid
                            ? LibraryViewMode.list.rawValue
                            : LibraryViewMode.grid.rawValue
                        AppAnalytics.libraryAction(.libraryViewMode, [.value: libraryViewModeRaw])
                        AppAnalytics.setUserProperty(.libraryViewMode, libraryViewModeRaw)
                    } label: {
                        Label(
                            viewMode == .grid ? "List View" : "Grid View",
                            systemImage: viewMode == .grid ? "list.bullet" : "square.grid.2x2"
                        )
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    addMenu
                }
            }
            .navigationDestination(for: Document.self) { doc in
                ReaderView(document: doc)
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.pdf, .image],
                allowsMultipleSelection: true,
                onCompletion: handleImport
            )
            .fullScreenCover(isPresented: $showingScanner) {
                ScannerLauncher(onPages: handleScan)
            }
            .sheet(isPresented: $showingFolderManager) {
                FolderManagerView()
            }
            .sheet(isPresented: $showingPaywall) {
                PaywallView(source: paywallSource)
            }
            .fullScreenCover(isPresented: $showingAskLibrary) {
                LibrarySearchView(initialQuery: searchText)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: DesignSystem.Spacing.s) {
                    if syncMonitor.inProgressCount > 0 {
                        HStack(spacing: DesignSystem.Spacing.s) {
                            ProgressView()
                            Text(syncStatusText)
                                .font(.footnote)
                        }
                        .padding(.horizontal, DesignSystem.Spacing.l)
                        .padding(.vertical, DesignSystem.Spacing.m)
                        .compatGlass(.capsule)
                    }
                    if isProcessingScan {
                        ScanProgressPill(title: "Running OCR…") { scanTask?.cancel() }
                    }
                }
                .padding(.bottom, DesignSystem.Spacing.xl)
            }
            .alert(
                "Couldn't add document",
                isPresented: Binding(
                    get: { importError != nil },
                    set: { if !$0 { importError = nil } }
                )
            ) {
                Button("OK") { importError = nil }
            } message: {
                Text(importError ?? "")
            }
            .alert(
                "Rename",
                isPresented: Binding(
                    get: { renamingDoc != nil },
                    set: { if !$0 { renamingDoc = nil } }
                )
            ) {
                TextField("Title", text: $renameText)
                Button("Cancel", role: .cancel) { renamingDoc = nil }
                Button("Save") {
                    let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let doc = renamingDoc, !trimmed.isEmpty {
                        doc.title = trimmed
                        AppAnalytics.libraryAction(.rename)
                    }
                    renamingDoc = nil
                }
                // An empty title used to close the alert and change nothing,
                // which looked as if the rename had worked.
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("Enter a new title for this document.")
            }
            .alert(
                "New Folder",
                isPresented: Binding(
                    get: { newFolderDocument != nil },
                    set: { if !$0 { newFolderDocument = nil; newFolderName = "" } }
                )
            ) {
                TextField("Folder name", text: $newFolderName)
                Button("Cancel", role: .cancel) {
                    newFolderDocument = nil
                    newFolderName = ""
                }
                Button("Create and Move") {
                    let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let doc = newFolderDocument, !trimmed.isEmpty {
                        // A name that is already taken moves the document into
                        // that folder instead of creating a second one.
                        if let existing = folders.first(where: {
                            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                                .caseInsensitiveCompare(trimmed) == .orderedSame
                        }) {
                            doc.folder = existing
                            AppAnalytics.libraryAction(.moveToFolder, [.option: "folder"])
                        } else {
                            let folder = Folder(name: trimmed)
                            modelContext.insert(folder)
                            doc.folder = folder
                            AppAnalytics.libraryAction(.moveToFolder, [.option: "new_folder"])
                        }
                    }
                    newFolderDocument = nil
                    newFolderName = ""
                }
                .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("\u{201C}\(newFolderDocument?.title ?? "")\u{201D} will be moved into it. If a folder with this name already exists, that folder is used.")
            }
            .alert(
                "New Tag",
                isPresented: Binding(
                    get: { newTagDocument != nil },
                    set: { if !$0 { newTagDocument = nil; newTagName = "" } }
                )
            ) {
                TextField("Tag name", text: $newTagName)
                Button("Cancel", role: .cancel) {
                    newTagDocument = nil
                    newTagName = ""
                }
                Button("Create") {
                    let trimmed = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let doc = newTagDocument, !trimmed.isEmpty {
                        // Reuse an existing tag with the same name instead of
                        // creating a duplicate "Work" every time.
                        if let existing = tags.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                            if !(doc.tags ?? []).contains(where: { $0.id == existing.id }) {
                                doc.tags = (doc.tags ?? []) + [existing]
                            }
                        } else {
                            let tag = Tag(name: trimmed)
                            modelContext.insert(tag)
                            doc.tags = (doc.tags ?? []) + [tag]
                        }
                        AppAnalytics.libraryAction(.tags, [.option: "create"])
                    }
                    newTagDocument = nil
                    newTagName = ""
                }
            }
        }
    }

    // MARK: - Navigation title

    private var navTitle: String {
        selectedFolder?.name ?? "Library"
    }

    /// Cheap change signal covering everything the Recents widget renders.
    private var widgetFingerprint: Int {
        var hasher = Hasher()
        for doc in documents {
            hasher.combine(doc.id)
            hasher.combine(doc.title)
            hasher.combine(doc.lastOpenedAt)
            hasher.combine(doc.pageCount)
            hasher.combine(doc.thumbnailData?.count ?? 0)
        }
        return hasher.finalize()
    }

    // MARK: - Filtering

    private var filteredDocuments: [Document] {
        var result = documents

        if let folder = selectedFolder {
            result = result.filter { $0.folder?.id == folder.id }
        }

        switch activeFilter {
        case .all:
            break
        case .recent:
            let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .distantPast
            result = result.filter { ($0.lastOpenedAt ?? $0.addedAt) >= cutoff }
        case .favorites:
            result = result.filter(\.isFavorite)
        case .signed:
            result = result.filter(\.isSigned)
        case .unread:
            result = result.filter(\.isUnread)
        }

        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            result = result.filter { doc in
                doc.title.localizedCaseInsensitiveContains(trimmed)
                    || ((doc.ocrText ?? lockedTexts[doc.id])?.localizedCaseInsensitiveContains(trimmed) ?? false)
                    || (doc.tags ?? []).contains { $0.name.localizedCaseInsensitiveContains(trimmed) }
            }
        }

        return sort.sorted(result)
    }

    private var sort: LibrarySort {
        LibrarySort(rawValue: librarySortRaw) ?? .dateAdded
    }

    private func loadLockedTexts() async {
        let candidates = documents.filter { $0.ocrText == nil }.map { (id: $0.id, url: $0.fileURL) }
        guard !candidates.isEmpty else { return }
        let loaded = await Task.detached(priority: .userInitiated) { () -> [UUID: String] in
            var result: [UUID: String] = [:]
            for candidate in candidates {
                if let text = LockedTextStore.text(for: candidate.url) {
                    result[candidate.id] = text
                }
            }
            return result
        }.value
        guard !Task.isCancelled else { return }
        lockedTexts = loaded
    }

    // MARK: - Toolbar

    private var folderMenu: some View {
        Menu {
            Button {
                selectedFolder = nil
                AppAnalytics.libraryAction(.folders, [.option: "show_all"])
            } label: {
                Label("All Documents", systemImage: "tray.full")
            }
            if !folders.isEmpty {
                Divider()
                ForEach(folders) { folder in
                    Button {
                        selectedFolder = folder
                        AppAnalytics.libraryAction(.folders, [.option: "open"])
                    } label: {
                        HStack {
                            Image(systemName: "folder")
                            Text(folder.breadcrumb)
                            Spacer()
                            Text("\((folder.documents ?? []).count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Divider()
            Button {
                AppAnalytics.libraryAction(.folders, [.option: "manage"])
                showingFolderManager = true
            } label: {
                Label("Manage Folders & Tags…", systemImage: "folder.badge.gearshape")
            }
        } label: {
            if let selectedFolder {
                Label(selectedFolder.name, systemImage: "folder")
            } else {
                Label("All Documents", systemImage: "tray.full")
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $librarySortRaw) {
                ForEach(LibrarySort.allCases) { option in
                    Label(option.title, systemImage: option.systemImage)
                        .tag(option.rawValue)
                }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
    }

    private var addMenu: some View {
        Menu {
            Button {
                scanSource = .libraryMenu
                showingImporter = true
            } label: {
                Label("Import Files", systemImage: "square.and.arrow.down")
            }
            if VNDocumentCameraViewController.isSupported {
                Button {
                    scanSource = .libraryMenu
                    showingScanner = true
                } label: {
                    Label("Scan Document", systemImage: "doc.viewfinder")
                }
            }
        } label: {
            Label("Add", systemImage: "plus")
        }
    }

    // MARK: - Filter chips

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignSystem.Spacing.s) {
                ForEach(SmartFilter.allCases) { filter in
                    Button {
                        activeFilter = filter
                        AppAnalytics.log(.libraryFilter, [.filter: filter.rawValue])
                        if filter != .all {
                            AppAnalytics.feature(.libraryFilter, source: AnalyticsSource.library.rawValue, [.filter: filter.rawValue])
                        }
                    } label: {
                        GlassChip(
                            title: filter.title,
                            systemImage: filter.systemImage,
                            tint: activeFilter == filter ? .accentColor : nil
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, DesignSystem.Spacing.l)
            .padding(.vertical, DesignSystem.Spacing.s)
        }
    }

    // MARK: - Content area

    @ViewBuilder
    private var contentArea: some View {
        if documents.isEmpty {
            emptyState
        } else if filteredDocuments.isEmpty {
            if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                // A filter or folder emptied the list, not a search: say so
                // instead of showing `No Results for ""`.
                filterEmptyState
            } else {
                ContentUnavailableView {
                    Label("No Results for \"\(searchText)\"", systemImage: "magnifyingglass")
                } description: {
                    Text("No titles or contents match. Ask AI to search inside every document instead.")
                } actions: {
                    Button {
                        if entitlements.canUse(.aiAction) {
                            showingAskLibrary = true
                        } else {
                            paywallSource = .search
                            showingPaywall = true
                        }
                    } label: {
                        Label("Ask your Library", systemImage: "sparkle.magnifyingglass")
                    }
                    .compatGlassButtonStyle(prominent: true)
                }
            }
        } else {
            switch viewMode {
            case .grid: documentGrid
            case .list: documentList
            }
        }
    }

    @ViewBuilder
    private var filterEmptyState: some View {
        if let folder = selectedFolder {
            ContentUnavailableView {
                Label("Nothing in \u{201C}\(folder.name)\u{201D}", systemImage: "folder")
            } description: {
                Text(activeFilter.emptyInFolderMessage)
            } actions: {
                Button("Show All Documents") {
                    selectedFolder = nil
                    activeFilter = .all
                }
                .compatGlassButtonStyle()
            }
        } else {
            ContentUnavailableView {
                Label(activeFilter.emptyTitle, systemImage: activeFilter.systemImage)
            } description: {
                Text(activeFilter.emptyDescription)
            } actions: {
                Button("Show All") { activeFilter = .all }
                    .compatGlassButtonStyle()
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No PDFs yet", systemImage: "books.vertical")
        } description: {
            Text("Import a PDF or scan a document to get started.")
        } actions: {
            VStack(spacing: DesignSystem.Spacing.s) {
                Button("Import Files") {
                    scanSource = .libraryEmptyState
                    showingImporter = true
                }
                .compatGlassButtonStyle(prominent: true)
                if VNDocumentCameraViewController.isSupported {
                    Button("Scan Document") {
                        scanSource = .libraryEmptyState
                        showingScanner = true
                    }
                    .compatGlassButtonStyle()
                }
            }
        }
    }

    private var documentGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: DesignSystem.Spacing.l) {
                ForEach(filteredDocuments) { doc in
                    NavigationLink(value: doc) {
                        DocumentCard(document: doc)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        documentContextMenu(for: doc)
                    }
                }
            }
            .padding(DesignSystem.Spacing.l)
        }
    }

    private var documentList: some View {
        List {
            ForEach(filteredDocuments) { doc in
                NavigationLink(value: doc) {
                    DocumentListRow(document: doc)
                }
                .contextMenu {
                    documentContextMenu(for: doc)
                }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private func documentContextMenu(for doc: Document) -> some View {
        if horizontalSizeClass == .regular {
            Button {
                AppAnalytics.libraryAction(.openNewWindow)
                openWindow(value: doc.id)
            } label: {
                Label("Open in New Window", systemImage: "macwindow.badge.plus")
            }
            Divider()
        }
        Button {
            doc.isFavorite.toggle()
            AppAnalytics.libraryAction(.favorite, [.value: doc.isFavorite ? "on" : "off"])
        } label: {
            Label(
                doc.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                systemImage: doc.isFavorite ? "star.slash" : "star"
            )
        }
        Menu {
            Button {
                doc.folder = nil
                AppAnalytics.libraryAction(.moveToFolder, [.option: "none"])
            } label: {
                HStack {
                    Text("(No folder)")
                    if doc.folder == nil { Image(systemName: "checkmark") }
                }
            }
            if !folders.isEmpty { Divider() }
            ForEach(folders) { folder in
                Button {
                    doc.folder = folder
                    AppAnalytics.libraryAction(.moveToFolder, [.option: "folder"])
                } label: {
                    HStack {
                        Text(folder.breadcrumb)
                        if doc.folder?.id == folder.id { Image(systemName: "checkmark") }
                    }
                }
            }
            // Folders could only be created from Manage Folders, so with none
            // yet this menu offered nothing but "(No folder)".
            Divider()
            Button {
                newFolderName = ""
                newFolderDocument = doc
            } label: {
                Label("New Folder…", systemImage: "folder.badge.plus")
            }
        } label: {
            Label("Move to Folder", systemImage: "folder")
        }
        Menu {
            if !tags.isEmpty {
                ForEach(tags) { tag in
                    Button {
                        toggleTag(tag, on: doc)
                    } label: {
                        HStack {
                            Text(tag.name)
                            if (doc.tags ?? []).contains(where: { $0.id == tag.id }) {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                Divider()
            }
            Button {
                newTagDocument = doc
                newTagName = ""
            } label: {
                Label("New Tag…", systemImage: "tag.badge.plus")
            }
        } label: {
            Label("Tags", systemImage: "tag")
        }
        Button {
            renameText = doc.title
            renamingDoc = doc
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button {
            duplicate(doc)
        } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }
        if doc.ocrText == nil && !isProcessingScan {
            Button {
                makeSearchable(doc)
            } label: {
                Label("Make Searchable (OCR)", systemImage: "text.viewfinder")
            }
        }
        ShareLink(item: doc.shareItem, preview: doc.sharePreview) {
            Label("Share", systemImage: "square.and.arrow.up")
        }

        Divider()
        Button(role: .destructive) {
            // Deletion removes the file from iCloud on every device and
            // cascades bookmarks; confirm before doing it.
            deletingDoc = doc
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    // MARK: - Actions

    private func toggleTag(_ tag: Tag, on doc: Document) {
        var tags = doc.tags ?? []
        if let index = tags.firstIndex(where: { $0.id == tag.id }) {
            tags.remove(at: index)
        } else {
            tags.append(tag)
        }
        doc.tags = tags
        AppAnalytics.libraryAction(.tags, [.option: "toggle"])
    }

    private func makeSearchable(_ doc: Document) {
        let url = doc.fileURL
        scanTask = Task {
            isProcessingScan = true
            defer {
                isProcessingScan = false
                scanTask = nil
            }
            let output = FileManager.default.temporaryDirectory.appending(path: "searchable-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: output) }
            do {
                await DocumentStorage.ensureDownloaded(at: url)
                let protection = PDFProtection.capture(at: url).resolvedForWriting()
                let text = try await OCRPipeline.addTextLayer(toPDFAt: url, writingTo: output, protection: protection)
                try Self.replaceCoordinated(url, with: output)
                protection.persist(for: url)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if protection.isEncrypted {
                    if !trimmed.isEmpty { LockedTextStore.store(text, for: url) }
                } else {
                    doc.ocrText = trimmed.isEmpty ? nil : text
                }
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    doc.fileSize = Int64(size)
                }
                try? modelContext.save()
                Haptics.success()
                if trimmed.isEmpty {
                    importError = String(localized: "No text was found on these pages.")
                }
            } catch is CancellationError {
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    nonisolated private static func replaceCoordinated(_ url: URL, with newFile: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: newFile)
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError { throw error }
    }

    private func duplicate(_ doc: Document) {
        Task {
            do {
                try await DocumentStorage.duplicate(doc, in: modelContext)
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    /// Pushes the document the router asked us to show, popping anything
    /// already on the stack so the user lands directly on it.
    private func openIncomingDocumentIfNeeded() {
        guard isStorageReady, let doc = incomingRouter.takeDocumentToOpen(in: modelContext) else { return }
        if !path.isEmpty { path.removeLast(path.count) }
        path.append(doc)
    }

    private func handleImport(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            // Router validates, converts images, de-duplicates and files the
            // result into the folder currently being viewed.
            incomingRouter.handle(urls: urls, folder: selectedFolder, source: .filesPicker)
        case .failure(let error):
            AppAnalytics.log(.importFailed, [.source: AnalyticsSource.filesPicker.rawValue, .errorType: AppAnalytics.errorLabel(error)])
            importError = error.localizedDescription
        }
    }

    private func importConflictCopies(_ copies: [ICloudConflictCopy]) {
        guard isStorageReady else { return }
        for copy in copies {
            let knownIDs = Set(documents.map(\.id))
            let original = documents.first { $0.id == copy.documentID }
            if let imported = try? DocumentStorage.importPDF(from: copy.fileURL, into: modelContext),
               !knownIDs.contains(imported.id) {
                let date = copy.modifiedAt.formatted(date: .abbreviated, time: .shortened)
                let baseTitle = original?.title ?? imported.title
                imported.title = String(localized: "\(baseTitle) (conflict \(date))")
                imported.folder = original?.folder
                try? modelContext.save()
            }
            syncMonitor.markConflictCopyHandled(copy)
        }
    }

    private func handleScan(_ result: Result<ScannedPages, any Error>) {
        switch result {
        case .success(let pages) where !pages.isEmpty:
            let targetFolder = selectedFolder
            let source = scanSource
            scanTask = Task {
                isProcessingScan = true
                defer {
                    isProcessingScan = false
                    scanTask = nil
                }
                let started = Date()
                do {
                    let scanned = try await ScanToPDF.createDocument(from: pages, in: modelContext)
                    if let folder = targetFolder {
                        scanned.folder = folder
                    }
                    ScanAnalytics.completed(pages: pages.count, source: source, startedAt: started, context: modelContext)
                    ReviewPrompt.requestIfNeeded(using: requestReview)
                } catch is CancellationError {
                    AppAnalytics.log(.scanFailed, [.errorType: "cancelled"])
                } catch {
                    ScanAnalytics.failed(error, source: source)
                    importError = error.localizedDescription
                }
            }
        case .success(let pages):
            pages.discard()
        case .failure(let error):
            ScanAnalytics.failed(error, source: scanSource)
            importError = error.localizedDescription
        }
    }
}

// MARK: - Library view mode

enum LibraryViewMode: String { case grid, list }

enum LibrarySort: String, CaseIterable, Identifiable {
    case dateAdded, name, lastOpened, size
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .dateAdded: "Date Added"
        case .name: "Name"
        case .lastOpened: "Last Opened"
        case .size: "Size"
        }
    }

    var systemImage: String {
        switch self {
        case .dateAdded: "calendar"
        case .name: "textformat"
        case .lastOpened: "clock"
        case .size: "internaldrive"
        }
    }

    func sorted(_ documents: [Document]) -> [Document] {
        switch self {
        case .dateAdded:
            documents.sorted { $0.addedAt > $1.addedAt }
        case .name:
            documents.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .lastOpened:
            documents.sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
        case .size:
            documents.sorted { $0.fileSize > $1.fileSize }
        }
    }
}

// MARK: - SmartFilter

enum SmartFilter: String, CaseIterable, Identifiable {
    case all, recent, favorites, signed, unread
    var id: Self { self }
    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .recent: String(localized: "Recent")
        case .favorites: String(localized: "Favorites")
        case .signed: String(localized: "Signed")
        case .unread: String(localized: "Unread")
        }
    }
    var emptyInFolderMessage: String {
        switch self {
        case .all: String(localized: "Use a document's context menu to move it into this folder.")
        case .recent: String(localized: "No recent documents in this folder.")
        case .favorites: String(localized: "No favorite documents in this folder.")
        case .signed: String(localized: "No signed documents in this folder.")
        case .unread: String(localized: "No unread documents in this folder.")
        }
    }
    var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .recent: "clock"
        case .favorites: "star.fill"
        case .signed: "signature"
        case .unread: "envelope.badge"
        }
    }

    var emptyTitle: String {
        switch self {
        case .all: "No Documents"
        case .recent: "Nothing Opened Recently"
        case .favorites: "No Favorites Yet"
        case .signed: "No Signed Documents"
        case .unread: "All Caught Up"
        }
    }

    var emptyDescription: String {
        switch self {
        case .all: "Import a PDF or scan a document to get started."
        case .recent: "Documents you open in the next seven days show up here."
        case .favorites: "Use a document's context menu to add it to Favorites."
        case .signed: "Documents you sign in the Reader are collected here."
        case .unread: "Every document has been opened at least once."
        }
    }
}

// MARK: - DocumentCard

private struct DocumentCard: View {
    let document: Document

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.s) {
                DocumentThumbnailView(
                    documentID: document.id,
                    documentURL: document.fileURL,
                    thumbnailData: document.thumbnailData,
                    placeholderIconSize: 32
                )
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
                    if document.isFavorite {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                            .padding(DesignSystem.Spacing.xs)
                    }
                }
                Text(document.title)
                    .font(.headline)
                    .lineLimit(2)
                if let tags = document.tags, !tags.isEmpty {
                    TagRow(tags: tags, limit: 3)
                }
                HStack(spacing: DesignSystem.Spacing.xs) {
                    Text(document.pageCountLabel)
                    if document.ocrText != nil {
                        Text("·")
                        Image(systemName: "text.viewfinder")
                    }
                    if document.isSigned {
                        Text("·")
                        Image(systemName: "signature")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - DocumentListRow

private struct DocumentListRow: View {
    let document: Document

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            DocumentThumbnailView(
                documentID: document.id,
                documentURL: document.fileURL,
                thumbnailData: document.thumbnailData,
                placeholderIconSize: 16
            )
            .frame(width: 44, height: 56)
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                HStack(spacing: DesignSystem.Spacing.xs) {
                    Text(document.title)
                        .font(.headline)
                        .lineLimit(1)
                    if document.isFavorite {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                            .font(.caption)
                    }
                }
                HStack(spacing: DesignSystem.Spacing.xs) {
                    Text(document.pageCountLabel)
                    if document.ocrText != nil {
                        Text("·")
                        Image(systemName: "text.viewfinder")
                    }
                    if document.isSigned {
                        Text("·")
                        Image(systemName: "signature")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let tags = document.tags, !tags.isEmpty {
                    TagRow(tags: tags, limit: 4)
                }
            }
            Spacer()
        }
        .padding(.vertical, DesignSystem.Spacing.xs)
    }
}

private struct TagRow: View {
    let tags: [Tag]
    let limit: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tags.prefix(limit)) { tag in
                Text(tag.name)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.tint.opacity(0.18)))
            }
            if tags.count > limit {
                Text("+\(tags.count - limit)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    LibraryHomeView()
        .modelContainer(for: [Document.self, Folder.self, Tag.self], inMemory: true)
}
