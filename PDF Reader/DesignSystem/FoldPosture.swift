import SwiftUI
import UIKit

enum FoldPosture: Equatable {
    case flat
    case book
    case tabletop
}

@MainActor
@Observable
final class FoldState {
    static let shared = FoldState()

    private(set) var isHalfOpen = false

    #if DEBUG
    var forcedHalfOpen: Bool? = UserDefaults.standard.object(forKey: "foldHalfOpen") as? Bool
    #endif

    var effectiveHalfOpen: Bool {
        #if DEBUG
        if let forcedHalfOpen { return forcedHalfOpen }
        #endif
        return isHalfOpen
    }

    fileprivate func update(isHalfOpen: Bool) {
        guard self.isHalfOpen != isHalfOpen else { return }
        self.isHalfOpen = isHalfOpen
    }
}

struct FoldGeometry: Equatable {
    var frameInWindow: CGRect = .zero
    var windowBounds: CGRect = .zero
    var fillsScreen = false

    static let gutter: CGFloat = 14
    private static let minimumSide: CGFloat = 160

    func posture(isHalfOpen: Bool) -> FoldPosture {
        guard isHalfOpen, fillsScreen, windowBounds.width > 0 else { return .flat }
        if windowBounds.width > windowBounds.height {
            let x = localFoldX
            return x > Self.minimumSide && x < frameInWindow.width - Self.minimumSide ? .book : .flat
        }
        let y = localFoldY
        return y > Self.minimumSide && y < frameInWindow.height - Self.minimumSide ? .tabletop : .flat
    }

    func isClose(to other: FoldGeometry) -> Bool {
        fillsScreen == other.fillsScreen
            && windowBounds.size == other.windowBounds.size
            && abs(frameInWindow.minX - other.frameInWindow.minX) < 1
            && abs(frameInWindow.minY - other.frameInWindow.minY) < 1
            && abs(frameInWindow.width - other.frameInWindow.width) < 1
            && abs(frameInWindow.height - other.frameInWindow.height) < 1
    }

    var localFoldX: CGFloat { windowBounds.midX - frameInWindow.minX }
    var localFoldY: CGFloat { windowBounds.midY - frameInWindow.minY }
}

struct FoldGeometryReader: UIViewRepresentable {
    let onChange: (FoldGeometry) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
        view.report()
    }

    final class ProbeView: UIView {
        var onChange: ((FoldGeometry) -> Void)?
        private var last = FoldGeometry()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        func report() {
            guard let window else { return }
            var geometry = FoldGeometry()
            geometry.frameInWindow = convert(bounds, to: window)
            geometry.windowBounds = window.bounds
            if let screen = window.windowScene?.screen {
                geometry.fillsScreen = abs(window.bounds.width - screen.bounds.width) < 1
                    && abs(window.bounds.height - screen.bounds.height) < 1
            }
            guard !geometry.isClose(to: last) else { return }
            last = geometry
            let callback = onChange
            DispatchQueue.main.async { callback?(geometry) }
        }
    }
}

struct HingeObserver: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        if #available(iOS 27.1, *) {
            let interaction = UIHingeInteraction { _, update in
                FoldState.shared.update(isHalfOpen: update.hinge?.status == .partiallyOpen)
            }
            view.addInteraction(interaction)
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

extension View {
    func observesHinge() -> some View {
        background(HingeObserver().frame(width: 0, height: 0))
    }

    func readFoldGeometry(_ geometry: Binding<FoldGeometry>) -> some View {
        background(FoldGeometryReader { geometry.wrappedValue = $0 })
    }
}

struct TabletopSplit<Top: View, Bottom: View, Flat: View>: View {
    @ViewBuilder var top: Top
    @ViewBuilder var bottom: Bottom
    @ViewBuilder var flat: Flat

    @State private var geometry = FoldGeometry()
    @State private var keyboardVisible = false
    private var fold: FoldState { FoldState.shared }

    private var isTabletop: Bool {
        geometry.posture(isHalfOpen: fold.effectiveHalfOpen) == .tabletop
    }

    var body: some View {
        Group {
            if isTabletop {
                let foldY = geometry.localFoldY
                VStack(spacing: 0) {
                    top
                        .frame(maxWidth: .infinity)
                        .frame(height: max(0, foldY - FoldGeometry.gutter))
                        .clipped()
                    Color.clear.frame(height: FoldGeometry.gutter * 2)
                    bottom
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                flat
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .readFoldGeometry(Binding(
            get: { geometry },
            set: { if !keyboardVisible { geometry = $0 } }
        ))
        .ignoresSafeArea(.keyboard, edges: isTabletop ? .bottom : [])
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardVisible = false
        }
    }
}
