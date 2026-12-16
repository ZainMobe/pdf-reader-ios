import SwiftUI
import SwiftData
import PDFKit

/// Translate-PDF surface. Streams chunked translations into a generated PDF,
/// shows a PDFKit preview for review, and saves it as a new `Document` to
/// the library on confirm.
struct TranslateSheet: View {
    let document: Document
    var linkedPage: Binding<Int>? = nil
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var systemDismiss
    @Environment(\.aiPanelClose) private var panelClose

    private func dismiss() {
        if let panelClose { panelClose() } else { systemDismiss() }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var translator = DocumentTranslator()
    /// The language used last time, offered as the default next time.
    @AppStorage("ai.translate.lastLanguage") private var lastLanguageRaw = ""
    @State private var selectedLanguage: TranslationLanguage = .spanish
    @State private var savedDocumentTitle: String?
    /// False until the user has picked a language and pressed Translate.
    /// Nothing is sent anywhere before that.
    @State private var hasStarted = false
    @State private var didRestoreLanguage = false
    @State private var showingDiscardConfirm = false
    @State private var showingChangeLanguageConfirm = false

    /// True while there is work or a result that dismissing would throw away.
    private var hasUnsavedWork: Bool {
        guard savedDocumentTitle == nil else { return false }
        switch translator.state {
        case .translating, .rendering, .ready: return true
        case .idle, .extracting, .failed: return false
        }
    }

    var body: some View {
        AISheetScaffold(title: Text("Translate"), onDone: doneTapped) {
            ZStack {
                backgroundGradient
                VStack(spacing: 0) {
                    if hasStarted {
                        languageBar
                            .transition(DesignSystem.Motion.dropTransition)
                        content
                    } else {
                        languageChooser
                            .transition(.opacity)
                    }
                }
                .motion(DesignSystem.Motion.content, value: phase)
            }
            .onAppear {
                guard !didRestoreLanguage else { return }
                didRestoreLanguage = true
                if let last = TranslationLanguage(rawValue: lastLanguageRaw) {
                    selectedLanguage = last
                }
            }
            .onDisappear {
                if savedDocumentTitle == nil {
                    translator.cancel()
                }
            }
            // A multi-minute translation shouldn't vanish on an accidental
            // swipe; Done asks first while work or an unsaved result exists.
            .interactiveDismissDisabled(hasUnsavedWork)
            .confirmationDialog(
                "Discard this translation?",
                isPresented: $showingDiscardConfirm,
                titleVisibility: .visible
            ) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep Working", role: .cancel) {}
            } message: {
                Text("The translated PDF hasn't been saved to your Library.")
            }
            .confirmationDialog(
                "Choose a different language?",
                isPresented: $showingChangeLanguageConfirm,
                titleVisibility: .visible
            ) {
                Button("Stop and Choose Language", role: .destructive) { returnToLanguageChooser() }
                Button("Keep Working", role: .cancel) {}
            } message: {
                Text("The current \(selectedLanguage.localizedName) translation will be discarded.")
            }
        }
        .trackScreen(.aiTranslate)
    }

