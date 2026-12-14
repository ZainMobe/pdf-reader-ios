import SwiftUI
import SwiftData
import PDFKit

/// Translate-PDF surface. Streams chunked translations into a generated PDF,
/// shows a PDFKit preview for review, and saves it as a new `Document` to
/// the library on confirm.
struct TranslateSheet: View {
    let document: Document
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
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
        NavigationStack {
            ZStack {
                backgroundGradient
                VStack(spacing: 0) {
                    if hasStarted {
                        languageBar
                        content
                    } else {
                        languageChooser
                    }
                }
            }
            .navigationTitle("Translate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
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
                Text("The current \(selectedLanguage.displayName) translation will be discarded.")
            }
        }
        .trackScreen(.aiTranslate)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            AIBackendChip()
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Done") {
                if hasUnsavedWork {
                    showingDiscardConfirm = true
                } else {
                    dismiss()
                }
            }
        }
    }

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [Color.accentColor.opacity(0.12), .clear],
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
                            selectedLanguage = language
                        } label: {
                            HStack(spacing: DesignSystem.Spacing.m) {
                                Text(language.flag)
                                Text(language.displayName)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if language == selectedLanguage {
                                    Image(systemName: "checkmark")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.tint)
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
                Label("Translate to \(selectedLanguage.displayName)", systemImage: "character.bubble")
                    .font(.headline)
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
            Text("\(selectedLanguage.flag) \(selectedLanguage.displayName)")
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
            }
        }
        .padding(.horizontal, DesignSystem.Spacing.l)
        .padding(.vertical, DesignSystem.Spacing.s)
    }

    private func startTranslation() {
        Haptics.impact(.light)
        lastLanguageRaw = selectedLanguage.rawValue
        hasStarted = true
        translator.translate(document, to: selectedLanguage)
    }

    private func returnToLanguageChooser() {
        translator.cancel()
        hasStarted = false
    }

    // MARK: - Content area

    @ViewBuilder
    private var content: some View {
        if let savedTitle = savedDocumentTitle {
            savedView(title: savedTitle)
        } else {
            switch translator.state {
            case .idle:
                progressBlock(
                    title: "Preparing translation…",
                    subtitle: nil,
                    progress: nil
                )
            case .extracting:
                progressBlock(
                    title: "Reading the original PDF…",
                    subtitle: "Detecting text regions to translate",
                    progress: nil
                )
            case .translating(let progress, let currentPage, let totalPages):
                progressBlock(
                    title: "Translating to \(selectedLanguage.displayName)",
                    subtitle: "Page \(currentPage) of \(totalPages)",
                    progress: progress
                )
            case .rendering:
                progressBlock(
                    title: "Building translated PDF…",
                    subtitle: "Preserving original layout",
                    progress: nil
                )
            case .ready(let url, let pageCount):
                readyView(url: url, pageCount: pageCount)
            case .failed(let message):
                failureView(message: message)
            }
        }
    }

    // MARK: - States

    private func progressBlock(title: String, subtitle: String?, progress: Double?) -> some View {
        VStack(spacing: DesignSystem.Spacing.l) {
            VStack(spacing: DesignSystem.Spacing.m) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.accentColor.opacity(0.4), Color.accentColor.opacity(0.05)],
                                center: .center,
                                startRadius: 4,
                                endRadius: 48
                            )
                        )
                        .frame(width: 88, height: 88)
                    Image(systemName: "character.bubble")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(.tint)
                        .symbolEffect(.pulse, options: .repeat(.continuous))
                }
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let progress {
                    ProgressView(value: progress)
                        .tint(.accentColor)
                        .frame(maxWidth: 260)
                    Text("\(Int(progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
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
            if translator.untranslatedPageCount > 0 {
                untranslatedNotice(count: translator.untranslatedPageCount)
                    .padding(.horizontal, DesignSystem.Spacing.l)
                    .padding(.top, DesignSystem.Spacing.s)
            }
            TranslatedPreview(url: url)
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

    private func untranslatedNotice(count: Int) -> some View {
        HStack(alignment: .top, spacing: DesignSystem.Spacing.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Group {
                if count == 1 {
                    Text("1 page couldn't be translated and was left in the original language.")
                } else {
                    Text("\(count) pages couldn't be translated and were left in the original language.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(DesignSystem.Spacing.m)
        .compatGlass(.rect(DesignSystem.Radius.medium))
    }

    private var saveBar: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            Button {
                Haptics.selection()
                let resume = translator.untranslatedPageCount > 0
                translator.cancel()
                translator.translate(document, to: selectedLanguage, resume: resume)
            } label: {
                Label(
                    translator.untranslatedPageCount > 0 ? "Retry Untranslated" : "Retry",
                    systemImage: "arrow.clockwise"
                )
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
                translator.translate(document, to: selectedLanguage, resume: true)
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
        savedDocumentTitle = saved.title
    }
}

/// Lightweight PDFKit preview used in the review step. Read-only, non-editable.
private struct TranslatedPreview: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.document = PDFDocument.opened(at: url)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url {
            view.document = PDFDocument.opened(at: url)
        }
    }
}
