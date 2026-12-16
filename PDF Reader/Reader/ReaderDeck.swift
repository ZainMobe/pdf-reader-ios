import SwiftUI

struct ReaderDeck: View {
    enum Mode: String, CaseIterable, Identifiable {
        case tools
        case reading

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .tools: "Tools"
            case .reading: "Reading"
            }
        }
    }

    struct Action: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let systemImage: String
        let tint: Color
        let perform: () -> Void
    }

    let actions: [Action]
    let pageIndex: Int
    let pageCount: Int
    let isListening: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onToggleListen: () -> Void
    let onZoomOut: () -> Void
    let onZoomIn: () -> Void

    @SceneStorage("reader.deck.mode") private var mode: Mode = .tools
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: DesignSystem.Spacing.m)]

    var body: some View {
        VStack(spacing: DesignSystem.Spacing.m) {
            Picker("Panel", selection: $mode) {
                ForEach(Mode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)

            ZStack(alignment: .top) {
                switch mode {
                case .tools:
                    toolsGrid
                        .transition(.opacity.combined(with: .offset(x: -24)))
                case .reading:
                    readingControls
                        .transition(.opacity.combined(with: .offset(x: 24)))
                }
            }
            .animation(reduceMotion ? nil : DesignSystem.Motion.snappy, value: mode)
        }
        .padding(.horizontal, DesignSystem.Spacing.l)
        .padding(.top, DesignSystem.Spacing.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .secondarySystemBackground))
    }

    private var toolsGrid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: DesignSystem.Spacing.m) {
                ForEach(actions) { action in
                    Button {
                        Haptics.selection()
                        action.perform()
                    } label: {
                        VStack(spacing: DesignSystem.Spacing.s) {
                            IconTile(systemImage: action.systemImage, tint: action.tint, size: 40)
                            Text(action.title)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                        }
                        .frame(maxWidth: .infinity, minHeight: 96)
                        .padding(.vertical, DesignSystem.Spacing.s)
                        .background(
                            RoundedRectangle(cornerRadius: DesignSystem.Radius.medium, style: .continuous)
                                .fill(Color(uiColor: .systemBackground))
                        )
                    }
                    .buttonStyle(.pressable)
                }
            }
            .padding(.bottom, DesignSystem.Spacing.l)
        }
        .scrollIndicators(.hidden)
    }

    private var readingControls: some View {
        VStack(spacing: DesignSystem.Spacing.l) {
            HStack(spacing: DesignSystem.Spacing.m) {
                bigButton("Previous", systemImage: "chevron.left", isEnabled: pageIndex > 0, action: onPrevious)
                VStack(spacing: 2) {
                    Text("\(pageIndex + 1)")
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("of \(max(pageCount, 1))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(minWidth: 96)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("Page \(pageIndex + 1) of \(max(pageCount, 1))"))
                bigButton("Next", systemImage: "chevron.right", isEnabled: pageIndex + 1 < pageCount, action: onNext)
            }
            HStack(spacing: DesignSystem.Spacing.m) {
                bigButton(
                    isListening ? "Stop" : "Listen",
                    systemImage: isListening ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    prominent: isListening,
                    action: onToggleListen
                )
                bigButton("Zoom Out", systemImage: "minus.magnifyingglass", action: onZoomOut)
                bigButton("Zoom In", systemImage: "plus.magnifyingglass", action: onZoomIn)
            }
            Spacer(minLength: 0)
        }
        .animation(DesignSystem.Motion.snappy, value: pageIndex)
    }

    private func bigButton(
        _ title: LocalizedStringKey,
        systemImage: String,
        isEnabled: Bool = true,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.impact(.light)
            action()
        } label: {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 64)
                .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                .background(
                    RoundedRectangle(cornerRadius: DesignSystem.Radius.medium, style: .continuous)
                        .fill(prominent ? AnyShapeStyle(Color.brandFill) : AnyShapeStyle(Color(uiColor: .systemBackground)))
                )
        }
        .buttonStyle(.pressable)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
    }
}