    private func doneTapped() {
        if hasUnsavedWork {
            showingDiscardConfirm = true
        } else {
            dismiss()
        }
    }

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [Color.brand.opacity(0.12), .clear],
            startPoint: .top,
            endPoint: .center
        )
        .ignoresSafeArea()
    }

    // MARK: - Language picker

    /// First step: pick the target language, then start. The sheet used to
    /// begin translating into Spanish the moment it opened, so anyone who
    /// wanted another language had to discard a translation first.
    private var languageChooser: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    ForEach(TranslationLanguage.allCases) { language in
                        Button {
                            Haptics.selection()
                            withMotion(DesignSystem.Motion.selection) { selectedLanguage = language }
                        } label: {
                            HStack(spacing: DesignSystem.Spacing.m) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(language.localizedName)
                                        .foregroundStyle(.primary)
                                    if language.nativeName != language.localizedName {
                                        Text(language.nativeName)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if language == selectedLanguage {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.tint)
                                        .transition(DesignSystem.Motion.transition(.scale(scale: 0.5).combined(with: .opacity)))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(language == selectedLanguage ? .isSelected : [])
                    }
                } header: {
                    Text("Translate \u{201C}\(document.title)\u{201D} into")
                } footer: {
                    Text("A translated copy is created for you to review. Your original document is not changed.")
                }
            }
            .scrollContentBackground(.hidden)

            Button {
                startTranslation()
            } label: {
                Label("Translate to \(selectedLanguage.localizedName)", systemImage: "character.bubble")
                    .font(.headline)
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignSystem.Spacing.s)
            }
            .compatGlassButtonStyle(prominent: true)
            .padding(DesignSystem.Spacing.l)
        }
    }

    /// Shown while translating and afterwards: the chosen language and a way
    /// back to the chooser.
    private var languageBar: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Image(systemName: "character.bubble")
                .foregroundStyle(.tint)
            Text("Translating to")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(selectedLanguage.localizedName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Spacer()
            if savedDocumentTitle == nil {
                Button("Change") {
                    if hasUnsavedWork {
                        showingChangeLanguageConfirm = true
                    } else {
                        returnToLanguageChooser()
                    }
                }
                .font(.subheadline)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, DesignSystem.Spacing.l)
        .padding(.vertical, DesignSystem.Spacing.s)
    }

    private func startTranslation() {
        Haptics.impact(.light)
        lastLanguageRaw = selectedLanguage.rawValue
        withMotion(DesignSystem.Motion.content) { hasStarted = true }
        translator.translate(document, to: selectedLanguage)
    }

    private func returnToLanguageChooser() {
        translator.cancel()
        withMotion(DesignSystem.Motion.content) { hasStarted = false }
    }

    private var phase: Int {
        guard hasStarted else { return -1 }
        guard savedDocumentTitle == nil else { return 6 }
        switch translator.state {
        case .idle: return 0
        case .extracting: return 1
        case .translating: return 2
        case .rendering: return 3
        case .ready: return 4
        case .failed: return 5
        }
    }

    private var progressInfo: (title: LocalizedStringKey, subtitle: LocalizedStringKey?, progress: Double?) {
        switch translator.state {
        case .extracting:
            ("Reading the original PDF…", "Detecting text regions to translate", nil)
        case .translating(let progress, let currentPage, let totalPages):
            ("Translating to \(selectedLanguage.localizedName)", "Page \(currentPage) of \(totalPages)", progress)
        case .rendering:
            ("Building translated PDF…", "Preserving original layout", nil)
        case .idle, .ready, .failed:
            ("Preparing translation…", nil, nil)
        }
    }

    // MARK: - Content area

    @ViewBuilder
    private var content: some View {
        if let savedTitle = savedDocumentTitle {
            savedView(title: savedTitle)
                .transition(DesignSystem.Motion.stateTransition)
        } else {
            switch translator.state {
            case .ready(let url, let pageCount):
                readyView(url: url, pageCount: pageCount)
                    .transition(DesignSystem.Motion.stateTransition)
            case .failed(let message):
                failureView(message: message)
                    .transition(DesignSystem.Motion.stateTransition)
            case .idle, .extracting, .translating, .rendering:
                let info = progressInfo
                progressBlock(title: info.title, subtitle: info.subtitle, progress: info.progress)
                    .transition(.opacity)
            }
        }
    }

    // MARK: - States

    private func progressBlock(title: LocalizedStringKey, subtitle: LocalizedStringKey?, progress: Double?) -> some View {
        VStack(spacing: DesignSystem.Spacing.l) {
            VStack(spacing: DesignSystem.Spacing.m) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.brand.opacity(0.4), Color.brand.opacity(0.05)],
                                center: .center,
                                startRadius: 4,
                                endRadius: 48
                            )
                        )
                        .frame(width: 88, height: 88)
                    Image(systemName: "character.bubble")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(.tint)
                        .symbolEffect(.pulse, options: .repeat(.continuous), isActive: !reduceMotion)
                }
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .numericTransition()
                        .transition(.opacity)
                }
                if let progress {
                    ProgressView(value: progress)
                        .tint(.brand)
                        .frame(maxWidth: 260)
                        .transition(.opacity)
                    Text("\(Int(progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .numericTransition()
                        .transition(.opacity)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .transition(.opacity)
                }
            }
            .motion(DesignSystem.Motion.content, value: progress)
            .padding(.top, DesignSystem.Spacing.xl)

            fidelityHint
            Spacer()
        }
        .padding(DesignSystem.Spacing.l)
    }

    /// Subtle reassurance that the layout, images, and tables come along for
    /// the ride — the translator preserves them visually.
    private var fidelityHint: some View {
        HStack(spacing: DesignSystem.Spacing.s) {
            Image(systemName: "rectangle.on.rectangle.angled")
                .font(.subheadline)
                .foregroundStyle(.tint)
            Text("Layout, images, and tables are preserved from the original PDF.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignSystem.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .compatGlass(.rect(DesignSystem.Radius.medium))
    }

    private func readyView(url: URL, pageCount: Int) -> some View {
        VStack(spacing: 0) {
            metadataPill(pageCount: pageCount)
                .padding(.horizontal, DesignSystem.Spacing.l)
                .padding(.top, DesignSystem.Spacing.s)
            TranslatedPreview(url: url, linkedPage: linkedPage)
                .clipShape(RoundedRectangle(cornerRadius: DesignSystem.Radius.medium))
                .padding(.horizontal, DesignSystem.Spacing.l)
                .padding(.top, DesignSystem.Spacing.s)
            saveBar
        }
    }

    private func metadataPill(pageCount: Int) -> some View {
        HStack(spacing: DesignSystem.Spacing.xs) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(.green)
            Text("Translated PDF ready · \(pageCount) page\(pageCount == 1 ? "" : "s")")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, DesignSystem.Spacing.m)
        .padding(.vertical, DesignSystem.Spacing.s)
        .compatGlass(.capsule)
    }

    private var saveBar: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            Button {
                Haptics.selection()
                translator.cancel()
                translator.translate(document, to: selectedLanguage)
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignSystem.Spacing.s)
            }
            .compatGlassButtonStyle()

            Button {
                save()
            } label: {
                Label("Save to Library", systemImage: "square.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignSystem.Spacing.s)
            }
            .compatGlassButtonStyle(prominent: true)
        }
        .padding(DesignSystem.Spacing.l)
    }

    private func failureView(message: String) -> some View {
        VStack(spacing: DesignSystem.Spacing.l) {
            ContentUnavailableView(
                "Translation failed",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
            Button("Try Again") {
                Haptics.impact(.light)
                translator.translate(document, to: selectedLanguage)
            }
            .compatGlassButtonStyle(prominent: true)
            Button("Choose Another Language") {
                returnToLanguageChooser()
            }
            .font(.subheadline)
            Spacer()
        }
    }

    private func savedView(title: String) -> some View {
        VStack(spacing: DesignSystem.Spacing.l) {
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.18))
                    .frame(width: 96, height: 96)
                Image(systemName: "checkmark")
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(.green)
                    .symbolEffect(.bounce, value: title)
            }
            VStack(spacing: DesignSystem.Spacing.xs) {
                Text("Saved to Library")
                    .font(.title2.weight(.bold))
                Text("\u{201C}\(title)\u{201D}")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            Button {
                dismiss()
            } label: {
                Text("Done")
                    .frame(maxWidth: 240)
                    .padding(.vertical, DesignSystem.Spacing.s)
            }
            .compatGlassButtonStyle(prominent: true)
            Spacer()
        }
        .padding(.top, DesignSystem.Spacing.xxl)
        .padding(DesignSystem.Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func save() {
        guard let saved = translator.saveToLibrary(
            sourceDocument: document,
            language: selectedLanguage,
            in: modelContext
        ) else { return }
        Haptics.success()
        withMotion(DesignSystem.Motion.content) { savedDocumentTitle = saved.title }
    }
}

