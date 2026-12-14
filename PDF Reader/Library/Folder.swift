import Foundation
import SwiftData

@Model
final class Folder {
    var id: UUID = UUID()
    var name: String = ""
    var colorHex: String?
    var createdAt: Date = Date()

    var parent: Folder?

    @Relationship(deleteRule: .cascade, inverse: \Folder.parent)
    var children: [Folder]? = []

    @Relationship(inverse: \Document.folder)
    var documents: [Document]? = []

    var depth: Int {
        var level = 0
        var current = parent
        while let next = current, level < 16 {
            level += 1
            current = next.parent
        }
        return level
    }

    var breadcrumb: String {
        var names = [name]
        var current = parent
        while let next = current, names.count < 16 {
            names.insert(next.name, at: 0)
            current = next.parent
        }
        return names.joined(separator: " › ")
    }

    init(name: String, colorHex: String? = nil, parent: Folder? = nil) {
        self.name = name
        self.colorHex = colorHex
        self.parent = parent
    }
}
