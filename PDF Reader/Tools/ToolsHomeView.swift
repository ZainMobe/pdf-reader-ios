import SwiftUI
import SwiftData
import VisionKit

/// ToolsHomeView — hub of file-level PDF operations.
///
/// Free: Scan, New Blank PDF, Images to PDF.
/// Pro: Merge, Split, Watermark, Page Numbers, Remove Password, Compress,
/// File to PDF, PDF to Images, PDF to Word.
struct ToolsHomeView: View {
    @Environment(\.modelContext) private var modelContext

    @State private var activeSheet: ToolSheet?
    @State private var showingScanner = false
    @State private var showingPaywall = false
    @State private var isProcessingScan = false
    @State private var scanError: String?

    private let entitlements = EntitlementStore.shared

    enum ToolSheet: Identifiable {
        case newBlank, merge, split, watermark, pageNumbers, compress, removePassword
        case imagesToPDF, fileToPDF, pdfToImages, pdfToWord, protect, flatten, compare
        var id: Self { self }

        var analyticsTool: AnalyticsTool {
            switch self {
            case .newBlank: .newBlank
            case .merge: .merge
            case .split: .split
            case .watermark: .watermark
            case .pageNumbers: .pageNumbers
            case .compress: .compress
            case .removePassword: .removePassword
            case .imagesToPDF: .imagesToPDF
            case .fileToPDF: .fileToPDF
            case .pdfToImages: .pdfToImages
            case .pdfToWord: .pdfToWord
            case .protect: .protect
            case .flatten: .flatten
            case .compare: .compare
            }
        }
    }

    enum Tool: String, Identifiable, CaseIterable {
        case scan, newBlank, imagesToPDF, fileToPDF
        case pdfToWord, pdfToImages
        case merge, split, compare, flatten
        case compress, watermark, pageNumbers
        case protect, removePassword

        var id: Self { self }

        var title: String {
            switch self {
            case .scan: "Scan to PDF"
            case .newBlank: "New Blank PDF"
            case .imagesToPDF: "Images to PDF"
            case .fileToPDF: "File to PDF"
            case .pdfToWord: "PDF to Word"
            case .pdfToImages: "PDF to Images"
            case .merge: "Merge PDFs"
            case .split: "Split PDF"
            case .compare: "Compare PDFs"
            case .flatten: "Flatten PDF"
            case .compress: "Compress PDF"
            case .watermark: "Add Watermark"
            case .pageNumbers: "Add Page Numbers"
            case .protect: "Protect PDF"
            case .removePassword: "Remove Password"
            }
        }

        var subtitle: String {
            switch self {
            case .scan: "Capture paper documents with OCR"
            case .newBlank: "Create an empty document"
            case .imagesToPDF: "Photos and screenshots into one PDF, with OCR"
            case .fileToPDF: "Word, Excel, PowerPoint, Pages, text, web pages"
            case .pdfToWord: "Editable .docx or plain text"
            case .pdfToImages: "Export pages as JPEG or PNG"
            case .merge: "Combine multiple PDFs into one"
            case .split: "Break a PDF into two documents"
            case .compare: "See what changed between two versions"
            case .flatten: "Lock annotations and form fields into the page"
            case .compress: "Reduce file size for sharing"
            case .watermark: "Diagonal text across every page"
            case .pageNumbers: "N / Total in the bottom-right"
            case .protect: "Require a password to open, limit printing and copying"
            case .removePassword: "Save an unlocked copy of a protected PDF"
            }
        }

        var systemImage: String {
            switch self {
            case .scan: "doc.viewfinder"
            case .newBlank: "doc.badge.plus"
            case .imagesToPDF: "photo.on.rectangle.angled"
            case .fileToPDF: "doc.text.fill"
            case .pdfToWord: "doc.richtext.fill"
            case .pdfToImages: "photo.stack.fill"
            case .merge: "doc.on.doc.fill"
            case .split: "rectangle.split.2x1.fill"
            case .compare: "rectangle.on.rectangle.angled"
            case .flatten: "square.3.layers.3d.down.right"
            case .compress: "arrow.down.right.and.arrow.up.left"
            case .watermark: "drop.fill"
            case .pageNumbers: "number"
            case .protect: "lock.doc.fill"
            case .removePassword: "lock.open.fill"
            }
        }

