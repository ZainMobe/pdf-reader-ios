import SwiftUI

struct AINavigationTitle: ViewModifier {
    let title: Text
    let subtitle: Text

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
                .navigationBarTitleDisplayMode(.inline)
        } else {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            title
                                .font(.headline)
                            subtitle
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .accessibilityElement(children: .combine)
                    }
                }
        }
    }
}

extension View {
    func aiNavigationTitle(_ title: Text, subtitle: Text? = nil) -> some View {
        modifier(AINavigationTitle(title: title, subtitle: subtitle ?? .aiBackendSubtitle))
    }
}

extension Text {
    static var aiBackendSubtitle: Text {
        AIEngine.availability().backend == .cloud ? Text("Cloud AI") : Text("On-device AI")
    }
}
