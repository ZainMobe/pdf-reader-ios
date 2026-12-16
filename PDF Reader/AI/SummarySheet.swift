import SwiftUI
import UIKit

/// Sheet that streams an AI-generated summary of a `Document`.
struct SummarySheet: View {
    let document: Document
    @State private var summarizer = DocumentSummarizer()
    @Environment(\.dismiss) private var systemDismiss
    @Environment(\.aiPanelClose) private var panelClose

    private func dismiss() {
        if let panelClose { panelClose() } else { systemDismiss() }
    }

    var body: some View {
        AISheetScaffold(title: Text("AI Summary"), onDone: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                    AIDocumentContext(document: document, caption: "Summary")
                    Divider()
                    content
                }
                .padding(DesignSystem.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if case .done(let text) = summarizer.state, !text.isEmpty {
                    AIResultActionBar(text: text, shareSubject: String(localized: "Summary of \(document.title)")) {
                        AppAnalytics.log(.aiResultAction, [.aiAction: AnalyticsAIAction.summarize.rawValue, .action: "copy"])
                    }
                    .background(.bar)
                    .transition(DesignSystem.Motion.riseTransition)
                }
            }
            .motion(DesignSystem.Motion.content, value: phase)
            .task {
                summarizer.summarize(document)
            }
            .onDisappear {
                summarizer.cancel()
            }
        }
        .trackScreen(.aiSummary)
    }

    private var phase: Int {
        switch summarizer.state {
        case .idle, .loading: 0
        case .streaming: 1
        case .done: 2
        case .failed: 3
        }
    }

    @ViewBuilder
    private var content: some View {
        switch summarizer.state {
        case .idle, .loading:
            AIThinkingView(title: "Reading document…")
        case .streaming(let text), .done(let text):
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
                MarkdownText(text: text)
                if phase == 2 {
                    AIDisclaimer()
                }
            }
            .transition(DesignSystem.Motion.stateTransition)
        case .failed(let message):
            AIFailureView(title: "Couldn't summarize", message: message) {
                summarizer.summarize(document)
            }
        }
    }
}