        var tint: Color {
            switch self {
            case .scan: .blue
            case .newBlank: .indigo
            case .imagesToPDF: .pink
            case .fileToPDF: .cyan
            case .pdfToWord: .blue
            case .pdfToImages: .purple
            case .merge: .orange
            case .split: .teal
            case .compare: .indigo
            case .flatten: .brown
            case .compress: .green
            case .watermark: .cyan
            case .pageNumbers: .gray
            case .protect: .red
            case .removePassword: .orange
            }
        }

        var isPro: Bool {
            switch self {
            case .scan, .newBlank, .imagesToPDF: false
            default: true
            }
        }

        var sheet: ToolSheet? {
            switch self {
            case .scan: nil
            case .newBlank: .newBlank
            case .imagesToPDF: .imagesToPDF
            case .fileToPDF: .fileToPDF
            case .pdfToWord: .pdfToWord
            case .pdfToImages: .pdfToImages
            case .merge: .merge
            case .split: .split
            case .compare: .compare
            case .flatten: .flatten
            case .compress: .compress
            case .watermark: .watermark
            case .pageNumbers: .pageNumbers
            case .protect: .protect
            case .removePassword: .removePassword
            }
        }
    }

    struct ToolGroup: Identifiable {
        let title: LocalizedStringKey
        let tools: [Tool]
        var id: String { tools.map(\.rawValue).joined() }
    }

    @State private var searchText = ""

    private var availableTools: [Tool] {
        Tool.allCases.filter { $0 != .scan || VNDocumentCameraViewController.isSupported }
    }

