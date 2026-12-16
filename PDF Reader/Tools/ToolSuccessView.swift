import SwiftUI
import SwiftData

/// In-sheet success screen shown after a Tools operation completes.
///
/// Replaces the configuration form with a confirmation that includes
/// an animated checkmark, a one-line summary, cards for each resulting
/// `Document`, and primary actions to open them or dismiss.
struct ToolSuccessView: View {
    let result: ToolSuccessResult
    let onDone: () -> Void

    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleScenes

    @State private var checkmarkScale: CGFloat = 0.3
    @State private var checkmarkOpacity: Double = 0

    var body: some View {
        ScrollView {
            VStack(spacing: DesignSystem.Spacing.xl) {
                successBadge
                    .padding(.top, DesignSystem.Spacing.xl)

                VStack(spacing: DesignSystem.Spacing.s) {
                    Text(result.title)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text(result.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, DesignSystem.Spacing.l)

                VStack(spacing: DesignSystem.Spacing.m) {
                    ForEach(result.documents) { doc in
                        documentCard(doc)
                    }
                }
                .padding(.horizontal, DesignSystem.Spacing.l)

                Button {
                    Haptics.impact(.light)
                    onDone()
                    // Natural break: the task is finished and the person chose
                    // to leave. Never on "Open" (they asked to see the file).
                    InterstitialAdController.shared.toolCompleted()
                } label: {
                    Text("Done")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DesignSystem.Spacing.m)
                }
                .compatGlassButtonStyle(prominent: true)
                .padding(.horizontal, DesignSystem.Spacing.l)
                .padding(.bottom, DesignSystem.Spacing.xl)
            }
        }
        .onAppear {
            Haptics.success()
            // Free-tier tool uses are charged here, when a tool has actually
            // produced a result, rather than when its sheet was opened.
            if let feature = result.meteredFeature {
                EntitlementStore.shared.recordUse(feature)
            }
            // Only the checkmark animates in. The summary and file cards used
            // to fade up from zero opacity as well, and when that animation
            // was interrupted (the sheet swapping its content mid-transition)
            // the whole screen stayed half transparent with no file card.
            if DesignSystem.Motion.prefersReduced { checkmarkScale = 1.0 }
            withMotion(.spring(response: 0.5, dampingFraction: 0.6)) {
                checkmarkScale = 1.0
                checkmarkOpacity = 1.0
            }
        }
        .trackScreen(.toolSuccess)
    }

    // MARK: - Pieces

    private var successBadge: some View {
        ZStack {
            Circle()
                .fill(Color.green.opacity(0.15))
                .frame(width: 96, height: 96)
            Circle()
                .stroke(Color.green.opacity(0.35), lineWidth: 2)
                .frame(width: 96, height: 96)
            Image(systemName: "checkmark")
                .font(.system(size: 44, weight: .bold))
                .foregroundStyle(.green)
                .scaleEffect(checkmarkScale)
                .opacity(checkmarkOpacity)
        }
    }

    private func documentCard(_ doc: Document) -> some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignSystem.Radius.small, style: .continuous)
                    .fill(Color.brand.opacity(0.15))
                Image(systemName: "doc.fill")
                    .foregroundStyle(.tint)
                    .font(.title3)
            }
            .frame(width: 44, height: 56)

            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                Text(doc.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text("\(doc.pageCountLabel) · \(ByteCountFormatter.string(fromByteCount: doc.fileSize, countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer(minLength: 0)

            // Every converter ends with a way to get the file out, not just
            // into the Library.
            ShareLink(item: doc.shareItem, preview: doc.sharePreview) {
                Image(systemName: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, DesignSystem.Spacing.s)
                    .padding(.vertical, DesignSystem.Spacing.s)
            }
            .compatGlassButtonStyle()
            .layoutPriority(1)
            .accessibilityLabel("Share \(doc.title)")

            Button {
                Haptics.impact(.light)
                let id = doc.id
                AppAnalytics.log(.exportShared, [.destination: "open_result"])
                let multiWindow = supportsMultipleScenes
                let open = openWindow
                onDone()
                // Route through the Library so this works on iPhone too
                // (openWindow needs multi-scene support, iPad/Mac only).
                //
                // Wait for the tool sheet to finish dismissing first. Pushing
                // the reader while the sheet was still animating away, on a
                // tab that was not on screen yet, is one way the reader ended
                // up showing an empty page view.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    if multiWindow {
                        open(value: id)
                    } else {
                        IncomingFileRouter.shared.pendingOpenSource = .toolsTab
                        IncomingFileRouter.shared.libraryRequestToken &+= 1
                        // Give the tab switch a frame before the push.
                        try? await Task.sleep(for: .milliseconds(120))
                        IncomingFileRouter.shared.documentToOpen = id
                    }
                }
            } label: {
                Text("Open")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, DesignSystem.Spacing.m)
                    .padding(.vertical, DesignSystem.Spacing.s)
            }
            .compatGlassButtonStyle()
            // The title gives way before the buttons do, so a long file name
            // can never squeeze "Open" onto two lines.
            .layoutPriority(1)
        }
        .padding(DesignSystem.Spacing.m)
        .background(
            RoundedRectangle(cornerRadius: DesignSystem.Radius.medium, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
    }
}

/// Payload used by `ToolSuccessView` to render its title, summary,
/// and per-document cards.
struct ToolSuccessResult {
    let title: String
    let summary: String
    let documents: [Document]
    /// Which free-tier allowance this result consumes. `nil` for free tools
    /// (New Blank PDF, Images to PDF).
    var meteredFeature: ProFeature? = .tool
}
