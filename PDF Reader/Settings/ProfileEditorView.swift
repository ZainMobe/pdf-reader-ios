import SwiftUI

/// Editor for the user's auto-fill profile. Bound directly to `UserDefaults`
/// via `@AppStorage` so changes persist as the user types.
struct ProfileEditorView: View {
    @AppStorage(ProfileKeys.fullName) private var fullName = ""
    @AppStorage(ProfileKeys.email) private var email = ""
    @AppStorage(ProfileKeys.phone) private var phone = ""
    @AppStorage(ProfileKeys.addressLine1) private var addressLine1 = ""
    @AppStorage(ProfileKeys.addressLine2) private var addressLine2 = ""
    @AppStorage(ProfileKeys.city) private var city = ""
    @AppStorage(ProfileKeys.state) private var state = ""
    @AppStorage(ProfileKeys.zipCode) private var zipCode = ""
    @AppStorage(ProfileKeys.country) private var country = ""
    @AppStorage(ProfileKeys.company) private var company = ""
    @AppStorage(ProfileKeys.jobTitle) private var jobTitle = ""

    // What is typed, which can be invalid. Only a valid (or empty) value is
    // stored, because the stored value is what the AI writes into real forms.
    @State private var emailDraft = ""
    @State private var phoneDraft = ""
    @State private var didLoadDrafts = false

    private var emailInvalid: Bool {
        !emailDraft.trimmingCharacters(in: .whitespaces).isEmpty && !Self.isValidEmail(emailDraft)
    }

    private var phoneInvalid: Bool {
        !phoneDraft.trimmingCharacters(in: .whitespaces).isEmpty && !Self.isValidPhone(phoneDraft)
    }

    static func isValidEmail(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.range(
            of: #"^[A-Z0-9a-z._%+\-]+@[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}$"#,
            options: .regularExpression
        ) != nil
    }

    /// Digits with the usual separators, and between 6 and 15 digits in all.
    static func isValidPhone(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard trimmed.range(of: #"^\+?[0-9 ()\-.]+$"#, options: .regularExpression) != nil else { return false }
        let digits = trimmed.filter(\.isNumber).count
        return (6...15).contains(digits)
    }

    var body: some View {
        Form {
            Section("Personal") {
                TextField("Full name", text: $fullName)
                    .textContentType(.name)
                TextField("Email", text: $emailDraft)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if emailInvalid {
                    Label("Enter a valid email address, like name@example.com", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
                TextField("Phone", text: $phoneDraft)
                    .textContentType(.telephoneNumber)
                    .keyboardType(.phonePad)
                if phoneInvalid {
                    Label("Enter a phone number using digits, spaces, + or -", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
            }
            Section("Address") {
                TextField("Street address", text: $addressLine1)
                    .textContentType(.streetAddressLine1)
                TextField("Apt / Suite (optional)", text: $addressLine2)
                    .textContentType(.streetAddressLine2)
                TextField("City", text: $city)
                    .textContentType(.addressCity)
                TextField("State / Region", text: $state)
                    .textContentType(.addressState)
                TextField("ZIP / Postal code", text: $zipCode)
                    .textContentType(.postalCode)
                TextField("Country", text: $country)
                    .textContentType(.countryName)
            }
            Section("Work") {
                TextField("Company", text: $company)
                    .textContentType(.organizationName)
                TextField("Job title", text: $jobTitle)
                    .textContentType(.jobTitle)
            }
            Section {
                Text("These fields are passed to the AI when filling forms so it can autofill matching rows. The profile is stored on this device. When Cloud AI is in use, the fields are sent with the form to generate suggestions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button(role: .destructive) {
                    clearAll()
                } label: {
                    Label("Clear Profile", systemImage: "trash")
                }
            }
        }
        .motion(DesignSystem.Motion.snappy, value: emailInvalid)
        .motion(DesignSystem.Motion.snappy, value: phoneInvalid)
        .navigationTitle("Auto-Fill Profile")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !didLoadDrafts else { return }
            didLoadDrafts = true
            emailDraft = email
            phoneDraft = phone
        }
        .onChange(of: emailDraft) { _, typed in
            let trimmed = typed.trimmingCharacters(in: .whitespaces)
            email = (trimmed.isEmpty || Self.isValidEmail(trimmed)) ? trimmed : ""
        }
        .onChange(of: phoneDraft) { _, typed in
            let trimmed = typed.trimmingCharacters(in: .whitespaces)
            phone = (trimmed.isEmpty || Self.isValidPhone(trimmed)) ? trimmed : ""
        }
        .trackScreen(.profileEditor)
        .onDisappear {
            let filled = [fullName, email, phone, addressLine1, city, country, company, jobTitle].filter { !$0.isEmpty }.count
            AppAnalytics.log(.featureUsed, [
                .feature: AnalyticsFeature.profile.rawValue,
                .category: AnalyticsFeature.profile.category.rawValue,
                .count: filled,
            ])
        }
    }

    private func clearAll() {
        AppAnalytics.settingChanged("autofill_profile", "cleared")
        fullName = ""
        email = ""
        phone = ""
        emailDraft = ""
        phoneDraft = ""
        addressLine1 = ""
        addressLine2 = ""
        city = ""
        state = ""
        zipCode = ""
        country = ""
        company = ""
        jobTitle = ""
    }
}

#Preview {
    NavigationStack {
        ProfileEditorView()
    }
}
