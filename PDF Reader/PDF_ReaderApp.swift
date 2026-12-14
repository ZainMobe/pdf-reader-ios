import SwiftUI
import SwiftData
import RevenueCat

@main
struct PDFAIApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var boot: AppBoot
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppAnalytics.configure()
        // Configure RevenueCat first so the EntitlementStore singleton can
        // query Purchases.shared right after launch. API key is injected
        // into Info.plist via the active xcconfig (Config_Staging / Config_Prod).
        Self.configureRevenueCat()
        // Touch the Dropbox manager so its init configures the SDK before
        // any UI calls `signIn(from:)`. Reads DROPBOX_APP_KEY from Info.plist.
        _ = DropboxAuthManager.shared

        _boot = State(initialValue: AppBoot())
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let modelContainer = boot.modelContainer {
                    RootView()
                        .modelContainer(modelContainer)
                        .task {
                            IncomingFileRouter.shared.configure(container: modelContainer)
                            IncomingFileRouter.shared.startObservingSharedInbox()
                            IncomingFileRouter.shared.sweepSharedInbox()
                            AnalyticsUserProperties.refreshEnvironment()
                            AnalyticsUserProperties.refreshLibrary(in: modelContainer.mainContext)
                            await DocumentStorage.bootstrapStorage()
                            await boot.adoptOrphanedFilesIfNeeded(in: modelContainer.mainContext)
                        }
                        .task(id: scenePhase) {
                            guard scenePhase == .active else { return }
                            while !Task.isCancelled {
                                try? await Task.sleep(for: .seconds(20))
                                guard !Task.isCancelled else { break }
                                IncomingFileRouter.shared.sweepSharedInbox()
                            }
                        }
                        .onChange(of: scenePhase) { _, phase in
                            // Share Extension batches land while we're in the
                            // background; pick them up as soon as we're visible.
                            if phase == .active {
                                AppAnalytics.sessionBegan()
                                IncomingFileRouter.shared.sweepSharedInbox()
                                AnalyticsUserProperties.refreshEnvironment()
                            } else if phase == .background {
                                AppAnalytics.sessionEnded()
                            }
                        }
                } else {
                    BootErrorView(
                        message: boot.bootError ?? String(localized: "Couldn't open the document database."),
                        onRetry: { boot.load() },
                        onReset: { boot.resetLibraryDatabase() }
                    )
                }
            }
            .onOpenURL { url in
                // Dropbox OAuth callbacks use the db-<key> scheme.
                // Everything else (file URLs from "Open in PDF Editor",
                // pdfeditor:// links) goes to the incoming-file router.
                if url.scheme?.lowercased().hasPrefix("db-") == true {
                    DropboxAuthManager.shared.handleRedirect(url)
                } else {
                    IncomingFileRouter.shared.handle(url: url)
                }
            }
        }

        // Per-document windows. Opened via `openWindow(value: document.id)`
        // from the Library and Reader.
        WindowGroup("Document", for: UUID.self) { $documentID in
            if let modelContainer = boot.modelContainer {
                DocumentWindowView(documentID: documentID)
                    .modelContainer(modelContainer)
            } else {
                BootErrorView(
                    message: boot.bootError ?? String(localized: "Couldn't open the document database."),
                    onRetry: { boot.load() },
                    onReset: { boot.resetLibraryDatabase() }
                )
            }
        }
    }

    private static func configureRevenueCat() {
        guard
            let apiKey = Bundle.main.object(forInfoDictionaryKey: "REVENUECAT_API_KEY") as? String,
            !apiKey.isEmpty,
            !apiKey.contains("REPLACE_WITH")
        else {
            // Either the xcconfig isn't bound to this build configuration yet
            // or the placeholder hasn't been filled in. Paywall + entitlement
            // checks will just report "not subscribed" until this is fixed.
            return
        }

        #if STAGING
        Purchases.logLevel = .info
        #else
        Purchases.logLevel = .warn
        #endif
        Purchases.configure(
            with: Configuration.Builder(withAPIKey: apiKey)
                .with(entitlementVerificationMode: .informational)
                .build()
        )
    }
}

@MainActor
@Observable
final class AppBoot {
    private(set) var modelContainer: ModelContainer?
    private(set) var bootError: String?
    private(set) var isUsingRecoveryStore = false

    private static let adoptOrphansKey = "library.adoptOrphansAfterReset"

    private static let schema = Schema([
        Document.self,
        Folder.self,
        Tag.self,
        SignatureAsset.self,
        Bookmark.self,
    ])

    private static var recoveryStoreURL: URL {
        URL.applicationSupportDirectory.appending(path: "Recovery.store")
    }

    init() {
        load()
    }

    func load() {
        let schema = Self.schema
        if let cloud = try? ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, cloudKitDatabase: .automatic)
        ) {
            use(cloud, recovery: false)
            return
        }
        if let local = try? ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, cloudKitDatabase: .none)
        ) {
            use(local, recovery: false)
            return
        }
        do {
            try FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
            let recovery = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration("Recovery", schema: schema, url: Self.recoveryStoreURL, cloudKitDatabase: .none)
            )
            use(recovery, recovery: true)
        } catch {
            modelContainer = nil
            isUsingRecoveryStore = false
            bootError = error.localizedDescription
        }
    }

    func resetLibraryDatabase() {
        modelContainer = nil
        let mainStore = ModelConfiguration(schema: Self.schema, cloudKitDatabase: .none).url
        for store in [mainStore, Self.recoveryStoreURL] {
            for suffix in ["", "-shm", "-wal"] {
                let url = store.deletingLastPathComponent().appending(path: store.lastPathComponent + suffix)
                try? FileManager.default.removeItem(at: url)
            }
        }
        UserDefaults.standard.set(true, forKey: Self.adoptOrphansKey)
        load()
    }

    func adoptOrphanedFilesIfNeeded(in context: ModelContext) async {
        let afterReset = UserDefaults.standard.bool(forKey: Self.adoptOrphansKey)
        guard isUsingRecoveryStore || afterReset else { return }
        UserDefaults.standard.removeObject(forKey: Self.adoptOrphansKey)
        guard isUsingRecoveryStore || !DocumentStorage.isUsingICloud else { return }
        await DocumentStorage.adoptOrphanedFiles(in: context)
    }

    private func use(_ container: ModelContainer, recovery: Bool) {
        modelContainer = container
        isUsingRecoveryStore = recovery
        bootError = nil
    }
}
