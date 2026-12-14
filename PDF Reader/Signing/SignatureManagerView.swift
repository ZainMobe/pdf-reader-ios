import SwiftUI
import SwiftData
import UIKit

/// Settings sub-screen for managing the user's library of saved signatures.
/// Add new signatures, rename, or delete; the result is shared by every
/// place that lists signatures (the Reader sign sheet, etc.).
struct SignatureManagerView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SignatureAsset.createdAt, order: .reverse) private var signatures: [SignatureAsset]

    @State private var showingNewSheet = false
    @State private var renamingAsset: SignatureAsset?
    @State private var renameText = ""
    @State private var deletingAsset: SignatureAsset?

    var body: some View {
        Group {
            if signatures.isEmpty {
                ContentUnavailableView {
                    Label("No Signatures", systemImage: "signature")
                } description: {
                    Text("Save signatures here so you can sign documents quickly without redrawing each time.")
                } actions: {
                    Button("Add Signature") { showingNewSheet = true }
                        .compatGlassButtonStyle(prominent: true)
                }
            } else {
                List {
                    ForEach(signatures) { signature in
                        SignatureRow(signature: signature)
                            .contextMenu {
                                Button {
                                    renamingAsset = signature
                                    renameText = signature.name
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    deletingAsset = signature
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                    .onDelete { offsets in
                        // Ask first: a swipe is too easy to do by accident
                        // for something that has to be redrawn by hand.
                        if let index = offsets.first, signatures.indices.contains(index) {
                            deletingAsset = signatures[index]
                        }
                    }
                }
            }
        }
        .navigationTitle("Signatures")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingNewSheet = true
                } label: {
                    Label("Add Signature", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showingNewSheet) {
            // forceCreation skips the saved-list view — the user is already
            // looking at saved signatures on this screen, so "+" should
            // land directly on the creation form.
            SignatureSheet(onSelect: { _ in }, forceCreation: true)
        }
        .confirmationDialog(
            "Delete this signature?",
            isPresented: Binding(
                get: { deletingAsset != nil },
                set: { if !$0 { deletingAsset = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Signature", role: .destructive) {
                if let asset = deletingAsset {
                    modelContext.delete(asset)
                    AppAnalytics.feature(.signatureManager, [.option: "delete"])
                }
                deletingAsset = nil
            }
            Button("Cancel", role: .cancel) { deletingAsset = nil }
        } message: {
            Text("Documents you have already signed keep their signature. This can't be undone.")
        }
        .alert(
            "Rename Signature",
            isPresented: Binding(
                get: { renamingAsset != nil },
                set: { if !$0 { renamingAsset = nil } }
            )
        ) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renamingAsset = nil }
            Button("Save") {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let asset = renamingAsset, !trimmed.isEmpty {
                    asset.name = trimmed
                }
                renamingAsset = nil
            }
        }
        .trackScreen(.signatureManager)
    }
}

private struct SignatureRow: View {
    let signature: SignatureAsset

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.m) {
            if let image = UIImage(data: signature.imageData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 40)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: DesignSystem.Radius.small))
            } else {
                RoundedRectangle(cornerRadius: DesignSystem.Radius.small)
                    .fill(.tertiary)
                    .frame(width: 80, height: 40)
                    .overlay {
                        Image(systemName: "signature")
                            .foregroundStyle(.secondary)
                    }
            }
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                Text(signature.name).font(.headline)
                Text(signature.createdAt, style: .date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}
