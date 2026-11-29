import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// Palette « Sillage » (la même que sur Mac).
enum Theme {
    static let background = Color(hex: 0xF7F3EE)
    static let card = Color.white
    static let ink = Color(hex: 0x2B2230)
    static let muted = Color(hex: 0x6F6574)
    static let coral = Color(hex: 0xFF8A55)
    static let accent = Color(hex: 0xE8455F)
    static let warning = Color(hex: 0xB8651A)

    static var accentGradient: LinearGradient { LinearGradient(colors: [coral, accent], startPoint: .top, endPoint: .bottom) }

    static func color(for category: String) -> Color {
        switch category {
        case "Travail": return Color(hex: 0x5B7BF5)
        case "Repas": return Color(hex: 0xF0A030)
        case "Sommeil": return Color(hex: 0x8467EE)
        case "Santé": return Color(hex: 0xE2506A)
        case "Loisirs": return Color(hex: 0x2FAE78)
        case "Hygiène": return Color(hex: 0x24AFC2)
        case "Déplacement": return Color(hex: 0x9C7A5E)
        default: return Color(hex: 0x8D8A96)
        }
    }
}

extension TimeInterval {
    var shortDuration: String {
        let m = Int(self / 60)
        return m < 60 ? "\(m) min" : String(format: "%d h %02d", m / 60, m % 60)
    }
}
