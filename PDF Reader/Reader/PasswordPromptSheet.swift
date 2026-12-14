import SwiftUI

/// Sheet for entering the password of an encrypted PDF. Stays visible until
/// the caller dismisses it (so an "Incorrect password" error can be shown
/// in-place without re-presenting).
struct PasswordPromptSheet: View {
    let error: String?
    let onSubmit: (_ password: String, _ remember: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var remember = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .onSubmit(submit)
                } footer: {
                    if let error {
                        Text(error)
                            .foregroundStyle(.red)
                    } else {
                        Text("This PDF is encrypted. Enter the password to view it.")
                    }
                }
                Section {
                    Toggle("Remember on This Device", isOn: $remember)
                } footer: {
                    if remember {
                        Text("The password is kept in this device's Keychain so the PDF opens without asking.")
                    } else {
                        Text("The password is forgotten when you close this PDF.")
                    }
                }
            }
            .navigationTitle("Password Required")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Unlock") { submit() }
                        .compatGlassButtonStyle(prominent: true)
                        .disabled(password.isEmpty)
                }
            }
        }
        .trackScreen(.passwordPrompt)
    }

    private func submit() {
        guard !password.isEmpty else { return }
        onSubmit(password, remember)
    }
}
