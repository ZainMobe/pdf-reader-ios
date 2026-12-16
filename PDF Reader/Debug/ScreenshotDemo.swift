#if DEBUG
import PDFKit
import SwiftData
import SwiftUI

@Observable
final class ScreenshotDemo {
    static let shared = ScreenshotDemo()

    nonisolated static let isTour = ProcessInfo.processInfo.arguments.contains("-screenshotTour")
    nonisolated static let isActive = isTour || ProcessInfo.processInfo.arguments.contains("-screenshotDemo")

    nonisolated static let slot: Int = {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-screenshotSlot"), args.indices.contains(index + 1) else { return 0 }
        return Int(args[index + 1]) ?? 0
    }()

    nonisolated static let storageDirectory: URL = {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ScreenshotDemo", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    enum Tab { case library, ai, add, tools, settings }

    enum ReaderAction: Equatable {
        case summary, chat, extract, translate, placeSignature, stampSignature, dismiss
        case goToPage(Int)
    }

    struct ReaderCommand: Equatable {
        let id = UUID()
        let documentID: UUID
        let action: ReaderAction
    }

    private(set) var tab: Tab = .library
    private(set) var tabToken = 0
    private(set) var readerCommand: ReaderCommand?
    private(set) var libraryPopToken = 0
    private(set) var askDismissToken = 0
    private(set) var paywallToken = 0

    @ObservationIgnored private(set) var chatQuestions: [String] = ScreenshotDemoScript.chatQuestions
    @ObservationIgnored private var documents: [ScreenshotDemoDocuments.Key: Document] = [:]
    @ObservationIgnored private var consumed: Set<UUID> = []
    @ObservationIgnored private var didStart = false

    static func prepareEnvironment() {
        var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        domain["hasSeenOnboarding"] = true
        domain["review.didPrompt"] = true
        domain["entitlements.isPro.cached"] = true
        domain[AppSettings.cloudAIConsent] = true
        domain[AppSettings.aiProcessingMode] = AIProcessingMode.automatic.rawValue
        domain[AppSettings.highlightColor] = HighlightColor.yellow.rawValue
        domain[ReaderTheme.storageKey] = ReaderTheme.light.rawValue
        domain[AppSettings.defaultDisplayMode] = PDFDisplayMode.singlePageContinuous.rawValue
        domain[AppSettings.defaultDisplayDirection] = PDFDisplayDirection.vertical.rawValue
        UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        UserDefaults.standard.set("grid", forKey: "settings.libraryViewMode")
        _ = storageDirectory
    }

    static func makeContainer(schema: Schema) -> ModelContainer? {
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        guard let container = try? ModelContainer(for: schema, configurations: configuration) else { return nil }
        shared.seed(in: container.mainContext)
        return container
    }

    private func seed(in context: ModelContext) {
        let home = Folder(name: "Home", colorHex: "blue")
        let work = Folder(name: "Work", colorHex: "red")
        let money = Folder(name: "Receipts", colorHex: "green")
        [home, work, money].forEach(context.insert)
        let toSign = Tag(name: "To sign", colorHex: "orange")
        let taxes = Tag(name: "Taxes 2026", colorHex: "green")
        [toSign, taxes].forEach(context.insert)

        let now = Date()
        func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

        let plan: [(ScreenshotDemoDocuments.Key, Double, Double?, Folder?, Bool, Bool)] = [
            (.lease, 2, 1, home, true, false),
            (.report, 5, 3, work, false, false),
            (.invoice, 26, 20, work, false, false),
            (.receipt, 74, 70, money, false, false),
            (.offer, 98, 96, work, true, true),
            (.itinerary, 140, nil, home, false, false),
            (.paper, 190, 180, nil, false, false),
            (.insurance, 260, 250, home, false, false),
        ]
        let files = Dictionary(uniqueKeysWithValues: ScreenshotDemoDocuments.makeAll(in: Self.storageDirectory).map { ($0.key, $0) })
        for (key, added, opened, folder, favorite, signed) in plan {
            guard let file = files[key] else { continue }
            let size = ((try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size]) as? Int64) ?? 0
            let document = Document(title: file.title, filename: file.url.lastPathComponent, fileSize: size, pageCount: file.pageCount)
            document.addedAt = hoursAgo(added)
            document.lastOpenedAt = opened.map(hoursAgo)
            document.isUnread = opened == nil
            document.isFavorite = favorite
            document.isSigned = signed
            document.ocrText = file.text
            document.thumbnailData = ThumbnailGenerator.persistableThumbnailData(at: file.url)
            document.folder = folder
            if key == .lease { document.tags = [toSign] }
            if key == .receipt || key == .invoice { document.tags = [taxes] }
            context.insert(document)
            documents[key] = document
        }
        if let data = ScreenshotDemoDocuments.signatureImage.pngData() {
            context.insert(SignatureAsset(name: "Signature", imageData: data))
        }
        try? context.save()
    }

