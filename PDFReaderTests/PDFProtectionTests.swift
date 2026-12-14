import Foundation
import PDFKit
import Testing
@testable import PDF_Reader

struct PDFProtectionTests {
    @Test func plainDocumentsAreUnprotected() throws {
        let protection = PDFProtection.capture(at: try Fixtures.url("01_text_3pages.pdf"))
        #expect(!protection.isEncrypted)
        #expect(!protection.isRestricted)
        #expect(protection.allows(.copyText))
        #expect(protection.allows(.assemblePages))
        #expect(protection.writeOptions.isEmpty)
    }

    @Test func ownerRestrictionsAreEnforced() throws {
        let url = try Fixtures.temporaryCopy(of: "05_owner_only_restricted.pdf")
        defer { DocumentPasswordStore.remove(for: url) }
        let protection = PDFProtection.capture(at: url)
        #expect(protection.isEncrypted)
        #expect(protection.isRestricted)
        #expect(!protection.allows(.annotate))
        #expect(!protection.allows(.assemblePages))
        #expect(!protection.allows(.copyText))
        #expect(throws: PDFProtection.Denied.self) { try protection.require(.modifyContent) }
    }

    @Test func resolvingForWritingAddsAnOwnerPassword() {
        let protection = PDFProtection(
            isEncrypted: true, userPassword: "pw", ownerPassword: nil,
            permissions: 0, hasOwnerRights: false
        )
        let resolved = protection.resolvedForWriting()
        #expect(resolved.ownerPassword != nil)
        #expect(resolved.ownerPassword != "pw")
        #expect(resolved.writeOptions[.userPasswordOption] as? String == "pw")
    }

    @Test func writtenFilesKeepPasswordAndPermissions() throws {
        let source = try #require(PDFDocument(url: try Fixtures.url("01_text_3pages.pdf")))
        let output = Fixtures.temporaryURL()
        defer {
            DocumentPasswordStore.remove(for: output)
            try? FileManager.default.removeItem(at: output)
        }
        let protection = PDFProtection(
            isEncrypted: true, userPassword: "open123", ownerPassword: nil,
            permissions: PDFAccessPermissions.allowsContentCopying.rawValue, hasOwnerRights: false
        )
        #expect(PDFProtection.write(source, to: output, protection: protection))

        let reopened = try #require(PDFDocument(url: output))
        #expect(reopened.isEncrypted)
        #expect(reopened.isLocked)
        #expect(reopened.unlock(withPassword: "open123"))
        #expect(reopened.permissionsStatus == .user)
        #expect(!reopened.allowsCommenting)
        #expect(reopened.allowsCopying)
        #expect(DocumentPasswordStore.password(for: output) == "open123")
        #expect(DocumentPasswordStore.ownerSecret(for: output) != nil)
    }

    @Test func passwordProtectedFixtureNeedsItsPassword() throws {
        let url = try Fixtures.temporaryCopy(of: "04_encrypted_user_pw_open123.pdf")
        defer { DocumentPasswordStore.remove(for: url) }
        let locked = try #require(PDFDocument.opened(at: url))
        #expect(locked.isLocked)
        DocumentPasswordStore.store("open123", for: url)
        let unlocked = try #require(PDFDocument.opened(at: url))
        #expect(!unlocked.isLocked)
    }

    @Test(arguments: ["12_truncated.pdf", "13_png_renamed.pdf"])
    func unreadableFilesFallBackToUnprotected(_ name: String) throws {
        let protection = PDFProtection.capture(at: try Fixtures.url(name))
        #expect(!protection.isEncrypted)
    }
}
