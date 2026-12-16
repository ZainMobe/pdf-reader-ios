import SwiftUI
import UIKit

struct InteractivePopBlocker: UIViewRepresentable {
    let isBlocked: Bool
    var onTouchOutsidePage: ((UIView?) -> Void)? = nil

    func makeUIView(context: Context) -> BlockerView {
        let view = BlockerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: BlockerView, context: Context) {
        view.isBlocked = isBlocked
        view.onTouch = onTouchOutsidePage
    }

    static func dismantleUIView(_ view: BlockerView, coordinator: ()) {
        view.isBlocked = false
    }

    final class BlockerView: UIView {
        var isBlocked = false {
            didSet { apply() }
        }
        var onTouch: ((UIView?) -> Void)?
        private weak var navigationController: UINavigationController?
        private weak var observedWindow: UIWindow?
        private var observer: TouchDownObserver?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                setContentPop(enabled: true)
                stopObservingTouches()
            } else {
                navigationController = sequence(first: self as UIResponder, next: \.next)
                    .lazy
                    .compactMap { ($0 as? UIViewController)?.navigationController }
                    .first
                observeTouches()
                apply()
            }
        }

        private func observeTouches() {
            guard let window, window !== observedWindow else { return }
            stopObservingTouches()
            let observer = TouchDownObserver { [weak self] view in self?.onTouch?(view) }
            window.addGestureRecognizer(observer)
            self.observer = observer
            observedWindow = window
        }

        private func stopObservingTouches() {
            if let observer { observedWindow?.removeGestureRecognizer(observer) }
            observer = nil
            observedWindow = nil
        }

        private func apply() {
            setContentPop(enabled: !isBlocked || window == nil)
        }

        private func setContentPop(enabled: Bool) {
            guard #available(iOS 26, *) else { return }
            navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = enabled
        }
    }
}

final class TouchDownObserver: UIGestureRecognizer {
    private let onTouch: (UIView?) -> Void

    init(onTouch: @escaping (UIView?) -> Void) {
        self.onTouch = onTouch
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch(touches.first?.view)
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
