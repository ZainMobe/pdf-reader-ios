import SwiftUI
import UIKit

/// Sheet that renders structured data extracted from the document via
/// `DocumentExtractor`. Empty fields are hidden so the result reads cleanly.
struct ExtractSheet: View {
    let document: Document
    @State private var extractor = DocumentExtractor()
    @State private var copiedAll = false
    @Environment(\.dismiss) private var systemDismiss
    @Environment(\.aiPanelClose) private var panelClose

    private func dismiss() {
        if let panelClose { panelClose() } else { systemDismiss() }
    }

    var body: some View {
        AISheetScaffold(title: Text("Extracted Data"), onDone: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                    AIDocumentContext(document: document, caption: "Extracted from")
                    content
                }
                .padding(DesignSystem.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .motion(DesignSystem.Motion.content, value: phase)
            .task { extractor.extract(document) }
            .onDisappear { extractor.cancel() }
        } actions: {
                    if case .done(let data) = extractor.state {
                        Button {
                            copyAll(data)
                        } label: {
                            Label(
                                copiedAll ? "Copied" : "Copy All",
                                systemImage: copiedAll ? "checkmark" : "doc.on.doc"
                            )
                            .contentTransition(.symbolEffect(.replace))
                        }
                        .accessibilityLabel(copiedAll ? "Copied" : "Copy All")
                        ShareLink(item: formatted(data), subject: Text("Extracted from \(document.title)")) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Share extracted data")
                    }
        }
        .trackScreen(.aiExtract)
    }

    private var phase: Int {
        switch extractor.state {
        case .idle, .loading: 0
        case .done: 1
        case .failed: 2
        }
    }

    @ViewBuilder
    private var content: some View {
        switch extractor.state {
        case .idle, .loading:
            AIThinkingView(title: "Analyzing document…", lines: 8)
                .padding(.top, DesignSystem.Spacing.s)
        case .done(let data):
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.l) {
                Text(data.subject.isEmpty ? document.title : data.subject)
                    .font(.title2.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                if !data.amounts.isEmpty {
                    ExtractedSection(title: "Amounts", systemImage: "dollarsign", tint: .green, items: data.amounts)
                }
                if !data.dates.isEmpty {
                    ExtractedSection(title: "Dates", systemImage: "calendar", tint: .red, items: data.dates)
                }
                if !data.entities.isEmpty {
                    ExtractedSection(title: "People & Organizations", systemImage: "person.2.fill", tint: .blue, items: data.entities)
                }
                if !data.keyPoints.isEmpty {
                    ExtractedSection(title: "Key Points", systemImage: "list.bullet", tint: .orange, items: data.keyPoints)
                }
                if data.dates.isEmpty && data.entities.isEmpty && data.amounts.isEmpty && data.keyPoints.isEmpty {
                    Text("Nothing structured to extract.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                AIDisclaimer()
            }
            .transition(DesignSystem.Motion.stateTransition)
        case .failed(let message):
            AIFailureView(title: "Extraction failed", message: message) {
                extractor.extract(document)
            }
        }
    }

    private func copyAll(_ data: ExtractedData) {
        UIPasteboard.general.string = formatted(data)
        AppAnalytics.log(.aiResultAction, [.aiAction: AnalyticsAIAction.extract.rawValue, .action: "copy_all"])
        Haptics.success()
        withMotion(DesignSystem.Motion.snappy) { copiedAll = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withMotion(DesignSystem.Motion.snappy) { copiedAll = false }
        }
    }

    private func formatted(_ data: ExtractedData) -> String {
        var lines: [String] = []
        let subject = data.subject.isEmpty ? document.title : data.subject
        lines.append(subject)
        lines.append("")
        appendSection(&lines, title: "Dates", items: data.dates)
        appendSection(&lines, title: "People & Organizations", items: data.entities)
        appendSection(&lines, title: "Amounts", items: data.amounts)
        appendSection(&lines, title: "Key Points", items: data.keyPoints)
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func appendSection(_ lines: inout [String], title: String, items: [String]) {
        guard !items.isEmpty else { return }
        lines.append(title)
        for item in items {
            lines.append("• \(item)")
        }
        lines.append("")
    }
}

private struct ExtractedSection: View {
    let title: LocalizedStringKey
    let systemImage: String
    let tint: Color
    let items: [String]

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignSystem.Spacing.m) {
                IconTile(systemImage: systemImage, tint: tint, size: 28)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    copy()
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(copied ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel(copied ? Text("Copied") : Text("Copy \(Text(title))"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Divider().padding(.leading, 14)
                Text(item)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func copy() {
        UIPasteboard.general.string = items.map { "• \($0)" }.joined(separator: "\n")
        AppAnalytics.log(.aiResultAction, [.aiAction: AnalyticsAIAction.extract.rawValue, .action: "copy_section"])
        Haptics.selection()
        withMotion(DesignSystem.Motion.snappy) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withMotion(DesignSystem.Motion.snappy) { copied = false }
        }
    }
}
