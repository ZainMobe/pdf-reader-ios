import SwiftUI
import VisionKit
import AVFoundation
import UIKit

enum ScanResultHandler {
    case images((Result<[UIImage], any Error>) -> Void)
    case files((Result<ScannedPages, any Error>) -> Void)

    func deliverCancel() {
        switch self {
        case .images(let done): done(.success([]))
        case .files(let done):
            let unused = FileManager.default.temporaryDirectory.appending(path: "scan-\(UUID().uuidString)", directoryHint: .isDirectory)
            done(.success(ScannedPages(directory: unused, pageURLs: [])))
        }
    }

    func deliverFailure(_ error: any Error) {
        switch self {
        case .images(let done): done(.failure(error))
        case .files(let done): done(.failure(error))
        }
    }
}

/// SwiftUI wrapper for `VNDocumentCameraViewController`.
///
/// With `.files`, every captured page is written to a temporary JPEG as soon
/// as the scanner returns and the bitmap is released, so OCR and rendering
/// can read one page at a time. `.images` returns the captured `UIImage`s.
/// Cancel returns an empty result. Prefer presenting `ScannerLauncher`
/// rather than this view directly — `ScannerLauncher` probes camera
/// permission first and shows a graceful "open Settings" state when access
/// is denied.
struct DocumentScannerView: UIViewControllerRepresentable {
    let handler: ScanResultHandler

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(handler: handler)
    }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let handler: ScanResultHandler

        init(handler: ScanResultHandler) {
            self.handler = handler
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            switch handler {
            case .images(let done):
                var images: [UIImage] = []
                for index in 0..<scan.pageCount {
                    images.append(scan.imageOfPage(at: index))
                }
                done(.success(images))
                controller.dismiss(animated: true)
            case .files(let done):
                let pageCount = scan.pageCount
                let directory = ScannedPages.makeDirectory()
                Task { @MainActor in
                    var urls: [URL] = []
                    for index in 0..<pageCount {
                        let image = scan.imageOfPage(at: index)
                        let url = await Task.detached(priority: .userInitiated) {
                            ScannedPages.writePage(image, index: index, in: directory)
                        }.value
                        if let url { urls.append(url) }
                    }
                    done(.success(ScannedPages(directory: directory, pageURLs: urls)))
                    controller.dismiss(animated: true)
                }
            }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            handler.deliverCancel()
            controller.dismiss(animated: true)
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: any Error
        ) {
            handler.deliverFailure(error)
            controller.dismiss(animated: true)
        }
    }
}

/// Probes camera permission before presenting the scanner. If permission was
/// denied or restricted, shows a recovery screen with a deep-link to Settings.
struct ScannerLauncher: View {
    private let handler: ScanResultHandler

    init(onCompletion: @escaping (Result<[UIImage], any Error>) -> Void) {
        handler = .images(onCompletion)
    }

    init(onPages: @escaping (Result<ScannedPages, any Error>) -> Void) {
        handler = .files(onPages)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var status: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        Group {
            switch status {
            case .authorized:
                DocumentScannerView(handler: wrappedHandler)
                    .ignoresSafeArea()
            case .denied, .restricted:
                deniedState
            case .notDetermined:
                ProgressView()
                    .task { await requestAccess() }
            @unknown default:
                deniedState
            }
        }
        .trackScreen(.scanner)
    }

    private var wrappedHandler: ScanResultHandler {
        let dismiss = dismiss
        switch handler {
        case .images(let done):
            return .images { result in
                if case .success(let pages) = result, pages.isEmpty {
                    AppAnalytics.log(.scanFailed, [.errorType: "cancelled"])
                }
                done(result)
                dismiss()
            }
        case .files(let done):
            return .files { result in
                if case .success(let pages) = result, pages.isEmpty {
                    AppAnalytics.log(.scanFailed, [.errorType: "cancelled"])
                }
                done(result)
                dismiss()
            }
        }
    }

    private var deniedState: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: DesignSystem.Spacing.l) {
                ContentUnavailableView {
                    Label("Camera Access Needed", systemImage: "camera.fill")
                } description: {
                    Text("PDF AI needs camera access to scan paper documents. Turn it on in Settings to continue.")
                }
                HStack(spacing: DesignSystem.Spacing.s) {
                    Button("Cancel") { dismiss() }
                        .compatGlassButtonStyle()
                    Button("Open Settings") { openSettings() }
                        .compatGlassButtonStyle(prominent: true)
                }
            }
            .padding(DesignSystem.Spacing.xl)
        }
    }

    private func requestAccess() async {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        AppAnalytics.settingChanged("camera_permission", granted ? "granted" : "denied")
        status = granted ? .authorized : .denied
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
