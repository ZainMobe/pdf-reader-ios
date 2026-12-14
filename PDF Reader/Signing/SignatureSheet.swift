import SwiftUI
import SwiftData
import PencilKit
import PhotosUI
import UIKit

/// Sheet for picking an existing signature or creating a new one via three
/// methods — draw, type, or import from Photos. On selection, the chosen
/// signature image is handed back via `onSelect` and the sheet dismisses.
struct SignatureSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \SignatureAsset.createdAt, order: .reverse) private var signatures: [SignatureAsset]

    let onSelect: (UIImage) -> Void
    /// When true, the sheet skips the saved-signature list and opens
    /// straight to the creation surface. Used from the Signature Manager
    /// where the user is already looking at saved signatures and the
    /// `+` button is unambiguously "make a new one".
    var forceCreation: Bool = false

    @State private var isCreating = false
    @State private var creationMode: CreationMode = .draw
    @State private var canvasView = PKCanvasView()
    @State private var drawingIsEmpty = true
    @State private var typedText: String = ""
    @State private var typedFont: String = SignatureSheet.cursiveFonts[0]
    @State private var pickedItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?

    enum CreationMode: String, CaseIterable, Identifiable {
        case draw, type, importPhoto
        var id: Self { self }
        var title: String {
            switch self {
            case .draw: "Draw"
            case .type: "Type"
            case .importPhoto: "Import"
            }
        }
    }

    static let cursiveFonts = [
        "SnellRoundhand",
        "SnellRoundhand-Bold",
        "Savoye-LET",
        "Apple-Chancery",
        "Zapfino",
    ]

    var body: some View {
        NavigationStack {
            Group {
                if showingCreation {
                    creationSurface
                } else {
                    savedList
                }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(canGoBack ? "Back" : "Cancel") {
                        if canGoBack {
                            isCreating = false
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if showingCreation {
                        Button("Save & Place") { saveAndPlace() }
                            .compatGlassButtonStyle(prominent: true)
                            .disabled(!canCommit)
                    } else {
                        Button {
                            isCreating = true
                        } label: {
                            Label("New", systemImage: "plus")
                        }
                    }
                }
            }
        }
        .trackScreen(.signaturePicker)
    }

    private var navigationTitle: String {
        if showingCreation { return "New Signature" }
        return "Sign Document"
    }

    /// Show the creation form when we've been forced into it, when the user
    /// tapped "+ New", or when there are no saved signatures yet.
    private var showingCreation: Bool {
        forceCreation || isCreating || signatures.isEmpty
    }

    /// Only offer "Back" when there's a saved list to fall back to.
    private var canGoBack: Bool {
        isCreating && !signatures.isEmpty && !forceCreation
    }

    /// Initial creation flag respects the forceCreation flag.
    private var initialIsCreating: Bool { forceCreation }

    // MARK: - Saved list

    private var savedList: some View {
        List {
            ForEach(signatures) { sig in
                Button {
                    place(sig)
                } label: {
                    HStack(spacing: DesignSystem.Spacing.m) {
                        if let image = UIImage(data: sig.imageData) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(height: 40)
                                .padding(DesignSystem.Spacing.xs)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: DesignSystem.Radius.small))
                        }
                        VStack(alignment: .leading) {
                            Text(sig.name)
                                .font(.headline)
                            Text(sig.createdAt, style: .date)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                for index in offsets {
                    modelContext.delete(signatures[index])
                }
            }
        }
    }

    // MARK: - Creation

    private var creationSurface: some View {
        VStack(spacing: DesignSystem.Spacing.m) {
            Picker("Mode", selection: $creationMode) {
                ForEach(CreationMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            switch creationMode {
            case .draw: drawingSurface
            case .type: typingSurface
            case .importPhoto: importSurface
            }
        }
        .padding(DesignSystem.Spacing.l)
    }

    private var drawingSurface: some View {
        VStack(spacing: DesignSystem.Spacing.m) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignSystem.Radius.medium)
                    .fill(Color.white)
                SignatureCanvasView(canvasView: $canvasView) { drawing in
                    drawingIsEmpty = drawing.bounds.isEmpty
                }
                .padding(DesignSystem.Spacing.m)
                if drawingIsEmpty {
                    Text("Sign here")
                        .font(.title3)
                        .foregroundStyle(Color.gray)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: 320)

            HStack(spacing: DesignSystem.Spacing.m) {
                Button("Clear") {
                    canvasView.drawing = PKDrawing()
                    drawingIsEmpty = true
                }
                Button {
                    canvasView.undoManager?.undo()
                    drawingIsEmpty = canvasView.drawing.bounds.isEmpty
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                Spacer()
            }
        }
    }

    private var typingSurface: some View {
        VStack(spacing: DesignSystem.Spacing.l) {
            TextField("Your name", text: $typedText)
                .textFieldStyle(.roundedBorder)
                .font(.title2)

            ZStack {
                RoundedRectangle(cornerRadius: DesignSystem.Radius.medium)
                    .fill(Color.white)
                if typedText.isEmpty {
                    Text("Preview")
                        .foregroundStyle(Color.gray)
                } else {
                    Text(typedText)
                        .font(Font.custom(typedFont, size: 48))
                        .foregroundStyle(Color.black)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 160)

            Picker("Font", selection: $typedFont) {
                ForEach(Self.cursiveFonts, id: \.self) { font in
                    Text(font.replacingOccurrences(of: "-", with: " "))
                        .font(Font.custom(font, size: 18))
                        .tag(font)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private var importSurface: some View {
        VStack(spacing: DesignSystem.Spacing.l) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignSystem.Radius.medium)
                    .fill(Color.white)
                if let pickedImage {
                    Image(uiImage: pickedImage)
                        .resizable()
                        .scaledToFit()
                        .padding(DesignSystem.Spacing.m)
                } else {
                    VStack(spacing: DesignSystem.Spacing.s) {
                        Image(systemName: "photo")
                            .font(.largeTitle)
                            .foregroundStyle(Color.gray)
                        Text("Pick a photo of your signature")
                            .font(.subheadline)
                            .foregroundStyle(Color.gray)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: 320)

            PhotosPicker(
                selection: $pickedItem,
                matching: .images,
                photoLibrary: .shared()
            ) {
                Label(pickedImage == nil ? "Choose Photo" : "Replace Photo", systemImage: "photo.badge.plus")
            }
            .compatGlassButtonStyle()
            .onChange(of: pickedItem) { _, newItem in
                Task { await loadPickedImage(newItem) }
            }
        }
    }

    // MARK: - Commit

    private var canCommit: Bool {
        switch creationMode {
        case .draw: !drawingIsEmpty
        case .type: !typedText.trimmingCharacters(in: .whitespaces).isEmpty
        case .importPhoto: pickedImage != nil
        }
    }

    private func saveAndPlace() {
        guard let image = currentImage() else {
            dismiss()
            return
        }
        let asset = SignatureAsset(
            name: defaultName(),
            imageData: image.pngData() ?? Data()
        )
        modelContext.insert(asset)
        AppAnalytics.log(.signatureCreated, [.option: creationMode.rawValue])
        AppAnalytics.setUserProperty(.hasSignature, "true")
        onSelect(image)
        dismiss()
    }

    private func place(_ asset: SignatureAsset) {
        guard let image = UIImage(data: asset.imageData) else { return }
        AppAnalytics.log(.signatureCreated, [.option: "reuse_saved"])
        onSelect(image)
        dismiss()
    }

    private func currentImage() -> UIImage? {
        switch creationMode {
        case .draw:
            let drawing = canvasView.drawing
            let drawingBounds = drawing.bounds
            guard !drawingBounds.isEmpty else { return nil }
            var image: UIImage?
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                image = drawing.image(from: drawingBounds, scale: 3.0)
            }
            return image
        case .type:
            return renderTypedSignature()
        case .importPhoto:
            return pickedImage
        }
    }

    private func renderTypedSignature() -> UIImage? {
        let trimmed = typedText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let font = UIFont(name: typedFont, size: 96) ?? UIFont.systemFont(ofSize: 96, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor.black,
        ]
        let attributed = NSAttributedString(string: trimmed, attributes: attrs)
        let textSize = attributed.size()
        let padding: CGFloat = 24
        let renderSize = CGSize(
            width: ceil(textSize.width) + padding * 2,
            height: ceil(textSize.height) + padding * 2
        )
        let renderer = UIGraphicsImageRenderer(size: renderSize)
        return renderer.image { _ in
            attributed.draw(at: CGPoint(x: padding, y: padding))
        }
    }

    private func defaultName() -> String {
        switch creationMode {
        case .draw: String(localized: "Drawn Signature \(signatures.count + 1)")
        case .type: typedText.trimmingCharacters(in: .whitespaces)
        case .importPhoto: String(localized: "Imported Signature \(signatures.count + 1)")
        }
    }

    private func loadPickedImage(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        if let data = try? await item.loadTransferable(type: Data.self),
           let image = UIImage(data: data) {
            let prepared = await Task.detached(priority: .userInitiated) {
                Self.preparedImportedSignature(image)
            }.value
            pickedImage = prepared ?? image
        }
    }

    nonisolated private static func preparedImportedSignature(_ image: UIImage) -> UIImage? {
        let maxEdge: CGFloat = 1200
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let factor = min(1, maxEdge / max(pixelSize.width, pixelSize.height))
        let width = max(1, Int((pixelSize.width * factor).rounded()))
        let height = max(1, Int((pixelSize.height * factor).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsPopContext()

        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let clear = 225
        let soft = 175
        for index in 0..<(width * height) {
            let offset = index * 4
            let red = Int(pixels[offset])
            let green = Int(pixels[offset + 1])
            let blue = Int(pixels[offset + 2])
            let luminance = (red * 299 + green * 587 + blue * 114) / 1000
            if luminance >= clear {
                pixels[offset] = 0
                pixels[offset + 1] = 0
                pixels[offset + 2] = 0
                pixels[offset + 3] = 0
            } else if luminance > soft {
                let alpha = (clear - luminance) * 255 / (clear - soft)
                pixels[offset] = UInt8(red * alpha / 255)
                pixels[offset + 1] = UInt8(green * alpha / 255)
                pixels[offset + 2] = UInt8(blue * alpha / 255)
                pixels[offset + 3] = UInt8(alpha * Int(pixels[offset + 3]) / 255)
            }
        }
        guard let cgImage = context.makeImage() else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