    func consume(_ command: ReaderCommand) -> Bool {
        consumed.insert(command.id).inserted
    }

    var signatureBounds: CGRect {
        let image = ScreenshotDemoDocuments.signatureImage
        let page = CGSize(width: 612, height: 792)
        let width = page.width * 0.33
        let height = width * image.size.height / max(image.size.width, 1)
        let center = ScreenshotDemoDocuments.leaseSignatureCenter
        return CGRect(x: page.width * center.x - width / 2, y: page.height * (1 - center.y) - height / 2, width: width, height: height)
    }

    func markSigned(_ id: UUID) {
        documents.values.first { $0.id == id }?.isSigned = true
    }

    func start() async {
        guard Self.isActive, !didStart else { return }
        didStart = true
        if UIDevice.current.userInterfaceIdiom == .pad,
           let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            await pause(1.2)
        }
        await pause(0.9)
        if Self.isTour {
            await runTour()
        } else {
            await showSlot(Self.slot)
        }
    }

    private func showSlot(_ slot: Int) async {
        switch slot {
        case 1:
            open(.report, page: 0)
        case 2:
            open(.lease, page: ScreenshotDemoDocuments.leaseSignaturePage)
            await pause(1.6)
            reader(.lease, .placeSignature)
        case 3:
            open(.lease, page: 0)
            await pause(1.4)
            reader(.lease, .chat)
        case 4:
            open(.report, page: 0)
            await pause(1.4)
            reader(.report, .summary)
        case 5:
            askLibrary()
        case 6:
            open(.invoice, page: 0)
            await pause(1.4)
            reader(.invoice, .extract)
        case 7:
            select(.tools)
        case 9:
            open(.receipt, page: 0)
        case 10:
            select(.ai)
        case 11:
            select(.library)
            await pause(0.6)
            paywallToken += 1
        case 12:
            open(.lease, page: 0)
            await pause(1.4)
            reader(.lease, .translate)
        default:
            select(.library)
        }
    }

    private func runTour() async {
        chatQuestions = [ScreenshotDemoScript.chatQuestions[0]]
        await pause(3.2)
        open(.lease, page: 0)
        await pause(2.4)
        reader(.lease, .goToPage(ScreenshotDemoDocuments.leaseSignaturePage))
        await pause(1.8)
        reader(.lease, .placeSignature)
        await pause(3.0)
        reader(.lease, .dismiss)
        await pause(0.8)
        reader(.lease, .stampSignature)
        await pause(2.6)
        reader(.lease, .chat)
        await pause(7.0)
        reader(.lease, .dismiss)
        await pause(0.9)
        open(.report, page: 0)
        await pause(2.6)
        reader(.report, .summary)
        await pause(6.5)
        reader(.report, .dismiss)
        await pause(0.9)
        libraryPopToken += 1
        await pause(1.0)
        select(.ai)
        await pause(2.4)
        askLibrary()
        await pause(7.5)
        askDismissToken += 1
        await pause(1.0)
        select(.tools)
        await pause(3.5)
        select(.library)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    private func select(_ newTab: Tab) {
        tab = newTab
        tabToken += 1
    }

    private func open(_ key: ScreenshotDemoDocuments.Key, page: Int) {
        guard let document = documents[key] else { return }
        document.lastPageIndex = page
        let router = IncomingFileRouter.shared
        router.pageToOpen = nil
        router.documentToOpen = document.id
        router.libraryRequestToken &+= 1
    }

    private func reader(_ key: ScreenshotDemoDocuments.Key, _ action: ReaderAction) {
        guard let document = documents[key] else { return }
        readerCommand = ReaderCommand(documentID: document.id, action: action)
    }

    private func askLibrary() {
        IncomingFileRouter.shared.pendingAction = .askLibrary(query: ScreenshotDemoScript.libraryQuestion)
    }

    func runChatScript(_ chat: DocumentChat?) async {
        guard let chat else { return }
        for question in chatQuestions {
            await pause(1.0)
            chat.send(question)
            while chat.status == .sending {
                await pause(0.1)
            }
        }
    }
}
#endif
