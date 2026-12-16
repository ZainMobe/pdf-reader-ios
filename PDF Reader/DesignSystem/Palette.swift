import SwiftUI

extension DesignSystem {
    enum Palette {
        static func color(named name: String?) -> Color {
            switch name?.lowercased() {
            case "red": .red
            case "orange": .orange
            case "yellow": .yellow
            case "green": .green
            case "mint": .mint
            case "teal": .teal
            case "cyan": .cyan
            case "blue": .blue
            case "indigo": .indigo
            case "purple": .purple
            case "pink": .pink
            case "brown": .brown
            case "gray", "grey": .gray
            default: .brand
            }
        }
    }
}

extension Color {
    static let brand = Color("AccentColor")
}

extension ShapeStyle where Self == Color {
    static var brand: Color { Color.brand }
}
