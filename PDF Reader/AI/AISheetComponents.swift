import SwiftUI

struct AIDocumentContext: View {
    let document: Document
    let caption: LocalizedStringKey

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            DocumentThumbnailView(
                documentID: document.id,
                documentURL: document.fileURL,
                thumbnailData: document.thumbnailData,
                placeholderIconSize: 12,
                fillsFrame: true
            )
            .frame(width: 34, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(caption)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .textCase(.uppercase)
                Text(document.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(document.pageCountLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

struct AIThinkingView: View {
    let title: LocalizedStringKey
    var lines: Int = 6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
            HStack(spacing: DesignSystem.Spacing.s) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tint)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<lines, id: \.self) { index in
                    Capsule()
                        .fill(.quaternary)
                        .frame(height: 12)
                        .frame(maxWidth: index == lines - 1 ? 180 : (index % 3 == 2 ? 280 : .infinity), alignment: .leading)
                }
            }
            .opacity(phase ? 0.45 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: phase)
            .onAppear { phase = true }
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .transition(DesignSystem.Motion.stateTransition)
    }
}

struct AIDisclaimer: View {
    var body: some View {
        Label {
            Text("AI can make mistakes. Check important details against the document.")
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }
}

struct AIFailureView: View {
    let title: LocalizedStringKey
    let message: String
    let onRetry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button {
                Haptics.impact(.light)
                onRetry()
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
            }
            .compatGlassButtonStyle(prominent: true)
        }
        .padding(.top, DesignSystem.Spacing.xl)
        .transition(DesignSystem.Motion.stateTransition)
    }
}

struct AIResultActionBar: View {
    let text: String
    let shareSubject: String
    var onCopy: () -> Void = {}

    @State private var copied = false

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            Button {
                UIPasteboard.general.string = text
                onCopy()
                Haptics.success()
                withMotion(DesignSystem.Motion.snappy) { copied = true }
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    withMotion(DesignSystem.Motion.snappy) { copied = false }
                }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignSystem.Spacing.xs)
            }
            .compatGlassButtonStyle()
            ShareLink(item: text, subject: Text(shareSubject)) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, DesignSystem.Spacing.xs)
            }
            .compatGlassButtonStyle(prominent: true)
        }
        .font(.body.weight(.semibold))
        .padding(.horizontal, DesignSystem.Spacing.l)
        .padding(.top, DesignSystem.Spacing.s)
        .padding(.bottom, DesignSystem.Spacing.s)
        .transition(DesignSystem.Motion.riseTransition)
    }
}

extension EnvironmentValues {
    @Entry var aiPanelClose: (() -> Void)? = nil
}

struct IsolatedPanelHost<Content: View>: UIViewControllerRepresentable {
    let content: Content

    func makeUIViewController(context: Context) -> UIHostingController<Content> {
        let controller = UIHostingController(rootView: content)
        controller.view.backgroundColor = .systemBackground
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<Content>, context: Context) {
        controller.rootView = content
    }
}

struct AISheetScaffold<Content: View, Actions: View>: View {
    let title: Text
    let onDone: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions

    @Environment(\.aiPanelClose) private var panelClose

    var body: some View {
        if panelClose != nil {
            VStack(spacing: 0) {
                HStack(spacing: DesignSystem.Spacing.m) {
                    VStack(alignment: .leading, spacing: 1) {
                        title
                            .font(.headline)
                        Text.aiBackendSubtitle
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: DesignSystem.Spacing.s)
                    HStack(spacing: DesignSystem.Spacing.l) {
                        actions()
                    }
                    .labelStyle(.iconOnly)
                    .imageScale(.large)
                    Button(action: onDone) {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Color(uiColor: .tertiarySystemFill)))
                    }
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, DesignSystem.Spacing.l)
                .padding(.vertical, DesignSystem.Spacing.m)
                Divider()
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            NavigationStack {
                content()
                    .aiNavigationTitle(title)
                    .toolbar {
                        ToolbarItemGroup(placement: .topBarTrailing) {
                            actions()
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done", action: onDone)
                        }
                    }
            }
        }
    }
}

extension AISheetScaffold where Actions == EmptyView {
    init(title: Text, onDone: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, onDone: onDone, content: content, actions: { EmptyView() })
    }
}
