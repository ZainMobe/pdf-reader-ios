import SwiftUI
import PDFKit
import SwiftData
import StoreKit

/// ReaderView — the full reading surface for a single `Document`.
///
/// Toolbar layout:
///   - Browse (free): page thumbnails, outline, bookmarks
///   - Markup menu (free): highlight, sticky note, ink
///   - Edit menu (Pro): add text, redact selection, edit pages
///   - Sign (Pro), AI menu (Pro): summarize, chat
///   - View options (free): page modes, scroll direction
struct ReaderView: View {
    @Bindable var document: Document
    @State private var displayMode: PDFDisplayMode = .singlePageContinuous
    @State private var displayDirection: PDFDisplayDirection = .vertical
    @AppStorage(AppSettings.defaultDisplayMode) private var defaultDisplayModeRaw: Int = PDFDisplayMode.singlePageContinuous.rawValue
    @AppStorage(AppSettings.defaultDisplayDirection) private var defaultDisplayDirectionRaw: Int = PDFDisplayDirection.vertical.rawValue
    @State private var didApplyDefaults = false
    @AppStorage(ReaderTheme.storageKey) private var themeRaw: String = ReaderTheme.light.rawValue
    @State private var showingReflow = false
    @State private var aiPanel: ReaderAIPanel?
    @State private var aiPanelStyle: ReaderAIPanelStyle = .sheet
    @State private var foldGeometry = FoldGeometry()
    @State private var chromeHidden = false
    @State private var safeInsets = EdgeInsets()
    @State private var chromeHideTask: Task<Void, Never>?
    @AppStorage("reader.sidebarPinned") private var sidebarPinned = false
    @State private var showingFormFill = false
    @State private var showingSearch = false
    @State private var showingInfo = false
    @State private var exportedAnnotations: ExportedFile?
    @State private var isLocked = false
    /// True when the file can't be opened at all (not downloaded yet,
    /// corrupt, missing). Shows a retry state instead of a blank PDFView.
    @State private var openFailed = false
    @State private var isPreparing = true
    @State private var showingPasswordSheet = false
    @State private var passwordError: String?
    @State private var showingSignatureSheet = false
    /// Intermediate buffer: SignatureSheet's onSelect stores into this; when
    /// the signature sheet finishes dismissing (onDismiss) we hand it to
    /// `placementTrigger` to present the placement sheet. Two states are
    /// needed because SwiftUI can't present a sheet while another is still
    /// dismissing.
    @State private var capturedSignature: PlacementTrigger?
    @State private var placementTrigger: PlacementTrigger?
    @State private var showingPageEditor = false
    @State private var showingInkSheet = false
    @State private var inkPageIndex: Int = 0
    @State private var showingSidebar = false
    @State private var sidebarSnapshotPageIndex: Int = 0
    @State private var showingPaywall = false
    @State private var showingAddText = false
    /// A text box or sticky note the user tapped on the page.
    @State private var editingAnnotation: EditableAnnotation?
    /// Briefly shown after adding text or a note, so the user knows the new
    /// item can be dragged and tapped.
    @State private var placementHint: String?
    @State private var placementHintTask: Task<Void, Never>?
    @State private var showingNotePrompt = false
    @State private var noteText = ""
    @State private var showingWatermarkSheet = false
    @State private var showingFindRedact = false
    @State private var findRedactText = ""
    @State private var findRedactResult: String?
    @State private var showingApplyRedactions = false
    @State private var isApplyingRedactions = false
    @State private var redactionError: String?
    @State private var redactionResultMessage: String?
    @State private var pdfReloadToken = UUID()
    @State private var controller: ReaderController
    @State private var readAloud = ReadAloud()
    @State private var session = ReadingSessionTracker()
    @State private var paywallSource: AnalyticsSource = .reader
    @State private var inkSource: AnalyticsSource = .reader
    private let openSource: AnalyticsSource?

    init(document: Document, openSource: AnalyticsSource? = nil) {
        self.openSource = openSource
        _document = Bindable(wrappedValue: document)
        let controller = ReaderController()
        controller.initialPageIndex = document.lastPageIndex
        _controller = State(initialValue: controller)
    }

    private let entitlements = EntitlementStore.shared