    private var groups: [ToolGroup] {
        let all: [(LocalizedStringKey, [Tool])] = [
            ("Create", [.scan, .newBlank, .imagesToPDF, .fileToPDF]),
            ("Convert", [.pdfToWord, .pdfToImages]),
            ("Organize", [.merge, .split, .compare, .flatten]),
            ("Enhance", [.compress, .watermark, .pageNumbers]),
            ("Security", [.protect, .removePassword]),
        ]
        return all.compactMap { title, tools in
            let visible = tools.filter(availableTools.contains)
            return visible.isEmpty ? nil : ToolGroup(title: title, tools: visible)
        }
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchResults: [Tool] {
        let query = trimmedQuery
        return availableTools.filter {
            String(localized: String.LocalizationValue($0.title)).localizedStandardContains(query)
                || String(localized: String.LocalizationValue($0.subtitle)).localizedStandardContains(query)
                || $0.title.localizedStandardContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
                    if trimmedQuery.isEmpty {
                        if !entitlements.isPro {
                            freeTierCard
                                .transition(DesignSystem.Motion.dropTransition)
                        }
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
                                SectionHeader(group.title)
                                toolGrid(group.tools)
                            }
                            .transition(.opacity)
                        }
                    } else if searchResults.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                            .padding(.top, DesignSystem.Spacing.xxxl)
                            .transition(DesignSystem.Motion.stateTransition)
                    } else {
                        toolGrid(searchResults)
                            .transition(.opacity)
                    }
                }
                .motion(DesignSystem.Motion.layout, value: trimmedQuery)
                .motion(DesignSystem.Motion.layout, value: entitlements.isPro)
                .padding(.horizontal, DesignSystem.Spacing.l)
                .padding(.top, DesignSystem.Spacing.s)
                .padding(.bottom, DesignSystem.Spacing.xxl)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Tools")
            .searchable(text: $searchText, prompt: "Search tools")
            .searchReturnKeyDismissesKeyboard()
            .trackScreen(.tools)
            .onChange(of: activeSheet) { _, sheet in
                guard let sheet else { return }
                AppAnalytics.toolOpened(sheet.analyticsTool, source: .toolsTab)
            }
            .overlay(alignment: .bottom) {
                if isProcessingScan {
                    HStack(spacing: DesignSystem.Spacing.s) {
                        ProgressView()
                        Text("Running OCR…").font(.footnote)
                    }
                    .padding(.horizontal, DesignSystem.Spacing.l)
                    .padding(.vertical, DesignSystem.Spacing.m)
                    .compatGlass(.capsule)
                    .padding(.bottom, DesignSystem.Spacing.xl)
                    .transition(DesignSystem.Motion.riseTransition)
                }
            }
            .motion(DesignSystem.Motion.content, value: isProcessingScan)
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .newBlank: NewBlankPDFView()
                case .merge: MergePDFsView()
                case .split: SplitPDFView()
                case .watermark: WatermarkView()
                case .pageNumbers: PageNumbersView()
                case .compress: CompressView()
                case .removePassword: RemovePasswordView()
                case .imagesToPDF: ImagesToPDFView()
                case .fileToPDF: FileToPDFView()
                case .pdfToImages: PDFToImagesView()
                case .pdfToWord: PDFToWordView()
                case .protect: ProtectPDFView()
                case .flatten: FlattenPDFView()
                case .compare: ComparePDFsView()
                }
            }
            .fullScreenCover(isPresented: $showingScanner) {
                ScannerLauncher(onCompletion: handleScan)
            }
            .sheet(isPresented: $showingPaywall) {
                PaywallView(source: .toolsTab)
            }
            .alert(
                "Scan failed",
                isPresented: Binding(
                    get: { scanError != nil },
                    set: { if !$0 { scanError = nil } }
                )
            ) {
                Button("OK") { scanError = nil }
            } message: {
                Text(scanError ?? "")
            }
        }
    }

    private func toolGrid(_ tools: [Tool]) -> some View {
        BalancedGrid(items: tools) { tool, isWide in
            Button {
                open(tool)
            } label: {
                FeatureTile(
                    title: LocalizedStringKey(tool.title),
                    subtitle: LocalizedStringKey(tool.subtitle),
                    systemImage: tool.systemImage,
                    tint: tool.tint,
                    badge: badge(for: tool),
                    isWide: isWide
                )
            }
            .buttonStyle(.pressable)
            .transition(DesignSystem.Motion.itemTransition)
        }
    }

    private func badge(for tool: Tool) -> FeatureTile.Badge? {
        guard tool.isPro, !entitlements.isPro else { return nil }
        let _ = entitlements.usageVersion
        return FreeTier.remaining(.tool) > 0 ? .pro : .locked
    }

    private var freeTierCard: some View {
        let _ = entitlements.usageVersion
        let left = FreeTier.remaining(.tool)
        return Button {
            Haptics.impact(.light)
            showingPaywall = true
        } label: {
            HStack(spacing: DesignSystem.Spacing.m) {
                IconTile(systemImage: "crown.fill", tint: .orange, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(left > 0 ? "\(left) free Pro tool uses left today" : "Daily free uses used up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .numericTransition()
                    Text("Go Pro for unlimited tools, AI and signing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("Upgrade")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, DesignSystem.Spacing.m)
                    .padding(.vertical, 7)
                    .background(Color.brandFill, in: Capsule())
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.brand.opacity(0.25), lineWidth: 1)
            }
        }
        .buttonStyle(.pressable)
        .motion(DesignSystem.Motion.content, value: left)
    }

    private func open(_ tool: Tool) {
        Haptics.impact(.light)
        guard let sheet = tool.sheet else {
            AppAnalytics.toolOpened(.scan, source: .toolsTab)
            showingScanner = true
            return
        }
        if tool.isPro {
            gated(sheet)
        } else {
            activeSheet = sheet
        }
    }

    private func gated(_ sheet: ToolSheet) {
        if entitlements.canUse(.tool) {
            activeSheet = sheet
        } else {
            AppAnalytics.log(.toolBlocked, [.tool: sheet.analyticsTool.rawValue, .source: AnalyticsSource.toolsTab.rawValue])
            showingPaywall = true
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
                    let scanned = try await ScanToPDF.createDocument(from: images, in: modelContext)
                    ScanAnalytics.completed(pages: images.count, source: .toolsTab, startedAt: started, context: modelContext)
                    IncomingFileRouter.shared.openDocument(scanned.id, source: .toolsTab)
                } catch {
                    ScanAnalytics.failed(error, source: .toolsTab)
                    scanError = error.localizedDescription
                }
            }
        case .success:
            break
        case .failure(let err):
            ScanAnalytics.failed(err, source: .toolsTab)
            scanError = err.localizedDescription
        }
    }
}

#Preview {
    ToolsHomeView()
        .modelContainer(for: [Document.self, Folder.self, Tag.self], inMemory: true)
}
