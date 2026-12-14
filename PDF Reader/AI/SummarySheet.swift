import SwiftUI
import UIKit

/// Sheet that streams an AI-generated summary of a `Document`.
struct SummarySheet: View {
    let document: Document
    @State private var summarizer = DocumentSummarizer()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(DesignSystem.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("AI Summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    AIBackendChip()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // Once the summary is final, let the user take it with them.
                    if case .done(let text) = summarizer.state, !text.isEmpty {
                        Menu {
                            Button {
                                UIPasteboard.general.string = text
                                AppAnalytics.log(.aiResultAction, [.aiAction: AnalyticsAIAction.summarize.rawValue, .action: "copy"])
                                Haptics.success()
                            } label: {
                                Label("Copy Summary", systemImage: "doc.on.doc")
                            }
                            ShareLink(item: text, subject: Text("Summary of \(document.title)")) {
                                Label("Share…", systemImage: "square.and.arrow.up")
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Copy or share summary")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                summarizer.summarize(document)
            }
            .onDisappear {
                summarizer.cancel()
            }
        }
        .trackScreen(.aiSummary)
    }

    @ViewBuilder
    private var content: some View {
        switch summarizer.state {
        case .idle, .loading:
            ProgressView("Reading document…")
                .frame(maxWidth: .infinity)
                .padding(.top, DesignSystem.Spacing.xxl)
        case .condensing(let part, let total):
            ProgressView("Reading part \(part) of \(total)…")
                .frame(maxWidth: .infinity)
                .padding(.top, DesignSystem.Spacing.xxl)
        case .streaming(let text), .done(let text):
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.m) {
                if summarizer.coversPartOfDocument {
                    Label("Summary based on part of the document", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                // Rendered, not raw: the model answers in Markdown.
                MarkdownText(text: text)
            }
        case .failed(let message):
            ContentUnavailableView(
                "Couldn't summarize",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        }
    }
}
