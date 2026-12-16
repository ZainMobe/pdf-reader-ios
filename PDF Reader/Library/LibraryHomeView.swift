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

    @State private var showingScanner = false
    @State private var showingFolderManager = false
    @State private var importError: String?
    @State private var isProcessingScan = false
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

    private let entitlements = EntitlementStore.shared
    private let incomingRouter = IncomingFileRouter.shared
    private let syncMonitor = ICloudSyncMonitor.shared

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var chipHighlight

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 150), spacing: DesignSystem.Spacing.l)]
    }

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
                    .transition(DesignSystem.Motion.dropTransition)
                }
                filterChips
                contentArea
                    .motion(DesignSystem.Motion.layout, value: trimmedSearch)
            }
            .motion(DesignSystem.Motion.layout, value: entitlements.isPro)
            // Ads only alongside real content: AdMob doesn't allow ads on
            // empty screens. Applied to the root list only, so the Reader
            // and other pushed screens never carry a banner.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !filteredDocuments.isEmpty {
                    AdBannerSlot(placement: .libraryBanner)
                        .transition(DesignSystem.Motion.riseTransition)
                }
            }
            // iPad / Mac: drop PDFs and images from Files, Photos, Mail.
            .dropDestination(for: URL.self) { urls, _ in
                incomingRouter.handle(urls: urls, stageSynchronously: true, folder: selectedFolder, source: .dragDrop)
                return true
            } isTargeted: { targeted in
                withMotion(DesignSystem.Motion.snappy) { isDropTargeted = targeted }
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
            // Files arriving from Open-in / Share Extension / drop ask to be shown.
            .onChange(of: incomingRouter.documentToOpen) { _, newValue in
                guard newValue != nil else { return }
                openIncomingDocumentIfNeeded()
            }
            .onAppear {
                openIncomingDocumentIfNeeded()
            }
            #if DEBUG
            .onChange(of: ScreenshotDemo.shared.libraryPopToken) { _, _ in
                path = NavigationPath()
            }
            #endif
            .navigationTitle(navTitle)
            .searchable(text: $searchText, prompt: "Search title or contents")
            .searchReturnKeyDismissesKeyboard()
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
                syncMonitor.start()
                await ThumbnailBackfill.runIfNeeded(in: modelContext)
                await SearchableTextBackfill.runIfNeeded(in: modelContext)
                WidgetPublisher.schedule(from: documents)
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
                        withMotion(DesignSystem.Motion.layout) {
                            DocumentStorage.delete(doc, in: modelContext)
                        }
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
                    Button {
                        withMotion(DesignSystem.Motion.content) {
                            libraryViewModeRaw = viewMode == .grid
                                ? LibraryViewMode.list.rawValue
                                : LibraryViewMode.grid.rawValue
                        }
                        AppAnalytics.libraryAction(.libraryViewMode, [.value: libraryViewModeRaw])
                        AppAnalytics.setUserProperty(.libraryViewMode, libraryViewModeRaw)
                    } label: {
                        Label(
                            viewMode == .grid ? "List View" : "Grid View",
                            systemImage: viewMode == .grid ? "list.bullet" : "square.grid.2x2"
                        )
                        .contentTransition(.symbolEffect(.replace))
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    addMenu
                }
            }
            .navigationDestination(for: Document.self) { doc in
                ReaderView(document: doc)
            }
            .fullScreenCover(isPresented: $showingScanner) {
                ScannerLauncher(onCompletion: handleScan)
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
                                .numericTransition()
                        }
                        .padding(.horizontal, DesignSystem.Spacing.l)
                        .padding(.vertical, DesignSystem.Spacing.m)
                        .compatGlass(.capsule)
                        .transition(DesignSystem.Motion.riseTransition)
                    }
                    if isProcessingScan {
                        HStack(spacing: DesignSystem.Spacing.s) {
                            ProgressView()
                            Text("Running OCR…")
                                .font(.footnote)
                        }
                        .padding(.horizontal, DesignSystem.Spacing.l)
                        .padding(.vertical, DesignSystem.Spacing.m)
                        .compatGlass(.capsule)
                        .transition(DesignSystem.Motion.riseTransition)
                    }
                }
                .padding(.bottom, DesignSystem.Spacing.xl)
                .motion(DesignSystem.Motion.content, value: syncMonitor.inProgressCount)
                .motion(DesignSystem.Motion.content, value: isProcessingScan)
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
        selectedFolder?.name ?? String(localized: "Library")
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

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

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
                doc.title.localizedStandardContains(trimmed)
                    || (doc.ocrText?.localizedStandardContains(trimmed) ?? false)
                    || (doc.tags ?? []).contains { $0.name.localizedStandardContains(trimmed) }
            }
        }

        return result
    }

    // MARK: - Toolbar

    private var folderMenu: some View {
        Menu {
            Button {
                withMotion(DesignSystem.Motion.layout) { selectedFolder = nil }
                AppAnalytics.libraryAction(.folders, [.option: "show_all"])
            } label: {
                Label("All Documents", systemImage: "tray.full")
            }
            if !folders.isEmpty {
                Divider()
                ForEach(folders) { folder in
                    Button {
                        withMotion(DesignSystem.Motion.layout) { selectedFolder = folder }
                        AppAnalytics.libraryAction(.folders, [.option: "open"])
                    } label: {
                        HStack {
                            Image(systemName: "folder")
                            Text(folder.name)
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
                Label("Manage Folders…", systemImage: "folder.badge.gearshape")
            }
        } label: {
            if let selectedFolder {
                Label(selectedFolder.name, systemImage: "folder")
            } else {
                Label("All Documents", systemImage: "tray.full")
            }
        }
    }

    private var addMenu: some View {
        Menu {
            Button {
                scanSource = .libraryMenu
                incomingRouter.requestImport(into: selectedFolder)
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
                        guard filter != activeFilter else { return }
                        Haptics.selection()
                        withMotion(DesignSystem.Motion.layout) { activeFilter = filter }
                        AppAnalytics.log(.libraryFilter, [.filter: filter.rawValue])
                        if filter != .all {
                            AppAnalytics.feature(.libraryFilter, source: AnalyticsSource.library.rawValue, [.filter: filter.rawValue])
                        }
                    } label: {
                        GlassChip(
                            title: String(localized: String.LocalizationValue(filter.title)),
                            systemImage: filter.systemImage,
                            tint: activeFilter == filter ? .brandFill : nil,
                            foreground: activeFilter == filter ? .white : nil
                        )
                        .background {
                            if activeFilter == filter {
                                Capsule()
                                    .fill(Color.brandFill)
                                    .matchedGeometryEffect(id: reduceMotion ? AnyHashable(filter) : AnyHashable("activeFilter"), in: chipHighlight)
                            }
                        }
                    }
                    .buttonStyle(.pressable)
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
                .transition(DesignSystem.Motion.stateTransition)
        } else if filteredDocuments.isEmpty {
            if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                // A filter or folder emptied the list, not a search: say so
                // instead of showing `No Results for ""`.
                filterEmptyState
                    .transition(DesignSystem.Motion.stateTransition)
            } else {
                ContentUnavailableView {
                    Label("No Results for \"\(searchText)\"", systemImage: "magnifyingglass")
                } description: {
                    Text("No titles or contents match. Ask AI to search inside every document instead.")
                } actions: {
                    Button {
                        if entitlements.unlock(.aiAction) {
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
                .transition(DesignSystem.Motion.stateTransition)
            }
        } else {
            switch viewMode {
            case .grid: documentGrid.transition(.opacity)
            case .list: documentList.transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private var filterEmptyState: some View {
        if let folder = selectedFolder {
            ContentUnavailableView {
                Label("Nothing in \u{201C}\(folder.name)\u{201D}", systemImage: "folder")
            } description: {
                Text(activeFilter == .all
                     ? "Use a document's context menu to move it into this folder."
                     : "No \(activeFilter.title.lowercased()) documents in this folder.")
            } actions: {
                Button("Show All Documents") {
                    withMotion(DesignSystem.Motion.layout) {
                        selectedFolder = nil
                        activeFilter = .all
                    }
                }
                .compatGlassButtonStyle()
            }
        } else {
            ContentUnavailableView {
                Label(activeFilter.emptyTitle, systemImage: activeFilter.systemImage)
            } description: {
                Text(activeFilter.emptyDescription)
            } actions: {
                Button("Show All") {
                    withMotion(DesignSystem.Motion.layout) { activeFilter = .all }
                }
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
                    incomingRouter.requestImport(into: selectedFolder)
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

    private var continueReadingDocuments: [Document] {
        guard activeFilter == .all, selectedFolder == nil,
              searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return documents
            .filter { $0.lastOpenedAt != nil && $0.pageCount > 1 && $0.readingProgress < 1 }
            .sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
            .prefix(5)
            .map { $0 }
    }

    private var continueReadingShelf: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignSystem.Spacing.m) {
                ForEach(continueReadingDocuments) { doc in
                    NavigationLink(value: doc) {
                        ContinueReadingCard(document: doc)
                    }
                    .buttonStyle(.pressable)
                    .contextMenu {
                        documentContextMenu(for: doc)
                    }
                    .transition(DesignSystem.Motion.itemTransition)
                }
            }
        }
        .scrollClipDisabled()
    }

    private var documentCountLabel: String {
        filteredDocuments.count.formatted()
    }

    private var documentGrid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
                if !continueReadingDocuments.isEmpty {
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
                        SectionHeader("Continue Reading")
                        continueReadingShelf
                    }
                    .transition(DesignSystem.Motion.dropTransition)
                    SectionHeader("All Documents") {
                        Text(documentCountLabel)
                            .numericTransition()
                    }
                    .padding(.bottom, -DesignSystem.Spacing.s)
                    .transition(.opacity)
                }
                LazyVGrid(columns: columns, spacing: DesignSystem.Spacing.xl) {
                    ForEach(filteredDocuments) { doc in
                        NavigationLink(value: doc) {
                            DocumentCard(document: doc)
                        }
                        .buttonStyle(.pressable)
                        .contextMenu {
                            documentContextMenu(for: doc)
                        }
                        .transition(DesignSystem.Motion.itemTransition)
                    }
                }
            }
            .padding(.horizontal, DesignSystem.Spacing.l)
            .padding(.top, DesignSystem.Spacing.s)
            .padding(.bottom, DesignSystem.Spacing.xl)
        }
    }

    private var documentList: some View {
        List {
            if !continueReadingDocuments.isEmpty {
                Section {
                    continueReadingShelf
                        .listRowInsets(EdgeInsets(top: DesignSystem.Spacing.s, leading: DesignSystem.Spacing.l, bottom: DesignSystem.Spacing.s, trailing: DesignSystem.Spacing.l))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } header: {
                    SectionHeader("Continue Reading")
                        .textCase(nil)
                }
                .headerProminence(.increased)
            }
            Section {
                ForEach(filteredDocuments) { doc in
                    NavigationLink(value: doc) {
                        DocumentListRow(document: doc)
                    }
                    .contextMenu {
                        documentContextMenu(for: doc)
                    }
                }
            } header: {
                if !continueReadingDocuments.isEmpty {
                    SectionHeader("All Documents") {
                        Text(documentCountLabel)
                            .numericTransition()
                    }
                    .textCase(nil)
                }
            }
            .headerProminence(.increased)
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
            Haptics.selection()
            withMotion(DesignSystem.Motion.selection) { doc.isFavorite.toggle() }
            AppAnalytics.libraryAction(.favorite, [.value: doc.isFavorite ? "on" : "off"])
        } label: {
            Label(
                doc.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                systemImage: doc.isFavorite ? "star.slash" : "star"
            )
        }
        Menu {
            Button {
                withMotion(DesignSystem.Motion.layout) { doc.folder = nil }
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
                    withMotion(DesignSystem.Motion.layout) { doc.folder = folder }
                    AppAnalytics.libraryAction(.moveToFolder, [.option: "folder"])
                } label: {
                    HStack {
                        Text(folder.name)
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
        withMotion(DesignSystem.Motion.selection) { doc.tags = tags }
        AppAnalytics.libraryAction(.tags, [.option: "toggle"])
    }

    /// Pushes the document the router asked us to show, popping anything
    /// already on the stack so the user lands directly on it.
    private func openIncomingDocumentIfNeeded() {
        guard let doc = incomingRouter.takeDocumentToOpen(in: modelContext) else { return }
        if !path.isEmpty { path.removeLast(path.count) }
        path.append(doc)
    }

    private func handleScan(_ result: Result<[UIImage], any Error>) {
        switch result {
        case .success(let images) where !images.isEmpty:
            let targetFolder = selectedFolder
            let source = scanSource
            Task {
                isProcessingScan = true
                defer { isProcessingScan = false }
                let started = Date()
                do {
                    let scanned = try await ScanToPDF.createDocument(from: images, in: modelContext)
                    if let folder = targetFolder {
                        scanned.folder = folder
                    }
                    ScanAnalytics.completed(pages: images.count, source: source, startedAt: started, context: modelContext)
                    incomingRouter.openDocument(scanned.id, source: source)
                    ReviewPrompt.requestIfNeeded(using: requestReview)
                } catch {
                    ScanAnalytics.failed(error, source: source)
                    importError = error.localizedDescription
                }
            }
        case .success:
            break
        case .failure(let error):
            ScanAnalytics.failed(error, source: scanSource)
            importError = error.localizedDescription
        }
    }
}

// MARK: - Library view mode

enum LibraryViewMode: String { case grid, list }

// MARK: - SmartFilter

enum SmartFilter: String, CaseIterable, Identifiable {
    case all, recent, favorites, signed, unread
    var id: Self { self }
    var title: String {
        switch self {
        case .all: "All"
        case .recent: "Recent"
        case .favorites: "Favorites"
        case .signed: "Signed"
        case .unread: "Unread"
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
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
            Color.clear
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay {
                    DocumentThumbnailView(
                        documentID: document.id,
                        documentURL: document.fileURL,
                        thumbnailData: document.thumbnailData,
                        placeholderIconSize: 32,
                        fillsFrame: true
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: DesignSystem.Radius.medium - 4, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: DesignSystem.Radius.medium - 4, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.10), radius: 10, x: 0, y: 5)
                .overlay(alignment: .topLeading) {
                    if document.isUnread {
                        NewBadge()
                            .padding(DesignSystem.Spacing.s)
                            .transition(DesignSystem.Motion.itemTransition)
                    }
                }
                .overlay(alignment: .bottom) {
                    HStack(alignment: .bottom, spacing: DesignSystem.Spacing.xs) {
                        if let tags = document.tags, !tags.isEmpty {
                            TagRow(tags: tags, limit: 1)
                        }
                        Spacer(minLength: 0)
                        DocumentStatusIcons(document: document)
                    }
                    .padding(DesignSystem.Spacing.s)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                Text(document.metadataLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct DocumentListRow: View {
    let document: Document

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            DocumentThumbnailView(
                documentID: document.id,
                documentURL: document.fileURL,
                thumbnailData: document.thumbnailData,
                placeholderIconSize: 16,
                fillsFrame: true
            )
            .frame(width: 48, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: DesignSystem.Spacing.xs) {
                    if document.isUnread {
                        Circle()
                            .fill(.tint)
                            .frame(width: 8, height: 8)
                            .accessibilityLabel("New")
                    }
                    Text(document.title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                }
                Text(document.metadataLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let tags = document.tags, !tags.isEmpty {
                    TagRow(tags: tags, limit: 3)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            DocumentStatusIcons(document: document, onMaterial: false)
        }
        .padding(.vertical, DesignSystem.Spacing.xs)
    }
}

private struct DocumentStatusIcons: View {
    let document: Document
    var onMaterial: Bool = true

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.xs) {
            if document.isSigned {
                icon("checkmark.seal.fill", tint: .green, label: "Signed")
                    .transition(DesignSystem.Motion.transition(.scale(scale: 0.4).combined(with: .opacity)))
            }
            if document.isFavorite {
                icon("star.fill", tint: .yellow, label: "Favorite")
                    .transition(DesignSystem.Motion.transition(.scale(scale: 0.4).combined(with: .opacity)))
            }
        }
        .motion(DesignSystem.Motion.bouncy, value: document.isFavorite)
    }

    @ViewBuilder
    private func icon(_ systemImage: String, tint: Color, label: LocalizedStringKey) -> some View {
        let image = Image(systemName: systemImage)
            .font(.caption.weight(.bold))
            .foregroundStyle(tint)
            .accessibilityLabel(label)
        if onMaterial {
            image
                .frame(width: 24, height: 24)
                .background(.regularMaterial, in: Circle())
        } else {
            image
        }
    }
}

private struct NewBadge: View {
    var body: some View {
        Text("New")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.brandFill, in: Capsule())
    }
}

private struct TagRow: View {
    let tags: [Tag]
    let limit: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tags.prefix(limit)) { tag in
                HStack(spacing: 4) {
                    Circle()
                        .fill(DesignSystem.Palette.color(named: tag.colorHex))
                        .frame(width: 6, height: 6)
                    Text(tag.name)
                        .lineLimit(1)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.regularMaterial, in: Capsule())
            }
            if tags.count > limit {
                Text("+\(tags.count - limit)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule())
            }
        }
    }
}

private struct ContinueReadingCard: View {
    let document: Document

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            DocumentThumbnailView(
                documentID: document.id,
                documentURL: document.fileURL,
                thumbnailData: document.thumbnailData,
                placeholderIconSize: 16,
                fillsFrame: true
            )
            .frame(width: 52, height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                Text(document.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text("Page \(document.currentPageNumber) of \(max(document.pageCount, 1))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ReadingProgressBar(progress: document.readingProgress)
                    .padding(.top, 2)
            }
            Image(systemName: "play.circle.fill")
                .font(.title2)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
        }
        .padding(DesignSystem.Spacing.m)
        .containerRelativeFrame(.horizontal) { length, _ in
            min(length * 0.82, 360)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: DesignSystem.Radius.medium, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignSystem.Radius.medium, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens where you left off")
    }
}

#Preview {
    LibraryHomeView()
        .modelContainer(for: [Document.self, Folder.self, Tag.self], inMemory: true)
}
