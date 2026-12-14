import SwiftUI

/// Fallback root view shown when `ModelContainer` initialization fails at
/// launch. Replaces what used to be a `fatalError` so the user sees a
/// recovery message instead of a crash.
struct BootErrorView: View {
    let message: String
    var onRetry: () -> Void = {}
    var onReset: () -> Void = {}

    @State private var confirmingReset = false

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't Start PDF AI", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } description: {
            VStack(spacing: DesignSystem.Spacing.s) {
                Text(message)
                Text("Try again, or reset the library database. Resetting keeps your PDFs and adds them back to the Library.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        } actions: {
            VStack(spacing: DesignSystem.Spacing.s) {
                Button("Try Again", action: onRetry)
                    .compatGlassButtonStyle(prominent: true)
                Button("Reset Library Database", role: .destructive) {
                    confirmingReset = true
                }
                .compatGlassButtonStyle()
            }
        }
        .padding(DesignSystem.Spacing.xl)
        .confirmationDialog(
            "Reset the library database?",
            isPresented: $confirmingReset,
            titleVisibility: .visible
        ) {
            Button("Reset Library Database", role: .destructive, action: onReset)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Folders, tags, bookmarks and reading positions on this device are removed. Your PDFs are kept.")
        }
    }
}

#Preview {
    BootErrorView(message: "Failed to open the document database.")
}