/// Lightweight PDFKit preview used in the review step. Read-only, non-editable.
private struct TranslatedPreview: UIViewRepresentable {
    let url: URL
    var linkedPage: Binding<Int>? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.document = PDFDocument.opened(at: url)
        context.coordinator.observe(view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url {
            view.document = PDFDocument.opened(at: url)
        }
        context.coordinator.linkedPage = linkedPage
        if let linkedPage {
            context.coordinator.show(page: linkedPage.wrappedValue, in: view)
        }
    }

    final class Coordinator {
        var linkedPage: Binding<Int>?
        private var observer: NSObjectProtocol?
        private var isFollowing = false

        func observe(_ view: PDFView) {
            observer = NotificationCenter.default.addObserver(
                forName: .PDFViewPageChanged,
                object: view,
                queue: .main
            ) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self, let view, !self.isFollowing,
                          let page = view.currentPage,
                          let index = view.document?.index(for: page) else { return }
                    self.linkedPage?.wrappedValue = index
                }
            }
        }

        func show(page index: Int, in view: PDFView) {
            guard let document = view.document,
                  index >= 0, index < document.pageCount,
                  let page = document.page(at: index),
                  view.currentPage != page else { return }
            isFollowing = true
            view.go(to: page)
            DispatchQueue.main.async { self.isFollowing = false }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
