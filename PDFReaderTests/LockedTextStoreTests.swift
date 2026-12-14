import Foundation
import Testing
@testable import PDF_Reader

struct LockedTextStoreTests {
    @Test func storesMovesAndRemovesText() {
        let first = Fixtures.temporaryURL()
        let second = Fixtures.temporaryURL()
        defer {
            LockedTextStore.remove(for: first)
            LockedTextStore.remove(for: second)
        }
        #expect(LockedTextStore.text(for: first) == nil)

        LockedTextStore.store("secret text", for: first)
        #expect(LockedTextStore.text(for: first) == "secret text")

        LockedTextStore.move(from: first, to: second)
        #expect(LockedTextStore.text(for: first) == nil)
        #expect(LockedTextStore.text(for: second) == "secret text")

        LockedTextStore.remove(for: second)
        #expect(LockedTextStore.text(for: second) == nil)
    }
}
