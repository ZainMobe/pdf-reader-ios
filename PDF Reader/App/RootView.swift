import SwiftUI
import SwiftData
import StoreKit
import UniformTypeIdentifiers
import VisionKit
import UIKit

/// Composition root for PDF AI.
///
/// Five tabs (Library, AI, Add, Tools, Settings). The center Add tab
/// shows a full destination with the three creation actions —
/// Scan / Import / New Blank — so they're one tap away from anywhere
/// in the app. Adaptive: tab bar on iPhone, sidebar on iPad/Mac via
/// `sidebarAdaptable`.
struct RootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.requestReview) private var requestReview

    @AppStorage("hasSeenOnboarding") private var hasSeenOnboarding: Bool = false

    @State private var selection: Destination = .library
    @State private var showingImporter = false
    @State private var showingScanner = false
    @State private var showingNewBlank = false
    @State private var importError: String?
    @State private var isProcessingScan = false
    @State private var showingAskLibrary = false
    @State private var askLibraryQuery = ""
    @State private var showingPaywall = false
    @State private var paywallSource: AnalyticsSource = .unknown
    /// Action that arrived while onboarding is covering the screen; replayed
    /// once onboarding finishes so a cold-launch Quick Action isn't dropped.
    @State private var actionAfterOnboarding: IncomingFileRouter.AppAction?

    private let incomingRouter = IncomingFileRouter.shared

    var body: some View {
        TabView(selection: $selection) {
            Tab("Library", systemImage: "books.vertical", value: Destination.library) {
                LibraryHomeView()
            }
            Tab("AI", systemImage: "sparkles", value: Destination.ai) {
                AIAssistantView()
            }
            Tab("Add", systemImage: "plus.circle.fill", value: Destination.add) {
                AddHomeView(
                    onScan: {
                        Haptics.impact(.light)
                        showingScanner = true
                    },
                    onImport: {
                        Haptics.impact(.light)
                        incomingRouter.requestImport(into: nil)
                    },
                    onNewBlank: {
                        Haptics.impact(.light)
                        AppAnalytics.toolOpened(.newBlank, source: .addTab)
                        showingNewBlank = true
                    }
                )
            }
            Tab("Tools", systemImage: "wrench.and.screwdriver", value: Destination.tools) {
                ToolsHomeView()
            }
            Tab("Settings", systemImage: "gearshape", value: Destination.settings) {
                SettingsHomeView()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        #if DEBUG
        .task { await ScreenshotDemo.shared.start() }
        .onChange(of: ScreenshotDemo.shared.tabToken) { _, _ in
            switch ScreenshotDemo.shared.tab {
            case .library: selection = .library
            case .ai: selection = .ai
            case .add: selection = .add
            case .tools: selection = .tools
            case .settings: selection = .settings
            }
        }
        .onChange(of: ScreenshotDemo.shared.askDismissToken) { _, _ in
            showingAskLibrary = false
        }
        #endif
        .onChange(of: selection) { _, tab in
            AppAnalytics.log(.tabSelected, [.tab: tab.analyticsName])
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.pdf, .image],
            allowsMultipleSelection: true,
            onCompletion: handleImport
        )
        .onChange(of: incomingRouter.importRequestToken) { _, _ in
            showingImporter = true
        }
        // Switch to the Library when an incoming file asks to be shown.
        .onChange(of: incomingRouter.libraryRequestToken) { _, _ in
            selection = .library
        }
        // Quick Actions, Shortcuts, widgets and pdfeditor:// links.
        .onChange(of: incomingRouter.pendingAction) { _, action in
            guard let action else { return }
            incomingRouter.pendingAction = nil
            perform(action)
        }
        .onAppear {
            if let action = incomingRouter.pendingAction {
                incomingRouter.pendingAction = nil
                perform(action)
            }
        }
        .fullScreenCover(isPresented: $showingAskLibrary) {
            LibrarySearchView(initialQuery: askLibraryQuery)
        }
        .sheet(isPresented: $showingPaywall) {
            PaywallView(source: paywallSource)
        }
        .overlay(alignment: .top) {
            if let banner = incomingRouter.banner {
                IncomingFileBanner(banner: banner)
                    .padding(.horizontal, DesignSystem.Spacing.l)
                    .padding(.top, DesignSystem.Spacing.s)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .fullScreenCover(isPresented: $showingScanner) {
            ScannerLauncher(onCompletion: handleScan)
        }
        .sheet(isPresented: $showingNewBlank) {
            NewBlankPDFView()
        }
        .overlay(alignment: .bottom) {
            if isProcessingScan || incomingRouter.inFlightCount > 0 {
                HStack(spacing: DesignSystem.Spacing.s) {
                    ProgressView()
                    Text(isProcessingScan ? "Running OCR…" : "Adding to Library…")
                        .font(.footnote)
                }
                .padding(.horizontal, DesignSystem.Spacing.l)
                .padding(.vertical, DesignSystem.Spacing.m)
                .compatGlass(.capsule)
            }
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
        .fullScreenCover(isPresented: Binding(
            get: { !hasSeenOnboarding },
            set: { if $0 == false { hasSeenOnboarding = true } }
        )) {
            OnboardingView {
                hasSeenOnboarding = true
            }
        }
        .onChange(of: hasSeenOnboarding) { _, seen in
            if seen {
                // The ad consent message waits for onboarding; ask now that
                // it's out of the way (no scene activation happens in between).
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    await AdsManager.shared.sceneDidBecomeActive(hasSeenOnboarding: true)
                }
            }
            guard seen, let action = actionAfterOnboarding else { return }
            actionAfterOnboarding = nil
            // Let the onboarding cover finish dismissing before presenting.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                perform(action)
            }
        }
    }

    // MARK: - Action handlers

    private func perform(_ action: IncomingFileRouter.AppAction) {
        // SwiftUI can't present a second full-screen cover while onboarding
        // is up; hold the action until onboarding completes.
        guard hasSeenOnboarding else {
            actionAfterOnboarding = action
            return
        }
        // Dismiss anything modal first so the requested surface is visible.
        showingImporter = false
        showingNewBlank = false
        switch action {
        case .scan:
            guard VNDocumentCameraViewController.isSupported else { importError = "Scanning isn't supported on this device."; return }
            selection = .add
            showingScanner = true
        case .importFiles:
            selection = .add
            incomingRouter.requestImport(into: nil)
        case .newBlank:
            selection = .add
            showingNewBlank = true
        case .askLibrary(let query):
            selection = .ai
            askLibraryQuery = query
            // Same metering as the in-app entry points: free users get their
            // daily allowance, and see the paywall (not nothing) when it's gone.
            if EntitlementStore.shared.unlock(.aiAction) {
                showingAskLibrary = true
            } else {
                paywallSource = .deepLink
                showingPaywall = true
            }
        case .openTools:
            selection = .tools
        }
    }

    private func handleImport(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            // The router validates, converts images, de-duplicates and
            // shows the "Added" banner with an Open action.
            let folder = incomingRouter.importFolder
            incomingRouter.importFolder = nil
            incomingRouter.handle(urls: urls, folder: folder, source: .filesPicker)
        case .failure(let error):
            incomingRouter.importFolder = nil
            AppAnalytics.log(.importFailed, [.source: AnalyticsSource.filesPicker.rawValue, .errorType: AppAnalytics.errorLabel(error)])
            importError = error.localizedDescription
        }
    }

    private func handleScan(_ result: Result<[UIImage], any Error>) {
        switch result {
        case .success(let images) where !images.isEmpty:
            Task {
                isProcessingScan = true
                defer { isProcessingScan = false }
                let started = Date()
                do {
                    try await ScanToPDF.createDocument(from: images, in: modelContext)
                    ScanAnalytics.completed(pages: images.count, source: .addTab, startedAt: started, context: modelContext)
                    Haptics.success()
                    ReviewPrompt.requestIfNeeded(using: requestReview)
                } catch {
                    ScanAnalytics.failed(error, source: .addTab)
                    importError = error.localizedDescription
                }
            }
        case .success:
            break
        case .failure(let err):
            ScanAnalytics.failed(err, source: .addTab)
            importError = err.localizedDescription
        }
    }
}

