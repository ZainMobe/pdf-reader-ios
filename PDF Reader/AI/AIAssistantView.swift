import SwiftUI
import SwiftData

/// AI — On-device Foundation Models hub.
///
/// Two entry vectors:
///   1. Pick an action (Summarize, Chat, etc.) → pick a PDF → AI sheet opens.
///   2. Pick a recent PDF → pick an action → AI sheet opens.
///
/// Free users see the same hub with lock badges on each action; taps surface
/// the paywall. When Apple Intelligence is unavailable on the device, falls
/// back to a `ContentUnavailableView` describing why.
struct AIAssistantView: View {
    private let entitlements = EntitlementStore.shared

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @AppStorage(AppSettings.cloudAIConsent) private var cloudConsent = false
    @AppStorage(AppSettings.aiProcessingMode) private var processingModeRaw = AIProcessingMode.automatic.rawValue

    @Query(sort: \Document.addedAt, order: .reverse) private var documents: [Document]

    @State private var showingPaywall = false
    @State private var showingAskLibrary = false

    // Sequential-sheet plumbing. SwiftUI can't present a second sheet while
    // the first is still dismissing, so each picker captures into an
    // intermediate `PendingLaunch?` and the `onDismiss` handler hands it
    // off to `pendingLaunch` (a `.sheet(item:)`) for the actual AI sheet.
    @State private var pickingDocForAction: AIAction?
    @State private var pickingActionForDoc: Document?
    @State private var pendingLaunch: PendingLaunch?
    @State private var capturedFromDocPicker: PendingLaunch?
    @State private var capturedFromActionPicker: PendingLaunch?

    var body: some View {
        NavigationStack {
            content
                .motion(DesignSystem.Motion.content, value: cloudConsent)
                .motion(DesignSystem.Motion.content, value: processingModeRaw)
                .navigationTitle("AI")
                .navigationBarTitleDisplayMode(.large)
                .sheet(isPresented: $showingPaywall) {
                    PaywallView(source: .aiTab)
                }
                .fullScreenCover(isPresented: $showingAskLibrary) {
                    LibrarySearchView()
                }
                .sheet(
                    item: $pickingDocForAction,
                    onDismiss: launchFromDocPickerIfNeeded
                ) { action in
                    DocumentPickerSheet(
                        action: action,
                        documents: recents
                    ) { doc in
                        capturedFromDocPicker = PendingLaunch(action: action, document: doc)
                    }
                }
                .sheet(
                    item: $pickingActionForDoc,
                    onDismiss: launchFromActionPickerIfNeeded
                ) { doc in
                    ActionPickerSheet(document: doc) { action in
                        capturedFromActionPicker = PendingLaunch(action: action, document: doc)
                    }
                }
                .sheet(item: $pendingLaunch) { launch in
                    aiSheet(for: launch)
                }
        }
        .trackScreen(.aiAssistant)
    }

