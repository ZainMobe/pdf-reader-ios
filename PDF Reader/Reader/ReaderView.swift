import SwiftUI
import PDFKit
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
    @State private var showingSummary = false
    @State private var showingChat = false
    @State private var showingTranslate = false
    @State private var showingExtract = false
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
    @State private var deniedMessage: String?
    @State private var markupToDelete: EditableAnnotation?
    @State private var showingGoToPage = false
    @State private var goToPageText = ""
    @State private var goToPageError: String?
    @State private var exportError: String?
    @State private var forgetPasswordOnClose = false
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

    @Environment(\.openWindow) private var openWindow
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        readerDialogs(for: readerContent)
    }

    private var readerContent: some View {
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
                    displayMode: $displayMode,
                    displayDirection: $displayDirection,
                    controller: controller,
                    isRedactingArea: controller.isRedactingArea,
                    theme: readerTheme,
                    onPencilAction: { startInk(source: .readerPencil) },
                    onAnnotationTapped: { annotation in
                        guard permitted(.annotate) else { return }
                        if ReaderController.isUserEditable(annotation) {
                            editingAnnotation = EditableAnnotation(annotation: annotation)
                        } else {
                            markupToDelete = EditableAnnotation(annotation: annotation)
                        }
                    }
                )
                .id(pdfReloadToken)
                .background(Color(uiColor: readerTheme.viewBackground))
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        // The tab bar belongs to the app's top level, not to a document. Left
        // visible, it sat on top of the bottom of every page (footers, page
        // numbers, signature lines).
        .toolbar(.hidden, for: .tabBar)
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
            if !isLocked && (controller.canUndo || controller.canRedo) {
                historyButtons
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
        .animation(DesignSystem.Motion.snappy, value: controller.canRedo)
        .animation(DesignSystem.Motion.snappy, value: controller.isRedactingArea)
        .alert("Find and Mark for Redaction", isPresented: $showingFindRedact) {
            TextField("Text to redact", text: $findRedactText)
                .textInputAutocapitalization(.never)
            Button("Mark All") {
                let r = controller.redactOccurrences(of: findRedactText)
                if r.marks > 0 { entitlements.recordUse(.editing) }
                AppAnalytics.log(.redactionMarked, [.option: "find", .marks: r.marks, .pages: r.pages])
                findRedactResult = r.marks == 0
                    ? "No matches for \"\(findRedactText)\"."
                    : "Marked \(r.marks) \(r.marks == 1 ? "match" : "matches") on \(r.pages) \(r.pages == 1 ? "page" : "pages"). Review them, then choose Apply Redactions."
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
                _ = controller.goToPage(page)
            }
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // Flush the debounced annotation save first so the shared
                // file includes an edit made a moment ago.
                ShareLink(item: document.shareItem, preview: document.sharePreview) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .simultaneousGesture(TapGesture().onEnded {
                    controller.flushSave()
                    AppAnalytics.log(.documentShared, [.source: AnalyticsSource.reader.rawValue])
                    AppAnalytics.feature(.shareDocument, source: AnalyticsSource.reader.rawValue)
                })
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    AppAnalytics.readerAction(.findInDocument)
                    showingSearch = true
                } label: {
                    Label("Find", systemImage: "magnifyingglass")
                }
                .disabled(!isReadable)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    controller.flushSave()
                    sidebarSnapshotPageIndex = controller.currentPageIndex ?? 0
                    AppAnalytics.readerAction(.browseSidebar)
                    showingSidebar = true
                } label: {
                    Label("Browse", systemImage: "list.bullet.below.rectangle")
                }
                .disabled(!isReadable)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    toggleReadAloud()
                } label: {
                    Label(
                        readAloud.state == .idle ? "Listen" : "Stop",
                        systemImage: readAloud.state == .idle ? "speaker.wave.2" : "speaker.slash"
                    )
                }
                .disabled(!isReadable && readAloud.state == .idle)
            }
            ToolbarItem(placement: .topBarTrailing) {
                markupMenu
                    .disabled(!isReadable)
            }
            ToolbarItem(placement: .topBarTrailing) {
                editMenu
                    .disabled(!isReadable)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    guard permitted(.annotate) else { return }
                    // Non-consuming check: the signature allowance is charged
                    // when a signature is actually placed and saved, not when
                    // the picker is opened and cancelled.
                    if entitlements.canUse(.signing) {
                        controller.flushSave()
                        showingSignatureSheet = true
                    } else {
                        paywallSource = .reader
                        showingPaywall = true
                    }
                } label: {
                    proLabel("Sign", systemImage: "signature")
                }
                .disabled(!isReadable)
            }
            if AIEngine.availability().isReady || AIEngine.availability() == .needsCloudConsent {
                ToolbarItem(placement: .topBarTrailing) {
                    aiMenu
                        .disabled(!isReadable)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                viewMenu
            }
        }
        .cloudAIConsent(isPresented: $showingCloudConsent) {
            pendingAIAction?()
            pendingAIAction = nil
        }
        .sheet(isPresented: $showingSummary) {
            SummarySheet(document: document)
        }
        .sheet(isPresented: $showingChat) {
            ChatSheet(document: document)
        }
        .sheet(isPresented: $showingTranslate) {
            TranslateSheet(document: document)
        }
        .sheet(isPresented: $showingExtract) {
            ExtractSheet(document: document)
        }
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
            PasswordPromptSheet(error: passwordError) { password, remember in
                attemptUnlock(with: password, remember: remember)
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
            ) { normalizedRect, rotation in
                let placed = controller.placeSignature(
                    trigger.image,
                    normalizedRect: normalizedRect,
                    rotationDegrees: rotation,
                    onPageAt: trigger.pageIndex
                )
                guard placed else { return }
                AppAnalytics.log(.signaturePlaced, [.pageBucket: AppAnalytics.pageBucket(document.pageCount)])
                AppAnalytics.feature(.signature, source: AnalyticsSource.reader.rawValue)
                document.isSigned = true
                controller.performAfterNextSave {
                    EntitlementStore.shared.recordUse(.signing)
                }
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
            InkSheet(document: document, pageIndex: inkPageIndex) { image, normalizedRect in
                if controller.stampInk(image, normalizedRect: normalizedRect, onPageAt: inkPageIndex) {
                    AppAnalytics.annotation(.ink, source: inkSource)
                }
            }
        }
        .sheet(isPresented: $showingSidebar) {
            ReaderSidebarView(
                document: document,
                currentPageIndex: sidebarSnapshotPageIndex,
                onNavigatePage: { index in _ = controller.goToPage(index) },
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
            if !openFailed && !isLocked {
                markOpened()
            }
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
            controller.flushSaveOnLeave()
            controller.disconnect()
            if forgetPasswordOnClose {
                forgetSessionPassword()
            }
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

    private func readerDialogs(for content: some View) -> some View {
        content
            .alert("Not Allowed", isPresented: Binding(
                get: { deniedMessage != nil }, set: { if !$0 { deniedMessage = nil } }
            )) {
                Button("OK") { deniedMessage = nil }
            } message: {
                Text(deniedMessage ?? "")
            }
            .confirmationDialog(
                markupToDelete.map { ReaderController.markupTitle(for: $0.annotation) } ?? "",
                isPresented: Binding(
                    get: { markupToDelete != nil }, set: { if !$0 { markupToDelete = nil } }
                ),
                titleVisibility: .visible,
                presenting: markupToDelete
            ) { item in
                Button("Delete", role: .destructive) {
                    controller.removeAnnotation(item.annotation)
                    AppAnalytics.log(.readerAction, [.action: "delete_markup", .option: item.annotation.type ?? ""])
                    markupToDelete = nil
                }
                Button("Cancel", role: .cancel) { markupToDelete = nil }
            }
            .alert("Go to Page", isPresented: $showingGoToPage) {
                TextField("Page number", text: $goToPageText)
                    .keyboardType(.numberPad)
                Button("Go") { goToTypedPage() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Enter a page number from 1 to \(controller.pageCount).")
            }
            .alert("Can't Go to That Page", isPresented: Binding(
                get: { goToPageError != nil }, set: { if !$0 { goToPageError = nil } }
            )) {
                Button("OK") { goToPageError = nil }
            } message: {
                Text(goToPageError ?? "")
            }
            .alert("Couldn't Export Annotations", isPresented: Binding(
                get: { exportError != nil }, set: { if !$0 { exportError = nil } }
            )) {
                Button("OK") { exportError = nil }
            } message: {
                Text(exportError ?? "")
            }
            .alert("Nothing to Read", isPresented: Binding(
                get: { readAloud.unavailableMessage != nil }, set: { if !$0 { readAloud.unavailableMessage = nil } }
            )) {
                Button("OK") { readAloud.unavailableMessage = nil }
            } message: {
                Text(readAloud.unavailableMessage ?? "")
            }
    }

    private var isReadable: Bool {
        !isPreparing && !openFailed && !isLocked
    }

    private func permitted(_ action: PDFProtection.Action) -> Bool {
        do {
            try controller.protection.require(action)
            return true
        } catch {
            Haptics.warning()
            deniedMessage = error.localizedDescription
            return false
        }
    }

    private func markUp(_ subtype: PDFAnnotationSubtype) {
        guard permitted(.annotate) else { return }
        guard controller.markUpSelection(subtype) else { return }
        let option: String
        if subtype == .underline {
            option = "underline"
        } else if subtype == .strikeOut {
            option = "strikethrough"
        } else {
            option = UserDefaults.standard.string(forKey: AppSettings.highlightColor) ?? "yellow"
        }
        AppAnalytics.annotation(.highlight, [.option: option])
    }

    private func markOpened() {
        document.lastOpenedAt = Date()
        document.isUnread = false
    }

    private func goToTypedPage() {
        let count = controller.pageCount
        let typed = goToPageText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let number = Int(typed),
            number >= 1,
            number <= count,
            controller.goToPage(number - 1)
        else {
            Haptics.warning()
            goToPageError = String(localized: "Enter a page number from 1 to \(count).")
            return
        }
        AppAnalytics.log(.readerAction, [.action: "go_to_page"])
    }

    private func forgetSessionPassword() {
        let url = document.fileURL
        let secret = DocumentPasswordStore.ownerSecret(for: url)
        DocumentPasswordStore.remove(for: url)
        if let secret {
            DocumentPasswordStore.storeOwnerSecret(secret, for: url)
        }
        forgetPasswordOnClose = false
    }

    private var markupMenu: some View {
        Menu {
            Button {
                markUp(.highlight)
            } label: {
                Label("Highlight Selection", systemImage: "highlighter")
            }
            Button {
                markUp(.underline)
            } label: {
                Label("Underline Selection", systemImage: "underline")
            }
            Button {
                markUp(.strikeOut)
            } label: {
                Label("Strike Through Selection", systemImage: "strikethrough")
            }
            Button {
                guard permitted(.annotate) else { return }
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
                guard permitted(.annotate) else { return }
                // Charged when the text is actually added, not on Cancel.
                if entitlements.canUse(.editing) {
                    showingAddText = true
                } else {
                    paywallSource = .reader
                    showingPaywall = true
                }
            } label: {
                proItem("Add Text", systemImage: "character.textbox")
            }
            Menu {
                Button {
                    guard permitted(.modifyContent) else { return }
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
                    } else if permitted(.modifyContent) {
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
                    guard permitted(.modifyContent) else { return }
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
                        guard permitted(.modifyContent) else { return }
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
                if entitlements.canUse(.tool) {
                    controller.flushSave()
                    AppAnalytics.toolOpened(.watermark, source: .reader)
                    showingWatermarkSheet = true
                } else {
                    paywallSource = .reader
                    showingPaywall = true
                }
            } label: {
                proItem("Add Watermark", systemImage: "drop", feature: .tool)
            }
            Divider()
            Button {
                guard permitted(.assemblePages) else { return }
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
                aiGated { showingSummary = true }
            } label: {
                proItem("Summarize", systemImage: "text.alignleft", feature: .aiAction)
            }
            Button {
                logAITap(.chat)
                aiGated { showingChat = true }
            } label: {
                proItem("Chat with PDF", systemImage: "message", feature: .aiAction)
            }
            Button {
                logAITap(.translate)
                aiGated { showingTranslate = true }
            } label: {
                proItem("Translate", systemImage: "character.bubble", feature: .aiAction)
            }
            Button {
                logAITap(.extract)
                aiGated { showingExtract = true }
            } label: {
                proItem("Extract Data", systemImage: "tablecells", feature: .aiAction)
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
                proItem("Auto-Fill Form", systemImage: "checklist", feature: .aiAction)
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
            Button {
                goToPageText = ""
                showingGoToPage = true
            } label: {
                Label("Go to Page…", systemImage: "arrow.right.doc.on.clipboard")
            }
            .disabled(!isReadable)
            Button {
                AppAnalytics.readerAction(.textView)
                showingReflow = true
            } label: {
                Label("Text View", systemImage: "text.justify.left")
            }
            .disabled(!isReadable)
            Divider()
            Button {
                controller.flushSave()
                do {
                    let url = try AnnotationExporter.export(document)
                    AppAnalytics.readerAction(.exportAnnotations)
                    exportedAnnotations = ExportedFile(url: url)
                } catch {
                    exportError = error.localizedDescription
                }
            } label: {
                Label("Export Annotations", systemImage: "square.and.arrow.up.on.square")
            }
            .disabled(!isReadable)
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
            Label("View Options", systemImage: "rectangle.grid.1x2")
        }
    }

    private var historyButtons: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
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
            .disabled(!controller.canUndo)
            .accessibilityLabel("Undo last edit")
            if controller.canRedo {
                Button {
                    controller.redoLastEdit()
                    AppAnalytics.log(.readerAction, [.action: "redo"])
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .compatGlassButtonStyle()
                .clipShape(Circle())
                .accessibilityLabel("Redo edit")
            }
        }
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
    private func attemptUnlock(with password: String, remember: Bool) {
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
        forgetPasswordOnClose = !remember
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
        markOpened()
        refreshAfterUnlock()
    }

    private func refreshAfterUnlock() {
        let url = document.fileURL
        ThumbnailCache.shared.invalidate(document.id)
        Task {
            let thumbnail = await Task.detached(priority: .utility) { () -> Data? in
                if let pdf = PDFDocument.opened(at: url), !pdf.isLocked, pdf.isEncrypted {
                    let text = pdf.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !text.isEmpty { LockedTextStore.store(text, for: url) }
                }
                return ThumbnailGenerator.persistableThumbnailData(at: url)
            }.value
            if let thumbnail { document.thumbnailData = thumbnail }
        }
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
                let refreshed = await Task.detached(priority: .userInitiated) { () -> (text: String?, pages: Int, size: Int64?, thumbnail: Data?, encrypted: Bool)? in
                    guard let pdf = PDFDocument.opened(at: url) else { return nil }
                    let body = pdf.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64
                    return (body.isEmpty ? nil : body, pdf.pageCount, size, ThumbnailGenerator.persistableThumbnailData(at: url), pdf.isEncrypted)
                }.value
                if let refreshed {
                    if refreshed.encrypted {
                        if let text = refreshed.text {
                            LockedTextStore.store(text, for: url)
                        } else {
                            LockedTextStore.remove(for: url)
                        }
                        document.ocrText = nil
                    } else {
                        document.ocrText = refreshed.text
                    }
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
        guard isReadable, permitted(.annotate), let index = controller.currentPageIndex else { return }
        controller.flushSave()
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
                _ = controller.goToPage(index)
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
            if entitlements.canUse(.aiAction) {
                action()
            } else {
                paywallSource = .reader
                showingPaywall = true
            }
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
        if entitlements.isPro {
            Label(title, systemImage: systemImage)
        } else {
            let _ = entitlements.usageVersion
            Label("\(title) \(FreeTier.suffix(for: feature))", systemImage: systemImage)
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

