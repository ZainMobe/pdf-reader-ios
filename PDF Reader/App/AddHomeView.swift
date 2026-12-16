import SwiftUI
import SwiftData
import VisionKit

struct AddHomeView: View {
    let onScan: () -> Void
    let onImport: () -> Void
    let onNewBlank: () -> Void

    @Query(sort: \Document.addedAt, order: .reverse) private var documents: [Document]

    @State private var activeSheet: ConvertSheet?
    @State private var showingPaywall = false

    private let entitlements = EntitlementStore.shared

    private enum ConvertSheet: Identifiable {
        case imagesToPDF, fileToPDF
        var id: Self { self }
    }

    private var recentIDs: [Document.ID] {
        documents.prefix(3).map(\.id)
    }

    private var canScan: Bool {
        VNDocumentCameraViewController.isSupported
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
                    primaryActions
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
                        SectionHeader("Convert to PDF")
                        BalancedGrid(items: ConvertOption.allCases) { option, isWide in
                            Button {
                                open(option)
                            } label: {
                                FeatureTile(
                                    title: option.title,
                                    subtitle: option.subtitle,
                                    systemImage: option.systemImage,
                                    tint: option.tint,
                                    badge: badge(for: option),
                                    isWide: isWide
                                )
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                    if !documents.isEmpty {
                        recentlyAdded
                            .transition(DesignSystem.Motion.itemTransition)
                    }
                    shareTip
                }
                .motion(DesignSystem.Motion.layout, value: recentIDs)
                .padding(.horizontal, DesignSystem.Spacing.l)
                .padding(.top, DesignSystem.Spacing.s)
                .padding(.bottom, DesignSystem.Spacing.xxl)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Add")
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case .imagesToPDF: ImagesToPDFView()
                case .fileToPDF: FileToPDFView()
                }
            }
            .sheet(isPresented: $showingPaywall) {
                PaywallView(source: .addTab)
            }
        }
        .trackScreen(.add)
    }

    @ViewBuilder
    private var primaryActions: some View {
        VStack(spacing: DesignSystem.Spacing.m) {
            if canScan {
                Button(action: onScan) {
                    HeroActionCard(
                        title: "Scan Document",
                        subtitle: "Capture paper documents with OCR",
                        systemImage: "doc.viewfinder.fill"
                    )
                }
                .buttonStyle(.pressable)
                HStack(spacing: DesignSystem.Spacing.m) {
                    importTile
                    blankTile
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Button(action: onImport) {
                    HeroActionCard(
                        title: "Import Files",
                        subtitle: "PDFs and images from Files or other apps",
                        systemImage: "square.and.arrow.down.fill"
                    )
                }
                .buttonStyle(.pressable)
                blankTileWide
            }
        }
    }

    private var importTile: some View {
        Button(action: onImport) {
            FeatureTile(
                title: "Import Files",
                subtitle: "PDFs and images from Files or other apps",
                systemImage: "square.and.arrow.down.fill",
                tint: .blue
            )
        }
        .buttonStyle(.pressable)
    }

    private var blankTile: some View {
        Button(action: onNewBlank) {
            FeatureTile(
                title: "New Blank PDF",
                subtitle: "Create an empty document",
                systemImage: "doc.badge.plus",
                tint: .indigo
            )
        }
        .buttonStyle(.pressable)
    }

    private var blankTileWide: some View {
        Button(action: onNewBlank) {
            FeatureTile(
                title: "New Blank PDF",
                subtitle: "Create an empty document",
                systemImage: "doc.badge.plus",
                tint: .indigo,
                isWide: true
            )
        }
        .buttonStyle(.pressable)
    }

    private var recentlyAdded: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
            SectionHeader("Recently Added")
            VStack(spacing: 0) {
                ForEach(Array(documents.prefix(3).enumerated()), id: \.element.id) { index, doc in
                    Button {
                        Haptics.impact(.light)
                        let router = IncomingFileRouter.shared
                        router.pageToOpen = nil
                        router.documentToOpen = doc.id
                        router.libraryRequestToken &+= 1
                    } label: {
                        HStack(spacing: DesignSystem.Spacing.m) {
                            DocumentThumbnailView(
                                documentID: doc.id,
                                documentURL: doc.fileURL,
                                thumbnailData: doc.thumbnailData,
                                placeholderIconSize: 14,
                                fillsFrame: true
                            )
                            .frame(width: 36, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(doc.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(doc.addedAt, format: .relative(presentation: .named))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityElement(children: .combine)
                    .transition(DesignSystem.Motion.transition(.move(edge: .top).combined(with: .opacity)))
                    if index < min(documents.count, 3) - 1 {
                        Divider().padding(.leading, 64)
                    }
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private var shareTip: some View {
        HStack(alignment: .top, spacing: DesignSystem.Spacing.m) {
            Image(systemName: "lightbulb.max.fill")
                .font(.body)
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
            Text("Tip: share a PDF or photo from Mail, Safari or Files and choose PDF Editor to add it here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func badge(for option: ConvertOption) -> FeatureTile.Badge? {
        guard option.isPro, !entitlements.isPro else { return nil }
        let _ = entitlements.usageVersion
        return FreeTier.remaining(.tool) > 0 ? .pro : .locked
    }

    private func open(_ option: ConvertOption) {
        Haptics.impact(.light)
        switch option {
        case .images:
            AppAnalytics.toolOpened(.imagesToPDF, source: .addTab)
            activeSheet = .imagesToPDF
        case .file:
            guard entitlements.canUse(.tool) else {
                AppAnalytics.log(.toolBlocked, [.tool: AnalyticsTool.fileToPDF.rawValue, .source: AnalyticsSource.addTab.rawValue])
                showingPaywall = true
                return
            }
            AppAnalytics.toolOpened(.fileToPDF, source: .addTab)
            activeSheet = .fileToPDF
        }
    }
}

private enum ConvertOption: String, CaseIterable, Identifiable {
    case images, file

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .images: "Images to PDF"
        case .file: "File to PDF"
        }
    }

    var subtitle: LocalizedStringKey {
        switch self {
        case .images: "Photos and screenshots into one PDF, with OCR"
        case .file: "Word, Excel, PowerPoint, Pages, text, web pages"
        }
    }

    var systemImage: String {
        switch self {
        case .images: "photo.on.rectangle.angled"
        case .file: "doc.text.fill"
        }
    }

    var tint: Color {
        switch self {
        case .images: .pink
        case .file: .cyan
        }
    }

    var isPro: Bool {
        self == .file
    }
}