    /// Documents sorted by most-recently-opened (falling back to addedAt for
    /// PDFs the user has never opened).
    private var recents: [Document] {
        documents.sorted { lhs, rhs in
            (lhs.lastOpenedAt ?? lhs.addedAt) > (rhs.lastOpenedAt ?? rhs.addedAt)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch AIEngine.availability() {
        case .ready:
            hub
                .transition(.opacity)
        case .needsCloudConsent:
            CloudAIConsentView(onAllow: {})
                .transition(.opacity)
        case .onDeviceUnavailable(.deviceNotEligible), .onDeviceUnavailable(.osTooOld), .unavailable:
            unavailable(
                "AI features need Apple Intelligence, which isn't supported on this device.",
                systemImage: "sparkles.slash"
            )
        case .onDeviceUnavailable(.appleIntelligenceNotEnabled):
            unavailable(
                "Turn on Apple Intelligence in Settings to use AI features.",
                systemImage: "sparkles.slash"
            )
        case .onDeviceUnavailable(.modelNotReady):
            unavailable(
                "The on-device model is downloading. Try again in a few minutes.",
                systemImage: "arrow.down.circle"
            )
        case .onDeviceUnavailable:
            unavailable(
                "AI features are currently unavailable.",
                systemImage: "sparkles.slash"
            )
        }
    }

    // MARK: - Hub

    private var hub: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
                VStack(spacing: DesignSystem.Spacing.m) {
                    askLibraryCard
                    hero
                }
                actionsGrid
                if !recents.isEmpty {
                    recentSection
                        .transition(DesignSystem.Motion.itemTransition)
                }
                if !entitlements.isPro {
                    upsellCTA
                        .transition(DesignSystem.Motion.riseTransition)
                }
            }
            .padding(DesignSystem.Spacing.l)
            .motion(DesignSystem.Motion.layout, value: entitlements.isPro)
            .motion(DesignSystem.Motion.layout, value: recents.isEmpty)
        }
        .background(backgroundGradient.ignoresSafeArea())
    }

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [Color.brand.opacity(0.14), .clear],
            startPoint: .top,
            endPoint: .center
        )
    }

    private var hero: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            IconTile(
                systemImage: AIEngine.availability().backend == .cloud ? "cloud.fill" : "lock.shield.fill",
                tint: AIEngine.availability().backend == .cloud ? .brand : .green,
                size: 36
            )
            .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(AIEngine.availability().backend == .cloud ? "Cloud AI" : "On-device, private")
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.opacity)
                Text(AIEngine.statusLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .padding(DesignSystem.Spacing.m)
        .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.7), in: RoundedRectangle(cornerRadius: DesignSystem.Radius.medium, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var askLibraryCard: some View {
        Button {
            AppAnalytics.log(.aiActionTapped, [.aiAction: AnalyticsAIAction.askLibrary.rawValue, .source: AnalyticsSource.aiTab.rawValue])
            if entitlements.unlock(.aiAction) {
                showingAskLibrary = true
            } else {
                showingPaywall = true
            }
        } label: {
            HeroActionCard(
                title: entitlements.isPro ? "Ask your Library" : "Ask your Library (Pro)",
                subtitle: "Search across every PDF and get an answer with citations.",
                systemImage: "sparkle.magnifyingglass"
            )
        }
        .buttonStyle(.pressable)
    }

    private var actionsGrid: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
            SectionHeader("What would you like to do?")
            let _ = entitlements.usageVersion
            let locked = !entitlements.isPro && FreeTier.remaining(.aiAction) == 0
            if horizontalSizeClass == .regular {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: DesignSystem.Spacing.m) {
                        ForEach(AIAction.allCases) { action in
                            actionTile(action, locked: locked, isWide: false)
                                .containerRelativeFrame(.horizontal, count: 9, span: 2, spacing: DesignSystem.Spacing.m)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollClipDisabled()
            } else {
                BalancedGrid(items: AIAction.allCases) { action, isWide in
                    actionTile(action, locked: locked, isWide: isWide)
                }
            }
        }
    }

    private func actionTile(_ action: AIAction, locked: Bool, isWide: Bool) -> some View {
        Button {
            tap(action: action)
        } label: {
            FeatureTile(
                title: LocalizedStringKey(action.title),
                subtitle: LocalizedStringKey(action.subtitle),
                systemImage: action.icon,
                tint: action.tint,
                badge: locked ? .locked : nil,
                isWide: isWide
            )
        }
        .buttonStyle(.pressable)
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
            SectionHeader("Start from a PDF")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: DesignSystem.Spacing.m) {
                    ForEach(Array(recents.prefix(12))) { doc in
                        Button {
                            tap(document: doc)
                        } label: {
                            RecentDocumentTile(document: doc)
                        }
                        .buttonStyle(.pressable)
                        .transition(DesignSystem.Motion.itemTransition)
                    }
                }
            }
            .scrollClipDisabled()
        }
    }

    private var upsellCTA: some View {
        VStack(spacing: DesignSystem.Spacing.s) {
            Button {
                Haptics.impact(.medium)
                showingPaywall = true
            } label: {
                Label("Unlock AI Features", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignSystem.Spacing.s)
            }
            .compatGlassButtonStyle(prominent: true)
            Text("7-day free trial · Cancel anytime")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func unavailable(_ message: String, systemImage: String) -> some View {
        ContentUnavailableView(
            "AI Unavailable",
            systemImage: systemImage,
            description: Text(message)
        )
        .transition(DesignSystem.Motion.stateTransition)
    }

    // MARK: - Routing

    /// Pickers are free to open and cancel; the free-tier use is charged in
    /// `launch(_:)` once a document and an action have both been chosen.
    private func tap(action: AIAction) {
        Haptics.impact(.light)
        AppAnalytics.log(.aiActionTapped, [.aiAction: action.analyticsAction.rawValue, .source: "ai_tab_action"])
        guard entitlements.canUse(.aiAction) else {
            showingPaywall = true
            return
        }
        pickingDocForAction = action
    }

    private func tap(document: Document) {
        Haptics.impact(.light)
        guard entitlements.canUse(.aiAction) else {
            showingPaywall = true
            return
        }
        pickingActionForDoc = document
    }

    private func launchFromDocPickerIfNeeded() {
        if let captured = capturedFromDocPicker {
            capturedFromDocPicker = nil
            launch(captured)
        }
    }

    private func launchFromActionPickerIfNeeded() {
        if let captured = capturedFromActionPicker {
            capturedFromActionPicker = nil
            AppAnalytics.log(.aiActionTapped, [.aiAction: captured.action.analyticsAction.rawValue, .source: "ai_tab_recent"])
            launch(captured)
        }
    }

    private func launch(_ launch: PendingLaunch) {
        // Auto-Fill charges on Apply (see FormFillSheet); the others start
        // generating as soon as their sheet opens.
        if launch.action != .autoFill {
            guard entitlements.unlock(.aiAction) else {
                showingPaywall = true
                return
            }
        }
        pendingLaunch = launch
    }

    @ViewBuilder
    private func aiSheet(for launch: PendingLaunch) -> some View {
        switch launch.action {
        case .summarize:
            SummarySheet(document: launch.document)
        case .chat:
            ChatSheet(document: launch.document)
        case .translate:
            TranslateSheet(document: launch.document)
        case .extract:
            ExtractSheet(document: launch.document)
        case .autoFill:
            FormFillSheet(document: launch.document) {}
        }
    }
}

// MARK: - Action model

enum AIAction: String, Identifiable, CaseIterable {
    case summarize, chat, translate, extract, autoFill

    var id: String { rawValue }

    var analyticsAction: AnalyticsAIAction {
        switch self {
        case .summarize: .summarize
        case .chat: .chat
        case .translate: .translate
        case .extract: .extract
        case .autoFill: .formFill
        }
    }

    var title: String {
        switch self {
        case .summarize: "Summarize"
        case .chat: "Chat"
        case .translate: "Translate"
        case .extract: "Extract Data"
        case .autoFill: "Auto-Fill"
        }
    }

    var subtitle: String {
        switch self {
        case .summarize: "TL;DR in seconds"
        case .chat: "Ask anything about it"
        case .translate: "15 languages"
        case .extract: "Dates, amounts, names"
        case .autoFill: "Smart form completion"
        }
    }

    var icon: String {
        switch self {
        case .summarize: "text.alignleft"
        case .chat: "bubble.left.and.bubble.right.fill"
        case .translate: "character.bubble"
        case .extract: "tablecells"
        case .autoFill: "checklist"
        }
    }

    var tint: Color {
        switch self {
        case .summarize: .blue
        case .chat: .purple
        case .translate: .green
        case .extract: .orange
        case .autoFill: .pink
        }
    }
}

private struct PendingLaunch: Identifiable {
    let id = UUID()
    let action: AIAction
    let document: Document
}

// MARK: - Action card

private struct RecentDocumentTile: View {
    let document: Document

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            DocumentThumbnailView(
                documentID: document.id,
                documentURL: document.fileURL,
                thumbnailData: document.thumbnailData,
                placeholderIconSize: 24
            )
            .frame(width: 96, height: 124)
            .clipShape(RoundedRectangle(cornerRadius: DesignSystem.Radius.small))
            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            Text(document.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: 96, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Document picker sheet

private struct DocumentPickerSheet: View {
    let action: AIAction
    let documents: [Document]
    let onPick: (Document) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filtered: [Document] {
        guard !searchText.isEmpty else { return documents }
        let q = searchText.lowercased()
        return documents.filter { $0.title.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if documents.isEmpty {
                    ContentUnavailableView(
                        "No PDFs Yet",
                        systemImage: "doc",
                        description: Text("Add a PDF from the Library tab to get started.")
                    )
                } else if filtered.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                        .transition(DesignSystem.Motion.stateTransition)
                } else {
                    List {
                        ForEach(filtered) { doc in
                            Button {
                                Haptics.selection()
                                onPick(doc)
                                dismiss()
                            } label: {
                                DocumentPickerRow(document: doc, actionTint: action.tint)
                            }
                            .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.plain)
                    .transition(.opacity)
                }
            }
            .motion(DesignSystem.Motion.layout, value: searchText)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search documents"
            )
            .searchReturnKeyDismissesKeyboard()
            .aiNavigationTitle(Text(LocalizedStringKey(action.title)), subtitle: Text("Pick a PDF"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .trackScreen(.aiDocumentPicker)
    }
}

private struct DocumentPickerRow: View {
    let document: Document
    let actionTint: Color

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            DocumentThumbnailView(
                documentID: document.id,
                documentURL: document.fileURL,
                thumbnailData: document.thumbnailData,
                placeholderIconSize: 20
            )
            .frame(width: 44, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text("\(document.pageCount) page\(document.pageCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(actionTint.opacity(0.7))
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

// MARK: - Action picker sheet (entered by tapping a recent doc)

private struct ActionPickerSheet: View {
    let document: Document
    let onPick: (AIAction) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                    documentHeader
                    BalancedGrid(items: AIAction.allCases) { action, isWide in
                        Button {
                            Haptics.impact(.light)
                            onPick(action)
                            dismiss()
                        } label: {
                            FeatureTile(
                                title: LocalizedStringKey(action.title),
                                subtitle: LocalizedStringKey(action.subtitle),
                                systemImage: action.icon,
                                tint: action.tint,
                                isWide: isWide
                            )
                        }
                        .buttonStyle(.pressable)
                    }
                }
                .padding(DesignSystem.Spacing.l)
            }
            .navigationTitle("Choose AI Action")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .trackScreen(.aiActionPicker)
    }

    private var documentHeader: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            DocumentThumbnailView(
                documentID: document.id,
                documentURL: document.fileURL,
                thumbnailData: document.thumbnailData,
                placeholderIconSize: 22
            )
            .frame(width: 56, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: DesignSystem.Radius.small))
            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                    .font(.headline)
                    .lineLimit(2)
                Text("\(document.pageCount) page\(document.pageCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(DesignSystem.Spacing.m)
        .compatGlass(.rect(DesignSystem.Radius.medium))
    }
}

#Preview {
    AIAssistantView()
}
