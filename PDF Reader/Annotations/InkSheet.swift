import SwiftUI
import PencilKit
import PDFKit
import UIKit

/// Full-screen ink editor for a single PDF page.
///
/// Renders the target page as a background image and overlays a
/// `PKCanvasView` of the same dimensions so the user can ink directly over
/// the page content. On commit, the ink-only drawing (transparent background)
/// is handed back as a `UIImage`, with the part of the upright page it covers
/// as fractions of the page (top-left origin), for the host to stamp.
struct InkSheet: View {
    let document: Document
    let pageIndex: Int
    let onCommit: (UIImage, CGRect) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var canvasView = PKCanvasView()
    @State private var pageImage: UIImage?
    @State private var pageSize: CGSize = .zero
    @State private var loadFailed = false

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let fit = aspectFit(pageSize, in: proxy.size)
                ZStack {
                    Color.clear
                    if let pageImage {
                        Image(uiImage: pageImage)
                            .resizable()
                            .frame(width: fit.width, height: fit.height)
                        InkCanvasView(canvasView: $canvasView)
                            .frame(width: fit.width, height: fit.height)
                    } else if loadFailed {
                        ContentUnavailableView(
                            "Couldn't Prepare This Page",
                            systemImage: "exclamationmark.triangle",
                            description: Text("The page couldn't be loaded for drawing. Close and try again.")
                        )
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(.background.secondary)
            .navigationTitle("Ink Page \(pageIndex + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        canvasView.resignFirstResponder()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // PencilKit's tool picker owns pens, pressure, colours,
                    // ruler and eraser, and honours the Apple Pencil
                    // double-tap and squeeze preferences. We only add Clear.
                    Button {
                        canvasView.drawing = PKDrawing()
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { commitAndDismiss() }
                        .compatGlassButtonStyle(prominent: true)
                        .disabled(pageImage == nil)
                }
            }
            .task { await renderPage() }
        }
        .trackScreen(.ink)
    }

    /// Renders the page off the main thread, upright and capped in size, so
    /// a poster-sized page can't allocate a huge bitmap.
    private func renderPage() async {
        let url = document.fileURL
        let index = pageIndex
        let result: (CGSize, UIImage)? = await Task.detached(priority: .userInitiated) {
            guard
                let pdf = PDFDocument.opened(at: url),
                let page = pdf.page(at: index),
                let image = page.renderedImage(maxPixelEdge: 2048, scale: 2, box: .cropBox)
            else { return nil }
            return (page.displaySize(for: .cropBox), image)
        }.value
        guard !Task.isCancelled else { return }
        guard let result else {
            loadFailed = true
            return
        }
        pageSize = result.0
        pageImage = result.1
    }

    private func commitAndDismiss() {
        let canvasBounds = canvasView.bounds
        let drawingBounds = canvasView.drawing.bounds.intersection(canvasBounds)
        guard
            !drawingBounds.isNull,
            !drawingBounds.isEmpty,
            canvasBounds.width > 0,
            canvasBounds.height > 0
        else {
            canvasView.resignFirstResponder()
            dismiss()
            return
        }
        // Render with light-mode traits. PencilKit adapts ink to the current
        // appearance, so in Dark Mode a black stroke was exported as white:
        // stamped onto a white page it showed up as a pale smear.
        var image = UIImage()
        let drawing = canvasView.drawing
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: drawingBounds, scale: 3.0)
        }
        let normalized = CGRect(
            x: drawingBounds.minX / canvasBounds.width,
            y: drawingBounds.minY / canvasBounds.height,
            width: drawingBounds.width / canvasBounds.width,
            height: drawingBounds.height / canvasBounds.height
        )
        // Let go of the tool picker before the sheet animates away, so no
        // part of it is left drawn over the Reader's toolbar.
        canvasView.resignFirstResponder()
        onCommit(image, normalized)
        dismiss()
    }

    private func aspectFit(_ source: CGSize, in container: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return container }
        let ratio = min(container.width / source.width, container.height / source.height)
        return CGSize(width: source.width * ratio, height: source.height * ratio)
    }
}

private struct InkCanvasView: UIViewRepresentable {
    @Binding var canvasView: PKCanvasView

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PKCanvasView {
        // `.default` follows the system "Only Draw with Apple Pencil" setting:
        // finger drawing on iPhone, palm rejection and Pencil-only on iPad
        // when the user has asked for it.
        canvasView.drawingPolicy = .default
        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        // The canvas sits on a rendered page, which is white in every
        // appearance. Pin it to light so strokes look on screen the way they
        // will be stamped, and start with black ink rather than `.label`
        // (white in Dark Mode).
        canvasView.overrideUserInterfaceStyle = .light
        canvasView.tool = PKInkingTool(.pen, color: .black, width: 3)

        let picker = PKToolPicker()
        picker.colorUserInterfaceStyle = .light
        picker.setVisible(true, forFirstResponder: canvasView)
        picker.addObserver(canvasView)
        context.coordinator.picker = picker
        DispatchQueue.main.async {
            canvasView.becomeFirstResponder()
        }
        return canvasView
    }

    func updateUIView(_ uiView: PKCanvasView, context: Context) {}

    static func dismantleUIView(_ uiView: PKCanvasView, coordinator: Coordinator) {
        coordinator.picker?.setVisible(false, forFirstResponder: uiView)
        coordinator.picker?.removeObserver(uiView)
        uiView.resignFirstResponder()
    }

    final class Coordinator {
        var picker: PKToolPicker?
    }
}