private enum Destination: Hashable {
    case library, ai, add, tools, settings

    var analyticsName: String {
        switch self {
        case .library: "library"
        case .ai: "ai"
        case .add: "add"
        case .tools: "tools"
        case .settings: "settings"
        }
    }
}

/// Top banner shown after files arrive from outside the app. Tap Open to
/// jump to the document (or the Library for multi-file batches); swipe up
/// or wait to dismiss.
private struct IncomingFileBanner: View {
    let banner: IncomingFileRouter.Banner
    private let router = IncomingFileRouter.shared

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            Image(systemName: banner.systemImage)
                .font(.title3)
                .foregroundStyle(banner.isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(banner.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let subtitle = banner.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if banner.documentID != nil || banner.opensLibrary {
                Button("Open") {
                    Haptics.impact(.light)
                    router.performBannerAction()
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, DesignSystem.Spacing.l)
        .padding(.vertical, DesignSystem.Spacing.m)
        .compatGlass(.rect(DesignSystem.Radius.large))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        .gesture(
            DragGesture(minimumDistance: 10)
                .onEnded { value in
                    if value.translation.height < -20 { router.dismissBanner() }
                }
        )
        .onTapGesture {
            if banner.documentID != nil || banner.opensLibrary {
                router.performBannerAction()
            } else {
                router.dismissBanner()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Full-screen Add destination with the three creation actions.
private struct AddHomeView: View {
    let onScan: () -> Void
    let onImport: () -> Void
    let onNewBlank: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("Add to Library") {
                    if VNDocumentCameraViewController.isSupported {
                        Button(action: onScan) {
                            row(
                                "Scan Document",
                                systemImage: "doc.viewfinder",
                                subtitle: "Capture paper documents with OCR"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    Button(action: onImport) {
                        row(
                            "Import Files",
                            systemImage: "square.and.arrow.down",
                            subtitle: "PDFs and images from Files or other apps"
                        )
                    }
                    .buttonStyle(.plain)
                    Button(action: onNewBlank) {
                        row(
                            "New Blank PDF",
                            systemImage: "doc.badge.plus",
                            subtitle: "Create an empty document"
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Add")
        }
        .trackScreen(.add)
    }

    private func row(_ title: String, systemImage: String, subtitle: String) -> some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                Text(title).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

#Preview {
    RootView()
}