    @AppStorage(AppSettings.cloudAIConsent) private var cloudConsent = false
    @AppStorage(AppSettings.aiProcessingMode) private var processingModeRaw = AIProcessingMode.automatic.rawValue
    @State private var showingCloudConsent = false
    @State private var pendingAIAction: (() -> Void)?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.requestReview) private var requestReview

    private var pdfSurface: some View {
        Group {
            if isPreparing {
                ProgressView("Opening…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if openFailed {
                openFailedPlaceholder
            } else if isLocked {
                lockedPlaceholder
            } else {
                PDFKitView(
                    url: document.fileURL,
                    documentID: document.id,
                    displayMode: effectiveDisplayMode,
                    displayDirection: $displayDirection,
                    controller: controller,
                    isRedactingArea: controller.isRedactingArea,
                    theme: readerTheme,
                    isPagedReading: isPagedReading,
                    onPageTap: { toggleChrome() },
                    onPencilAction: { startInk(source: .readerPencil) },
                    onAnnotationTapped: { annotation in
                        editingAnnotation = EditableAnnotation(annotation: annotation)
                    }
                )
                .id(pdfReloadToken)
                .background(Color(uiColor: readerTheme.viewBackground))
            }
        }
    }

    var body: some View {
        workspace
        // The tab bar belongs to the app's top level, not to a document. Left
        // visible, it sat on top of the bottom of every page (footers, page
        // numbers, signature lines).
        .toolbar(.hidden, for: .tabBar)
        .toolbar(isImmersive ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(isImmersive)
        .onChange(of: isPagedReading) { _, paged in
            if paged { scheduleChromeHide() } else { showChrome(autoHide: false) }
        }
        .onChange(of: document.lastPageIndex) { _, _ in
            if isPagedReading { hideChrome() }
        }
        .overlay(alignment: .bottom) {
            if let placementHint, readAloud.state == .idle {
                Text(placementHint)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DesignSystem.Spacing.l)
                    .padding(.vertical, DesignSystem.Spacing.s)
                    .compatGlass(.capsule)
                    .padding(.horizontal, DesignSystem.Spacing.l)
                    .padding(.bottom, DesignSystem.Spacing.xl)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(DesignSystem.Motion.snappy, value: placementHint)
        .overlay(alignment: .bottom) {
            if readAloud.state != .idle {
                ReadAloudControls(aloud: readAloud)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay(alignment: .topTrailing) {
            if !isLocked && controller.canUndo {
                undoFloatingButton
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .overlay(alignment: .top) {
            if controller.isRedactingArea && !isLocked {
                HStack(spacing: DesignSystem.Spacing.s) {
                    Image(systemName: "rectangle.dashed")
                    Text("Drag over anything to mark it for redaction.")
                        .font(.footnote)
                    Button("Done") { controller.isRedactingArea = false }
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, DesignSystem.Spacing.l)
                .padding(.vertical, DesignSystem.Spacing.s)
                .compatGlass(.capsule)
                .padding(.top, DesignSystem.Spacing.s)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay {
            if isApplyingRedactions {
                VStack(spacing: DesignSystem.Spacing.s) {
                    ProgressView()
                    Text("Removing content…").font(.subheadline)
                }
                .padding(DesignSystem.Spacing.xl)
                .compatGlass(.rect(DesignSystem.Radius.medium))
            }
        }
        .animation(DesignSystem.Motion.snappy, value: readAloud.state)
        .animation(DesignSystem.Motion.snappy, value: controller.canUndo)
        .animation(DesignSystem.Motion.snappy, value: controller.isRedactingArea)
        .alert("Find and Mark for Redaction", isPresented: $showingFindRedact) {
            TextField("Text to redact", text: $findRedactText)
                .textInputAutocapitalization(.never)
            Button("Mark All") {
                let r = controller.redactOccurrences(of: findRedactText)
                if r.marks > 0 { entitlements.recordUse(.editing) }
                AppAnalytics.log(.redactionMarked, [.option: "find", .marks: r.marks, .pages: r.pages])
                let unlocatedNote = r.unlocated == 0 ? "" : " \(r.unlocated) more \(r.unlocated == 1 ? "match was" : "matches were") found but can't be located precisely on the page. Cover \(r.unlocated == 1 ? "it" : "them") with Mark an Area."
                findRedactResult = r.marks == 0
                    ? (r.unlocated == 0
                        ? "No matches for \"\(findRedactText)\"."
                        : "Found \(r.unlocated) \(r.unlocated == 1 ? "match" : "matches") for \"\(findRedactText)\", but \(r.unlocated == 1 ? "it" : "they") can't be located precisely on the page. Nothing was marked. Cover \(r.unlocated == 1 ? "it" : "them") with Mark an Area.")
                    : "Marked \(r.marks) \(r.marks == 1 ? "match" : "matches") on \(r.pages) \(r.pages == 1 ? "page" : "pages")." + unlocatedNote + " Review them, then choose Apply Redactions."
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every occurrence in this document will be marked. Nothing is removed until you apply.")
        }
        .alert("Redaction", isPresented: Binding(
            get: { findRedactResult != nil || redactionResultMessage != nil },
            set: { if !$0 { findRedactResult = nil; redactionResultMessage = nil } }
        )) {
            Button("OK") { findRedactResult = nil; redactionResultMessage = nil }
        } message: {
            Text(redactionResultMessage ?? findRedactResult ?? "")
        }
        .confirmationDialog(
            "Apply \(controller.pendingRedactionCount) \(controller.pendingRedactionCount == 1 ? "redaction" : "redactions")?",
            isPresented: $showingApplyRedactions,
            titleVisibility: .visible
        ) {
            Button("Permanently Remove Content", role: .destructive) { applyRedactions() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Text and images under the marks are deleted from the file, not just covered. Marked pages are flattened. This cannot be undone.")
        }
        .alert("Couldn't redact", isPresented: Binding(
            get: { redactionError != nil }, set: { if !$0 { redactionError = nil } }
        )) {
            Button("OK") { redactionError = nil }
        } message: {
            Text(redactionError ?? "")
        }
        .alert("Couldn't save", isPresented: Binding(
            get: { controller.saveError != nil }, set: { if !$0 { controller.saveError = nil } }
        )) {
            Button("OK") { controller.saveError = nil }
        } message: {
            Text(controller.saveError ?? "")
        }
        .trackScreen(.reader)
        .onAppear {
            controller.onPageChanged = { [document, session] index in
                if document.lastPageIndex != index { document.lastPageIndex = index }
                session.pageViewed(index)
            }
            // Keep the Library card and file size in step with what was just
            // written; the persisted thumbnail otherwise shows the pre-edit
            // first page forever.
            controller.onSaved = { [document] in
                let url = document.fileURL
                Task {
                    let data = await Task.detached(priority: .utility) {
                        ThumbnailGenerator.persistableThumbnailData(at: url)
                    }.value
                    if let data { document.thumbnailData = data }
                    if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64 {
                        document.fileSize = size
                    }
                }
            }
        }
        .preferredColorScheme(readerTheme.prefersDarkChrome ? .dark : nil)
        .sheet(isPresented: $showingReflow) {
            ReflowReaderView(document: document, startPage: controller.currentPageIndex ?? 0) { page in
                controller.goToPage(page)
            }
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                viewMenu
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    AppAnalytics.readerAction(.findInDocument)
                    showingSearch = true
                } label: {
                    Label("Find", systemImage: "magnifyingglass")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    openBrowse()
                } label: {
                    Label("Browse", systemImage: canPinSidebar ? "sidebar.left" : "list.bullet.below.rectangle")
                }
            }
            if AIEngine.availability().isReady || AIEngine.availability() == .needsCloudConsent {
                ToolbarItem(placement: .topBarTrailing) {
                    aiMenu
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                markupMenu
            }
            ToolbarItem(placement: .topBarTrailing) {
                editMenu
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    startSigning()
                } label: {
                    proLabel("Sign", systemImage: "signature")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                moreMenu
            }
        }
        .cloudAIConsent(isPresented: $showingCloudConsent) {
            pendingAIAction?()
            pendingAIAction = nil
        }
        .sheet(item: aiPanelBinding(for: .sheet)) { panel in
            aiPanelView(panel)
        }
        #if DEBUG
        .task(id: ScreenshotDemo.shared.readerCommand?.id) {
            await runScreenshotDemoCommand()
        }
        #endif
        .sheet(isPresented: $showingFormFill) {
            FormFillSheet(document: document) {
                pdfReloadToken = UUID()
            }
        }
        .sheet(isPresented: $showingSearch) {
            SearchSheet(document: document) { pageIndex, bounds in
                controller.navigate(toPageIndex: pageIndex, bounds: bounds)
            }
        }
        .sheet(isPresented: $showingInfo) {
            DocumentInfoSheet(document: document)
        }
        .sheet(item: $exportedAnnotations) { file in
            ActivityShareSheet(items: [file.url])
        }
        .sheet(isPresented: $showingPasswordSheet) {
            PasswordPromptSheet(error: passwordError) { password in
                attemptUnlock(with: password)
            }
        }
        .sheet(
            isPresented: $showingSignatureSheet,
            onDismiss: {
                // Hand the captured signature to the placement-trigger
                // binding once the picker has finished dismissing. This
                // pattern (intermediate capture + .sheet(item:)) avoids
                // the race where pendingSignatureImage briefly reads as
                // nil while SwiftUI builds the second sheet's content.
                if let captured = capturedSignature {
                    placementTrigger = captured
                    capturedSignature = nil
                }
            }
        ) {
            SignatureSheet { image in
                capturedSignature = PlacementTrigger(
                    image: image,
                    pageIndex: controller.currentPageIndex ?? 0
                )
            }
        }
        .sheet(item: $placementTrigger) { trigger in
            SignaturePlacementSheet(
                document: document,
                pageIndex: trigger.pageIndex,
                signatureImage: trigger.image
            ) { bounds, rotation in
                controller.placeSignature(
                    trigger.image,
                    bounds: bounds,
                    rotationDegrees: rotation,
                    onPageAt: trigger.pageIndex
                )
                AppAnalytics.log(.signaturePlaced, [.pageBucket: AppAnalytics.pageBucket(document.pageCount)])
                AppAnalytics.feature(.signature, source: AnalyticsSource.reader.rawValue)
                document.isSigned = true
                entitlements.recordUse(.signing)
                ReviewPrompt.requestIfNeeded(using: requestReview)
            }
        }
        .sheet(isPresented: $showingPageEditor) {
            PageEditorView(document: document) {
                entitlements.recordUse(.editing)
                pdfReloadToken = UUID()
            }
        }
        .sheet(isPresented: $showingInkSheet) {
            InkSheet(document: document, pageIndex: inkPageIndex) { image in
                controller.stampInk(image, onPageAt: inkPageIndex)
                AppAnalytics.annotation(.ink, source: inkSource)
            }
        }
        .sheet(isPresented: $showingSidebar) {
            ReaderSidebarView(
                document: document,
                currentPageIndex: sidebarSnapshotPageIndex,
                onNavigatePage: { index in controller.goToPage(index) },
                onNavigateDestination: { index, point in controller.go(toPageIndex: index, point: point) },
                onNavigateAnnotation: { index, bounds in controller.navigate(toAnnotationAtPageIndex: index, bounds: bounds) }
            )
        }
        .sheet(isPresented: $showingPaywall) {
            PaywallView(source: paywallSource)
        }
        .sheet(isPresented: $showingAddText) {
            TextBoxSheet(isEditing: false, fontSize: controller.suggestedTextSize) { text, size, color in
                if controller.addText(text, fontSize: size, color: color) != nil {
                    entitlements.recordUse(.editing)
                    AppAnalytics.annotation(.text)
                    showPlacementHint("Drag the text to move it. Tap it to edit.")
                }
            }
        }
        .sheet(item: $editingAnnotation) { item in
            let annotation = item.annotation
            if ReaderController.isStickyNote(annotation) {
                StickyNoteSheet(
                    text: annotation.contents ?? "",
                    onSave: { controller.updateStickyNote(annotation, text: $0) },
                    onDelete: { controller.removeAnnotation(annotation) }
                )
            } else {
                TextBoxSheet(
                    isEditing: true,
                    text: annotation.contents ?? "",
                    fontSize: annotation.font?.pointSize ?? controller.suggestedTextSize,
                    color: TextBoxColor.closest(to: annotation.fontColor),
                    onSave: { text, size, color in
                        controller.updateText(annotation, content: text, fontSize: size, color: color)
                    },
                    onDelete: { controller.removeAnnotation(annotation) }
                )
            }
        }
        .alert("Add Sticky Note", isPresented: $showingNotePrompt) {
            TextField("Note text", text: $noteText)
            Button("Cancel", role: .cancel) { noteText = "" }
            Button("Add") {
                let text = noteText
                noteText = ""
                controller.addStickyNote(text: text)
                AppAnalytics.annotation(.stickyNote, [.option: text.isEmpty ? "empty" : "text"])
                showPlacementHint("Note added in the margin. Tap it to open, drag it to move.")
            }
        } message: {
            Text("The note icon goes in the page margin. Tap it to read, edit or delete the note.")
        }
        .sheet(isPresented: $showingWatermarkSheet) {
            WatermarkView(preselected: document, analyticsSource: .reader)
        }
        .task {
            if !didApplyDefaults {
                displayMode = PDFDisplayMode(rawValue: defaultDisplayModeRaw) ?? .singlePageContinuous
                displayDirection = PDFDisplayDirection(rawValue: defaultDisplayDirectionRaw) ?? .vertical
                didApplyDefaults = true
            }
            await prepareDocument()
            document.lastOpenedAt = Date()
            document.isUnread = false
            logOpenIfNeeded()
        }
        .onChange(of: displayMode) { old, new in
            guard session.didLogOpen, old != new else { return }
            AppAnalytics.readerAction(.displayMode, [.displayMode: displayModeName])
        }
        .onChange(of: displayDirection) { old, new in
            guard session.didLogOpen, old != new else { return }
            AppAnalytics.readerAction(.displayMode, [.displayMode: displayModeName])
        }
        .onChange(of: themeRaw) { _, newTheme in
            AppAnalytics.readerAction(.readerTheme, [.theme: newTheme])
            AppAnalytics.setUserProperty(.readerTheme, newTheme)
        }
        .onDisappear {
            session.finish(pageCount: document.pageCount, theme: themeRaw, displayMode: displayModeName)
            // Speech would otherwise keep going (and keep other apps ducked)
            // after the reader is popped.
            readAloud.stop()
            placementHintTask?.cancel()
            controller.flushSave()
            controller.disconnect()
        }
        .onChange(of: scenePhase) { _, newPhase in
            // Flush pending annotation saves before the app suspends. Without
            // this, the 1-second debounce can swallow recent edits when the
            // user backgrounds the app quickly after annotating.
            if newPhase == .background || newPhase == .inactive {
                controller.flushSave()
                session.pause()
            } else if newPhase == .active, session.didLogOpen {
                session.resume()
            }
        }
    }

    #if DEBUG
    private func runScreenshotDemoCommand() async {
        let demo = ScreenshotDemo.shared
        guard let command = demo.readerCommand, command.documentID == document.id else { return }
        while isPreparing {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        guard demo.consume(command) else { return }
        let signature = ScreenshotDemoDocuments.signatureImage
        let signaturePage = ScreenshotDemoDocuments.leaseSignaturePage
        switch command.action {
        case .summary:
            openAIPanel(.summary)
        case .chat:
            openAIPanel(.chat)
        case .extract:
            openAIPanel(.extract)
        case .translate:
            openAIPanel(.translate)
        case .placeSignature:
            placementTrigger = PlacementTrigger(image: signature, pageIndex: signaturePage)
        case .stampSignature:
            controller.placeSignature(signature, bounds: demo.signatureBounds, rotationDegrees: 0, onPageAt: signaturePage)
            document.isSigned = true
        case .goToPage(let index):
            controller.goToPage(index)
        case .dismiss:
            aiPanel = nil
            placementTrigger = nil
        }
    }
    #endif

    private var posture: FoldPosture {
        foldGeometry.posture(isHalfOpen: FoldState.shared.effectiveHalfOpen)
    }

    private var workspaceSize: CGSize { foldGeometry.frameInWindow.size }

    private var isLargeScreen: Bool {
        foldGeometry.windowBounds.height >= 600 && foldGeometry.windowBounds.width >= 600
    }

    private var canPinSidebar: Bool {
        isLargeScreen && posture != .tabletop && workspaceSize.width >= 800 && !isLocked && !openFailed
    }

    private var showsPinnedSidebar: Bool {
        sidebarPinned && canPinSidebar && !showsAIPanelBesidePage
    }

    private var pageAreaWidth: CGFloat {
        workspaceSize.width
            - (showsPinnedSidebar ? Self.sidebarWidth : 0)
            - (showsAIPanelBesidePage ? aiPanelWidth : 0)
    }

    private static let sidebarWidth: CGFloat = 300
    private static let cornerClearance: CGFloat = 28

    private var usesDefaultLayout: Bool {
        displayMode == .singlePageContinuous && displayDirection == .vertical
    }

    private var isPagedReading: Bool {
        isLargeScreen && posture != .tabletop && usesDefaultLayout && !isLocked && !openFailed
    }

    private var showsSpread: Bool {
        isPagedReading
            && pageAreaWidth >= 700
            && pageAreaWidth > workspaceSize.height * 1.15
    }

    private var effectiveDisplayMode: Binding<PDFDisplayMode> {
        Binding(
            get: {
                guard isPagedReading else { return displayMode }
                return showsSpread ? .twoUp : .singlePage
            },
            set: { displayMode = $0 }
        )
    }

    private var bookPadding: EdgeInsets {
        guard posture == .book, !showsPinnedSidebar, !showsAIPanelBesidePage else { return EdgeInsets() }
        let leading = foldGeometry.localFoldX
        let trailing = foldGeometry.frameInWindow.width - leading
        return EdgeInsets(
            top: 0,
            leading: max(0, leading - trailing),
            bottom: 0,
            trailing: max(0, trailing - leading)
        )
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showsPinnedSidebar {
                    ReaderSidebarView(
                        document: document,
                        currentPageIndex: document.lastPageIndex,
                        onNavigatePage: { index in controller.goToPage(index) },
                        onNavigateDestination: { index, point in controller.go(toPageIndex: index, point: point) },
                        onNavigateAnnotation: { index, bounds in controller.navigate(toAnnotationAtPageIndex: index, bounds: bounds) },
                        onClose: { withAnimation(DesignSystem.Motion.snappy) { sidebarPinned = false } }
                    )
                    .padding(.top, isPagedReading ? max(safeInsets.top, Self.cornerClearance) : 0)
                    .padding(.leading, isPagedReading ? safeInsets.leading : 0)
                    .padding(.bottom, isPagedReading ? safeInsets.bottom : 0)
                    .background(Color(uiColor: .secondarySystemBackground))
                    .frame(width: Self.sidebarWidth + (isPagedReading ? safeInsets.leading : 0))
                    .transition(.move(edge: .leading))
                    Divider()
                }
                pdfSurface
                    .padding(bookPadding)
                    .background(Color(uiColor: readerTheme.viewBackground))
                if let aiPanel, showsAIPanelBesidePage {
                    Divider()
                    IsolatedPanelHost(
                        content: aiPanelView(aiPanel)
                            .environment(\.aiPanelClose) {
                                withAnimation(DesignSystem.Motion.snappy) { self.aiPanel = nil }
                            }
                            .environment(\.modelContext, modelContext)
                            .tint(.brand)
                    )
                    .padding(.top, isPagedReading ? max(safeInsets.top, Self.cornerClearance) : 0)
                    .padding(.trailing, isPagedReading ? safeInsets.trailing : 0)
                    .background(Color(uiColor: .systemBackground))
                    .frame(width: aiPanelWidth + (isPagedReading ? safeInsets.trailing : 0))
                    .transition(.move(edge: .trailing))
                }
            }
            .frame(height: posture == .tabletop ? max(0, foldGeometry.localFoldY - FoldGeometry.gutter) : nil)
            .frame(maxHeight: posture == .tabletop ? nil : .infinity)
            .clipped()
            if posture == .tabletop {
                Color(uiColor: .secondarySystemBackground)
                    .frame(height: FoldGeometry.gutter * 2)
                deck
            }
        }
        .ignoresSafeArea(.container, edges: isPagedReading ? .all : .bottom)
        .background {
            Color.clear
                .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets in
                    withMotion(DesignSystem.Motion.snappy) { safeInsets = insets }
                }
        }
        .ignoresSafeArea(.keyboard)
        .readFoldGeometry($foldGeometry)
        .background(
            InteractivePopBlocker(isBlocked: isPagedReading) { touched in
                if let pdfView = controller.pdfView, let touched, touched.isDescendant(of: pdfView) { return }
                chromeHideTask?.cancel()
            }
                .frame(width: 0, height: 0)
        )
        .animation(DesignSystem.Motion.snappy, value: posture)
        .animation(DesignSystem.Motion.snappy, value: showsPinnedSidebar)
        .animation(DesignSystem.Motion.snappy, value: showsAIPanelBesidePage)
    }

    private var deck: some View {
        ReaderDeck(
            actions: deckActions,
            pageIndex: document.lastPageIndex,
            pageCount: document.pageCount,
            isListening: readAloud.state != .idle,
            onPrevious: { controller.goToPage(max(0, document.lastPageIndex - 1)) },
            onNext: { controller.goToPage(min(document.pageCount - 1, document.lastPageIndex + 1)) },
            onToggleListen: { toggleReadAloud() },
            onZoomOut: { zoom(by: 1 / 1.25) },
            onZoomIn: { zoom(by: 1.25) }
        )
    }

    private var deckActions: [ReaderDeck.Action] {
        var actions: [ReaderDeck.Action] = [
            .init(id: "find", title: "Find", systemImage: "magnifyingglass", tint: .blue) {
                AppAnalytics.readerAction(.findInDocument)
                showingSearch = true
            },
            .init(id: "browse", title: "Pages", systemImage: "square.grid.2x2", tint: .indigo) {
                openBrowse()
            },
            .init(id: "highlight", title: "Highlight", systemImage: "highlighter", tint: .yellow) {
                if controller.highlightSelection() {
                    let color = UserDefaults.standard.string(forKey: AppSettings.highlightColor) ?? "yellow"
                    AppAnalytics.annotation(.highlight, [.option: color])
                } else {
                    showPlacementHint(String(localized: "Select text on the page first."))
                }
            },
            .init(id: "note", title: "Sticky Note", systemImage: "note.text.badge.plus", tint: .orange) {
                noteText = ""
                showingNotePrompt = true
            },
            .init(id: "ink", title: "Ink", systemImage: "scribble.variable", tint: .teal) {
                startInk(source: .reader)
            },
            .init(id: "text", title: "Add Text", systemImage: "character.textbox", tint: .cyan) {
                startAddText()
            },
            .init(id: "sign", title: "Sign", systemImage: "signature", tint: .green) {
                startSigning()
            },
        ]
        if AIEngine.availability().isReady || AIEngine.availability() == .needsCloudConsent {
            actions += [
                .init(id: "summary", title: "Summarize", systemImage: "text.alignleft", tint: .blue) {
                    logAITap(.summarize)
                    aiGated { openAIPanel(.summary) }
                },
                .init(id: "chat", title: "Chat", systemImage: "message", tint: .purple) {
                    logAITap(.chat)
                    aiGated { openAIPanel(.chat) }
                },
                .init(id: "translate", title: "Translate", systemImage: "character.bubble", tint: .green) {
                    logAITap(.translate)
                    aiGated { openAIPanel(.translate) }
                },
                .init(id: "extract", title: "Extract Data", systemImage: "tablecells", tint: .orange) {
                    logAITap(.extract)
                    aiGated { openAIPanel(.extract) }
                },
            ]
        }
        actions.append(
            .init(id: "textView", title: "Text View", systemImage: "text.justify.left", tint: .gray) {
                AppAnalytics.readerAction(.textView)
                showingReflow = true
            }
        )
        return actions
    }

    private func zoom(by factor: CGFloat) {
        guard let pdfView = controller.pdfView else { return }
        let target = pdfView.scaleFactor * factor
        pdfView.autoScales = false
        pdfView.scaleFactor = min(max(target, pdfView.minScaleFactor), pdfView.maxScaleFactor)
    }

    private var isImmersive: Bool {
        isPagedReading && chromeHidden
    }

    private func toggleChrome() {
        guard isPagedReading else { return }
        if chromeHidden {
            showChrome(autoHide: true)
        } else {
            hideChrome()
        }
    }

    private func showChrome(autoHide: Bool) {
        chromeHideTask?.cancel()
        withMotion(DesignSystem.Motion.snappy) { chromeHidden = false }
        if autoHide { scheduleChromeHide() }
    }

    private func hideChrome() {
        chromeHideTask?.cancel()
        guard !chromeHidden else { return }
        withMotion(DesignSystem.Motion.snappy) { chromeHidden = true }
    }

    private func scheduleChromeHide() {
        chromeHideTask?.cancel()
        chromeHideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, isPagedReading else { return }
            hideChrome()
        }
    }

    private func openBrowse() {
        AppAnalytics.readerAction(.browseSidebar)
        if canPinSidebar {
            withAnimation(DesignSystem.Motion.snappy) { sidebarPinned.toggle() }
        } else {
            sidebarSnapshotPageIndex = controller.currentPageIndex ?? 0
            showingSidebar = true
        }
    }

    private func startSigning() {
        // Non-consuming check: the signature allowance is charged when a
        // signature is actually placed, not when the picker is opened.
        if entitlements.canUse(.signing) {
            showingSignatureSheet = true
        } else {
            paywallSource = .reader
            showingPaywall = true
        }
    }

    private func startAddText() {
        // Charged when the text is actually added, not on Cancel.
        if entitlements.canUse(.editing) {
            showingAddText = true
        } else {
            paywallSource = .reader
            showingPaywall = true
        }
    }

    private func openAIPanel(_ panel: ReaderAIPanel) {
        if posture != .tabletop && isLargeScreen && workspaceSize.width >= 800 {
            aiPanelStyle = .besidePage
        } else {
            aiPanelStyle = .sheet
        }
        withAnimation(DesignSystem.Motion.snappy) { aiPanel = panel }
    }

    private var showsAIPanelBesidePage: Bool {
        aiPanel != nil && aiPanelStyle == .besidePage && posture != .tabletop
    }

    private var aiPanelWidth: CGFloat {
        guard aiPanel == .translate else { return 340 }
        if posture == .book {
            return max(300, foldGeometry.frameInWindow.width - foldGeometry.localFoldX - FoldGeometry.gutter)
        }
        return max(300, workspaceSize.width / 2)
    }

    private func aiPanelBinding(for style: ReaderAIPanelStyle) -> Binding<ReaderAIPanel?> {
        Binding(
            get: { aiPanelStyle == style ? aiPanel : nil },
            set: { aiPanel = $0 }
        )
    }

    private var linkedPage: Binding<Int> {
        Binding(
            get: { document.lastPageIndex },
            set: { index in
                guard index != document.lastPageIndex else { return }
                controller.goToPage(index)
            }
        )
    }

    @ViewBuilder
    private func aiPanelView(_ panel: ReaderAIPanel) -> some View {
        switch panel {
        case .summary:
            SummarySheet(document: document)
        case .chat:
            ChatSheet(document: document)
        case .translate:
            TranslateSheet(document: document, linkedPage: aiPanelStyle == .besidePage ? linkedPage : nil)
        case .extract:
            ExtractSheet(document: document)
        }
    }

    private var markupMenu: some View {
        Menu {
            Button {
                if controller.highlightSelection() {
                    let color = UserDefaults.standard.string(forKey: AppSettings.highlightColor) ?? "yellow"
                    AppAnalytics.annotation(.highlight, [.option: color])
                }
            } label: {
                Label("Highlight Selection", systemImage: "highlighter")
            }
            Button {
                noteText = ""
                showingNotePrompt = true
            } label: {
                Label("Sticky Note", systemImage: "note.text.badge.plus")
            }
            Button {
                startInk(source: .reader)
            } label: {
                Label("Ink", systemImage: "scribble.variable")
            }
        } label: {
            Label("Markup", systemImage: "pencil.tip.crop.circle")
        }
    }

    private var editMenu: some View {
        Menu {
            Button {
                startAddText()
            } label: {
                proItem("Add Text", systemImage: "character.textbox")
            }
            Menu {
                Button {
                    // Nothing selected is a no-op; don't charge for it.
                    guard controller.hasTextSelection else {
                        Haptics.warning()
                        return
                    }
                    gated {
                        controller.redactSelection()
                        AppAnalytics.log(.redactionMarked, [.option: "selection"])
                        AppAnalytics.feature(.redact, source: AnalyticsSource.reader.rawValue)
                    }
                } label: {
                    Label("Mark Selected Text", systemImage: "text.badge.minus")
                }
                Button {
                    if controller.isRedactingArea {
                        // Turning the mode off is free.
                        controller.isRedactingArea = false
                    } else {
                        gated {
                            controller.isRedactingArea = true
                            AppAnalytics.log(.redactionMarked, [.option: "area_mode"])
                            AppAnalytics.feature(.redact, source: AnalyticsSource.reader.rawValue)
                        }
                    }
                } label: {
                    Label(controller.isRedactingArea ? "Stop Marking Areas" : "Mark an Area",
                          systemImage: controller.isRedactingArea ? "xmark.rectangle" : "rectangle.dashed")
                }
                Button {
                    // The allowance is charged in the alert's "Mark All"
                    // action once matches are actually marked.
                    if entitlements.canUse(.editing) {
                        findRedactText = ""
                        findRedactResult = nil
                        showingFindRedact = true
                    } else {
                        paywallSource = .reader
                        showingPaywall = true
                    }
                } label: {
                    Label("Find and Mark…", systemImage: "text.magnifyingglass")
                }
                if controller.pendingRedactionCount > 0 {
                    Divider()
                    Button(role: .destructive) {
                        showingApplyRedactions = true
                    } label: {
                        Label("Apply \(controller.pendingRedactionCount) \(controller.pendingRedactionCount == 1 ? "Redaction" : "Redactions")", systemImage: "eye.slash.fill")
                    }
                    Button {
                        AppAnalytics.log(.redactionMarked, [.option: "clear", .marks: controller.pendingRedactionCount])
                        controller.clearRedactionMarks()
                    } label: {
                        Label("Clear Marks", systemImage: "eraser")
                    }
                }
            } label: {
                proItem("Redact", systemImage: "rectangle.fill")
            }
            Button {
                gated {
                    AppAnalytics.toolOpened(.watermark, source: .reader)
                    showingWatermarkSheet = true
                }
            } label: {
                proItem("Add Watermark", systemImage: "drop")
            }
            Divider()
            Button {
                // Charged when the page editor saves, not on Cancel.
                if entitlements.canUse(.editing) {
                    controller.flushSave()
                    showingPageEditor = true
                } else {
                    paywallSource = .reader
                    showingPaywall = true
                }
            } label: {
                proItem("Edit Pages", systemImage: "rectangle.stack")
            }
        } label: {
            Label("Edit", systemImage: "pencil")
        }
    }

    private var aiMenu: some View {
        Menu {
            Button {
                logAITap(.summarize)
                aiGated { openAIPanel(.summary) }
            } label: {
                proItem("Summarize", systemImage: "text.alignleft")
            }
            Button {
                logAITap(.chat)
                aiGated { openAIPanel(.chat) }
            } label: {
                proItem("Chat with PDF", systemImage: "message")
            }
            Button {
                logAITap(.translate)
                aiGated { openAIPanel(.translate) }
            } label: {
                proItem("Translate", systemImage: "character.bubble")
            }
            Button {
                logAITap(.extract)
                aiGated { openAIPanel(.extract) }
            } label: {
                proItem("Extract Data", systemImage: "tablecells")
            }
            Button {
                // Auto-Fill charges its free-tier use on Apply.
                logAITap(.formFill)
                withCloudConsent {
                    if entitlements.canUse(.aiAction) {
                        showingFormFill = true
                    } else {
                        paywallSource = .reader
                        showingPaywall = true
                    }
                }
            } label: {
                proItem("Auto-Fill Form", systemImage: "checklist")
            }
        } label: {
            proLabel("AI", systemImage: "sparkles")
        }
    }

    private var viewMenu: some View {
        Menu {
            Picker("Page Mode", selection: $displayMode) {
                Label("Single Page", systemImage: "rectangle.portrait")
                    .tag(PDFDisplayMode.singlePage)
                Label("Continuous", systemImage: "rectangle.split.1x2")
                    .tag(PDFDisplayMode.singlePageContinuous)
                Label("Two Up", systemImage: "rectangle.split.2x1")
                    .tag(PDFDisplayMode.twoUp)
                Label("Two Up Continuous", systemImage: "rectangle.split.2x2")
                    .tag(PDFDisplayMode.twoUpContinuous)
            }
            Picker("Scroll Direction", selection: $displayDirection) {
                Label("Vertical", systemImage: "arrow.up.and.down")
                    .tag(PDFDisplayDirection.vertical)
                Label("Horizontal", systemImage: "arrow.left.and.right")
                    .tag(PDFDisplayDirection.horizontal)
            }
            Picker("Theme", selection: $themeRaw) {
                ForEach(ReaderTheme.allCases) { theme in
                    Label(theme.title, systemImage: theme.systemImage).tag(theme.rawValue)
                }
            }
        } label: {
            Label("View Options", systemImage: "textformat.size")
        }
    }

    private var moreMenu: some View {
        Menu {
            ShareLink(item: document.shareItem, preview: document.sharePreview) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .simultaneousGesture(TapGesture().onEnded {
                controller.flushSave()
                AppAnalytics.log(.documentShared, [.source: AnalyticsSource.reader.rawValue])
                AppAnalytics.feature(.shareDocument, source: AnalyticsSource.reader.rawValue)
            })
            Button {
                toggleReadAloud()
            } label: {
                Label(
                    readAloud.state == .idle ? "Listen" : "Stop Listening",
                    systemImage: readAloud.state == .idle ? "speaker.wave.2" : "speaker.slash"
                )
            }
            Divider()
            Button {
                AppAnalytics.readerAction(.textView)
                showingReflow = true
            } label: {
                Label("Text View", systemImage: "text.justify.left")
            }
            Divider()
            Button {
                if let url = AnnotationExporter.export(document) {
                    AppAnalytics.readerAction(.exportAnnotations)
                    exportedAnnotations = ExportedFile(url: url)
                }
            } label: {
                Label("Export Annotations", systemImage: "square.and.arrow.up.on.square")
            }
            Button {
                AppAnalytics.readerAction(.documentInfo)
                showingInfo = true
            } label: {
                Label("Document Info", systemImage: "info.circle")
            }
            if horizontalSizeClass == .regular {
                Button {
                    AppAnalytics.feature(.openNewWindow, source: AnalyticsSource.reader.rawValue)
                    openWindow(value: document.id)
                } label: {
                    Label("Open in New Window", systemImage: "macwindow.badge.plus")
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }

    private var undoFloatingButton: some View {
        Button {
            controller.undoLastEdit()
            AppAnalytics.log(.annotationUndone)
            AppAnalytics.feature(.undo, source: AnalyticsSource.reader.rawValue)
        } label: {
            Image(systemName: "arrow.uturn.backward")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
        }
        .compatGlassButtonStyle()
        .clipShape(Circle())
        .accessibilityLabel("Undo last edit")
        .padding(.trailing, DesignSystem.Spacing.m)
        .padding(.top, DesignSystem.Spacing.s)
    }

    private var lockedPlaceholder: some View {
        ContentUnavailableView {
            Label("Password Required", systemImage: "lock.fill")
        } description: {
            Text("This PDF is encrypted.")
        } actions: {
            Button("Enter Password") {
                passwordError = nil
                showingPasswordSheet = true
            }
            .compatGlassButtonStyle(prominent: true)
        }
    }

    private var openFailedPlaceholder: some View {
        ContentUnavailableView {
            Label("Couldn't Open This PDF", systemImage: "icloud.slash")
        } description: {
            Text(DocumentStorage.isUsingICloud
                 ? "The file may still be downloading from iCloud, or it could be damaged."
                 : "The file may be missing or damaged.")
        } actions: {
            Button("Try Again") {
                Task { await prepareDocument() }
            }
            .compatGlassButtonStyle(prominent: true)
        }
    }

    /// Makes sure the file is local, then decides whether the reader has to
    /// ask for a password or show a failure state.
    ///
    /// `PDFDocument.opened(at:)` already applies a password we accepted on a
    /// previous open, so a document the user has unlocked before comes back
    /// unlocked and the prompt never appears again.
    private func prepareDocument() async {
        isPreparing = true
        let url = document.fileURL
        await DocumentStorage.ensureDownloaded(at: url)
        let status = await Task.detached(priority: .userInitiated) { () async -> Bool? in
            // A file that a tool or an import has only just written can take
            // a moment to become readable, so give it a few short retries
            // before declaring failure.
            for attempt in 0..<4 {
                if let pdf = PDFDocument.opened(at: url) {
                    if pdf.isLocked { return true }
                    if pdf.pageCount > 0 { return false }
                }
                if attempt < 3 { try? await Task.sleep(for: .milliseconds(300)) }
            }
            return nil
        }.value
        isPreparing = false
        guard let locked = status else {
            openFailed = true
            AppAnalytics.log(.documentOpenFailed, [.errorType: "unreadable", .encrypted: false])
            return
        }
        openFailed = false
        if locked {
            isLocked = true
            passwordError = nil
            showingPasswordSheet = true
        } else {
            isLocked = false
        }
    }

    /// Validates a typed password and remembers it.
    ///
    /// Earlier builds rewrote the file with `write(to:)` here. PDFKit does not
    /// reliably drop the encryption dictionary on that path, so the document was
    /// still locked when the view reloaded, `checkLockStatus()` fired again, and
    /// the prompt reappeared forever without the PDF ever opening.
    ///
    /// Now the password goes to the Keychain and the file is left exactly as it
    /// is. Stripping the protection permanently is a separate, explicit action:
    /// Tools -> Remove Password.
    private func attemptUnlock(with password: String) {
        guard let pdf = PDFDocument(url: document.fileURL) else {
            passwordError = "Couldn't open document."
            return
        }
        guard pdf.unlock(withPassword: password) else {
            AppAnalytics.log(.readerAction, [.action: AnalyticsFeature.unlockPassword.rawValue, .success: false])
            passwordError = "Incorrect password. Try again."
            return
        }
        DocumentPasswordStore.store(password, for: document.fileURL)
        // A locked file is imported with no page count; fill it in now that
        // the document can be read.
        if document.pageCount != pdf.pageCount, pdf.pageCount > 0 {
            document.pageCount = pdf.pageCount
        }
        AppAnalytics.readerAction(.unlockPassword)
        isLocked = false
        passwordError = nil
        showingPasswordSheet = false
        pdfReloadToken = UUID()
    }

    private func applyRedactions() {
        isApplyingRedactions = true
        Task {
            defer { isApplyingRedactions = false }
            do {
                let result = try await controller.applyRedactions()
                AppAnalytics.log(.redactionApplied, [.marks: result.marksApplied, .pages: result.pagesRedacted])
                AppAnalytics.feature(.redact, source: AnalyticsSource.reader.rawValue, [.option: "apply"])
                // The text layer changed: refresh the searchable text and
                // the Library thumbnail so nothing redacted lingers in search.
                let url = document.fileURL
                let refreshed = await Task.detached(priority: .userInitiated) { () -> (text: String?, pages: Int, size: Int64?, thumbnail: Data?)? in
                    guard let pdf = PDFDocument.opened(at: url) else { return nil }
                    let body = pdf.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64
                    return (body.isEmpty ? nil : body, pdf.pageCount, size, ThumbnailGenerator.persistableThumbnailData(at: url))
                }.value
                if let refreshed {
                    document.ocrText = refreshed.text
                    document.pageCount = refreshed.pages
                    document.fileSize = refreshed.size ?? document.fileSize
                    document.thumbnailData = refreshed.thumbnail
                }
                redactionResultMessage = "Removed content under \(result.marksApplied) \(result.marksApplied == 1 ? "mark" : "marks") on \(result.pagesRedacted) \(result.pagesRedacted == 1 ? "page" : "pages")."
            } catch {
                AppAnalytics.log(.redactionApplied, [.success: false, .errorType: AppAnalytics.errorLabel(error)])
                redactionError = error.localizedDescription
            }
        }
    }

    private var readerTheme: ReaderTheme { ReaderTheme(rawValue: themeRaw) ?? .light }

    private func showPlacementHint(_ message: String) {
        placementHintTask?.cancel()
        placementHint = message
        placementHintTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            placementHint = nil
        }
    }

    private func startInk(source: AnalyticsSource) {
        guard let index = controller.currentPageIndex else { return }
        inkSource = source
        inkPageIndex = index
        showingInkSheet = true
    }

    private var displayModeName: String {
        let mode: String
        switch displayMode {
        case .singlePage: mode = "single"
        case .singlePageContinuous: mode = "continuous"
        case .twoUp: mode = "two_up"
        case .twoUpContinuous: mode = "two_up_continuous"
        @unknown default: mode = "other"
        }
        return displayDirection == .horizontal ? "\(mode)_horizontal" : mode
    }

    private func logOpenIfNeeded() {
        guard !openFailed else { return }
        guard !session.didLogOpen else {
            session.resume()
            return
        }
        session.markOpened()
        session.resume()
        let source = openSource ?? IncomingFileRouter.shared.takeOpenSource() ?? .library
        let size = (try? FileManager.default.attributesOfItem(atPath: document.fileURL.path)[.size]) as? Int64
        AppAnalytics.log(.documentOpened, [
            .source: source.rawValue,
            .pageBucket: AppAnalytics.pageBucket(document.pageCount),
            .sizeBucket: AppAnalytics.sizeBucket(bytes: size),
            .encrypted: isLocked,
            .theme: themeRaw,
        ])
        AppAnalytics.feature(.readDocument, source: source.rawValue)
    }

    private func toggleReadAloud() {
        if readAloud.state == .idle {
            AppAnalytics.readerAction(.readAloud)
            readAloud.onPageChange = { index in
                controller.goToPage(index)
            }
            readAloud.start(document: document, fromPage: controller.currentPageIndex ?? 0)
        } else {
            readAloud.stop()
        }
    }

    private func logAITap(_ action: AnalyticsAIAction) {
        AppAnalytics.log(.aiActionTapped, [.aiAction: action.rawValue, .source: AnalyticsSource.reader.rawValue])
    }

    private func withCloudConsent(_ action: @escaping () -> Void) {
        if AIEngine.availability() == .needsCloudConsent {
            pendingAIAction = action
            showingCloudConsent = true
        } else {
            action()
        }
    }

    private func aiGated(_ action: @escaping () -> Void) {
        withCloudConsent {
            gated(.aiAction, action)
        }
    }

    /// Runs `action` if the user is Pro or has a free-tier use left (which is
    /// consumed), otherwise presents the paywall. Only for actions that take
    /// effect immediately; use `canUse` + `recordUse` for sheets and alerts.
    private func gated(_ feature: ProFeature = .editing, _ action: () -> Void) {
        if entitlements.unlock(feature) {
            action()
        } else {
            paywallSource = .reader
            showingPaywall = true
        }
    }

    /// Pro menu item label. Keeps the real icon for discoverability and only
    /// appends "(Pro)" to the title when the feature is locked.
    @ViewBuilder
    private func proItem(_ title: String, systemImage: String, feature: ProFeature = .editing) -> some View {
        let localizedTitle = String(localized: String.LocalizationValue(title))
        if entitlements.isPro {
            Label(localizedTitle, systemImage: systemImage)
        } else {
            let _ = entitlements.usageVersion
            let label = "\(localizedTitle) \(FreeTier.suffix(for: feature))"
            Label(label, systemImage: systemImage)
        }
    }

    /// Pro toolbar label. Renders the same as the unlocked variant — Pro state
    /// is signaled at the menu/paywall level rather than via a noisy badge.
    private func proLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
    }
}
/// Identifiable payload that triggers the signature placement sheet via
/// `.sheet(item:)`. Carrying the image + page index in one identified
/// value guarantees SwiftUI never builds the sheet body with a nil image.
private struct PlacementTrigger: Identifiable {
    let id = UUID()
    let image: UIImage
    let pageIndex: Int
}

private enum ReaderAIPanel: String, Identifiable {
    case summary
    case chat
    case translate
    case extract

    var id: String { rawValue }
}

private enum ReaderAIPanelStyle {
    case besidePage
    case sheet
}
