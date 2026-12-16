import SwiftUI
import UIKit

@MainActor
enum SearchReturnKey {
    private static var observer: NSObjectProtocol?

    static func keepSearchKeyEnabled() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UITextField.textDidBeginEditingNotification,
            object: nil,
            queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard let field = note.object as? UISearchTextField,
                      field.enablesReturnKeyAutomatically else { return }
                field.enablesReturnKeyAutomatically = false
                field.returnKeyType = .search
                field.reloadInputViews()
            }
        }
    }

    static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

extension View {
    func searchReturnKeyDismissesKeyboard() -> some View {
        onSubmit(of: .search) { SearchReturnKey.dismissKeyboard() }
    }
}
