import SwiftUI

extension Color {
    private init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    static let turquoise = Color(hex: 0x45B5AA)
    static let rose = Color(hex: 0xBC4869)
    static let amber = Color(hex: 0xEFAD55)
    static let violet = Color(hex: 0x775496)
    static let deepTurquoise = Color(hex: 0x00736C)
    static let paleTurquoise = Color(hex: 0xB8E2DC)
    static let ink = Color(hex: 0x203B3D)
}
