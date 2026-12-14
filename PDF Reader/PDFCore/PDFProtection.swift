import Foundation
import PDFKit

nonisolated struct PDFProtection: Sendable {
    nonisolated enum Action: Sendable {
        case annotate
        case fillForms
        case modifyContent
        case assemblePages
        case copyText
    }

    nonisolated enum Denied: LocalizedError {
        case notPermitted(Action)

        var errorDescription: String? {
            switch self {
            case .notPermitted(.annotate):
                String(localized: "The owner of this PDF doesn't allow comments or annotations.")
            case .notPermitted(.fillForms):
                String(localized: "The owner of this PDF doesn't allow filling in its form.")
            case .notPermitted(.modifyContent):
                String(localized: "The owner of this PDF doesn't allow changes to it.")
            case .notPermitted(.assemblePages):
                String(localized: "The owner of this PDF doesn't allow pages to be added, removed or rearranged.")
            case .notPermitted(.copyText):
                String(localized: "The owner of this PDF doesn't allow its text to be copied.")
            }
        }
    }

    static let unprotected = PDFProtection(
        isEncrypted: false, userPassword: nil, ownerPassword: nil,
        permissions: allPermissions, hasOwnerRights: true
    )

    let isEncrypted: Bool
    let userPassword: String?
    let ownerPassword: String?
    let permissions: UInt
    let hasOwnerRights: Bool

    init(isEncrypted: Bool, userPassword: String?, ownerPassword: String?, permissions: UInt, hasOwnerRights: Bool) {
        self.isEncrypted = isEncrypted
        self.userPassword = userPassword
        self.ownerPassword = ownerPassword
        self.permissions = permissions
        self.hasOwnerRights = hasOwnerRights
    }

    init(document: PDFDocument, url: URL) {
        guard document.isEncrypted else {
            self = .unprotected
            return
        }
        let stored = DocumentPasswordStore.password(for: url)
        let secret = DocumentPasswordStore.ownerSecret(for: url)
        let ownerUnlocked = document.permissionsStatus == .owner

        isEncrypted = true
        userPassword = stored
        hasOwnerRights = ownerUnlocked

        if let secret {
            ownerPassword = secret.ownerPassword
            permissions = secret.permissions
        } else if ownerUnlocked {
            ownerPassword = stored
            permissions = Self.allPermissions
        } else {
            ownerPassword = nil
            permissions = Self.permissions(of: document)
        }
    }

    static func capture(at url: URL) -> PDFProtection {
        guard let pdf = PDFDocument.opened(at: url) else { return .unprotected }
        return PDFProtection(document: pdf, url: url)
    }

    var isRestricted: Bool {
        isEncrypted && permissions != Self.allPermissions
    }

    func allows(_ action: Action) -> Bool {
        guard isEncrypted, !hasOwnerRights else { return true }
        return permissions & Self.mask(for: action) != 0
    }

    func require(_ action: Action) throws {
        guard allows(action) else { throw Denied.notPermitted(action) }
    }

    var writeOptions: [PDFDocumentWriteOption: Any] {
        guard isEncrypted else { return [:] }
        var options: [PDFDocumentWriteOption: Any] = [
            .ownerPasswordOption: ownerPassword ?? UUID().uuidString,
            .accessPermissionsOption: NSNumber(value: permissions),
        ]
        if let userPassword, !userPassword.isEmpty {
            options[.userPasswordOption] = userPassword
        }
        return options
    }

    func persist(for url: URL) {
        guard isEncrypted else { return }
        if let userPassword { DocumentPasswordStore.store(userPassword, for: url) }
        if let ownerPassword {
            DocumentPasswordStore.storeOwnerSecret(
                .init(ownerPassword: ownerPassword, permissions: permissions),
                for: url
            )
        }
    }

    func resolvedForWriting() -> PDFProtection {
        guard isEncrypted, ownerPassword == nil else { return self }
        return PDFProtection(
            isEncrypted: true,
            userPassword: userPassword,
            ownerPassword: UUID().uuidString,
            permissions: permissions,
            hasOwnerRights: hasOwnerRights
        )
    }

    @discardableResult
    static func write(_ document: PDFDocument, to url: URL, protection: PDFProtection) -> Bool {
        let resolved = protection.resolvedForWriting()
        let options = resolved.writeOptions
        let ok = options.isEmpty ? document.write(to: url) : document.write(to: url, withOptions: options)
        if ok { resolved.persist(for: url) }
        return ok
    }

    static let allPermissions: UInt = [
        PDFAccessPermissions.allowsLowQualityPrinting,
        .allowsHighQualityPrinting,
        .allowsDocumentChanges,
        .allowsDocumentAssembly,
        .allowsContentCopying,
        .allowsContentAccessibility,
        .allowsCommenting,
        .allowsFormFieldEntry,
    ].reduce(UInt(0)) { $0 | $1.rawValue }

    private static func mask(for action: Action) -> UInt {
        switch action {
        case .annotate: PDFAccessPermissions.allowsCommenting.rawValue
        case .fillForms:
            PDFAccessPermissions.allowsFormFieldEntry.rawValue | PDFAccessPermissions.allowsCommenting.rawValue
        case .modifyContent: PDFAccessPermissions.allowsDocumentChanges.rawValue
        case .assemblePages:
            PDFAccessPermissions.allowsDocumentAssembly.rawValue | PDFAccessPermissions.allowsDocumentChanges.rawValue
        case .copyText: PDFAccessPermissions.allowsContentCopying.rawValue
        }
    }

    private static func permissions(of document: PDFDocument) -> UInt {
        var flags: [PDFAccessPermissions] = []
        if document.allowsPrinting { flags += [.allowsLowQualityPrinting, .allowsHighQualityPrinting] }
        if document.allowsCopying { flags.append(.allowsContentCopying) }
        if document.allowsDocumentChanges { flags.append(.allowsDocumentChanges) }
        if document.allowsDocumentAssembly { flags.append(.allowsDocumentAssembly) }
        if document.allowsContentAccessibility { flags.append(.allowsContentAccessibility) }
        if document.allowsCommenting { flags.append(.allowsCommenting) }
        if document.allowsFormFieldEntry { flags.append(.allowsFormFieldEntry) }
        return flags.reduce(UInt(0)) { $0 | $1.rawValue }
    }
}
