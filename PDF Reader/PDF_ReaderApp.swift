import SwiftUI
import SwiftData
import RevenueCat

@main
struct PDFAIApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let modelContainer: ModelContainer?
    private let bootError: String?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        SearchReturnKey.keepSearchKeyEnabled()
        #if DEBUG
        if ScreenshotDemo.isActive {
            ScreenshotDemo.prepareEnvironment()
            let demoSchema = Schema([Document.self, Folder.self, Tag.self, SignatureAsset.self, Bookmark.self])
            modelContainer = ScreenshotDemo.makeContainer(schema: demoSchema)
            bootError = modelContainer == nil ? "Couldn't build the demo library." : nil
            if ScreenshotDemo.slot == 11 {
                Self.configureRevenueCat()
            }
            return
        }
        #endif
        AppAnalytics.configure()
        // Configure RevenueCat first so the EntitlementStore singleton can
        // query Purchases.shared right after launch. API key is injected
        // into Info.plist via the active xcconfig (Config_Staging / Config_Prod).
        Self.configureRevenueCat()
        // Touch the Dropbox manager so its init configures the SDK before
        // any UI calls `signIn(from:)`. Reads DROPBOX_APP_KEY from Info.plist.
        _ = DropboxAuthManager.shared
        // Ads come after billing so a cached Pro entitlement keeps ads, the
        // ad consent message and the tracking prompt away from paying users
        // from the first frame. Nothing loads until consent allows it.
        AdsManager.shared.configure()

        let schema = Schema([
            Document.self,
            Folder.self,
            Tag.self,
            SignatureAsset.self,
            Bookmark.self,
        ])

        // Prefer CloudKit when the iCloud capability is wired up; fall back
        // to local-only so the app still launches if the container hasn't
        // finished provisioning. Only when both fail do we land in the
        // recoverable boot-error scene.
        if let cloud = try? ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, cloudKitDatabase: .automatic)
        ) {
            modelContainer = cloud
            bootError = nil
        } else {
            do {
                modelContainer = try ModelContainer(
                    for: schema,
                    configurations: ModelConfiguration(schema: schema)
                )
                bootError = nil
            } catch {
                modelContainer = nil
                bootError = error.localizedDescription
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            if let modelContainer {
                RootView()
                    .tint(.brand)
                    .observesHinge()
                    .modelContainer(modelContainer)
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
                    .task {
                        IncomingFileRouter.shared.configure(container: modelContainer)
                        IncomingFileRouter.shared.sweepSharedInbox()
                        AnalyticsUserProperties.refreshEnvironment()
                        AnalyticsUserProperties.refreshLibrary(in: modelContainer.mainContext)
                    }
                    .onChange(of: scenePhase) { _, phase in
                        // Share Extension batches land while we're in the
                        // background; pick them up as soon as we're visible.
                        if phase == .active {
                            Task {
                                await AdsManager.shared.sceneDidBecomeActive(
                                    hasSeenOnboarding: UserDefaults.standard.bool(forKey: "hasSeenOnboarding")
                                )
                            }
                            AppAnalytics.sessionBegan()
                            IncomingFileRouter.shared.sweepSharedInbox()
                            AnalyticsUserProperties.refreshEnvironment()
                        } else if phase == .background {
                            AppAnalytics.sessionEnded()
                        }
                    }
            } else {
                BootErrorView(message: bootError ?? "Couldn't open the document database.")
            }
        }

        // Per-document windows. Opened via `openWindow(value: document.id)`
        // from the Library and Reader.
        WindowGroup("Document", for: UUID.self) { $documentID in
            if let modelContainer {
                DocumentWindowView(documentID: documentID)
                    .tint(.brand)
                    .observesHinge()
                    .modelContainer(modelContainer)
            } else {
                BootErrorView(message: bootError ?? "Couldn't open the document database.")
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
        Purchases.configure(withAPIKey: apiKey)
    }
}
