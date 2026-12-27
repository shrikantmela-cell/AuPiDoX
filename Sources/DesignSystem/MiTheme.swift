import CoreStorage
import SwiftUI

public enum MiTheme {
    public static let royalNavy = Color(red: 29 / 255, green: 57 / 255, blue: 130 / 255)
    public static let brandGold = Color(red: 230 / 255, green: 163 / 255, blue: 42 / 255)
    public static let sealCyan = Color(red: 64 / 255, green: 196 / 255, blue: 255 / 255)
    public static let warmCream = Color(red: 0.99, green: 0.97, blue: 0.91)
    public static let mint = Color(red: 0.92, green: 0.97, blue: 0.94)
    public static let sky = Color(red: 0.92, green: 0.96, blue: 1.00)
    public static let proRoseGold = Color(red: 0.98, green: 0.92, blue: 0.93)
    public static let oledBlack = Color.black
    public static let accentAmber = brandGold
    public static let cardCornerRadius: CGFloat = 16

    public static func paperColor(for tint: PaperTint, colorScheme: ColorScheme) -> Color {
        switch tint {
        case .defaultPaper:
            return colorScheme == .dark ? oledBlack : Color(.systemBackground)
        case .warmCream:
            return colorScheme == .dark ? Color(red: 0.16, green: 0.14, blue: 0.10) : warmCream
        case .mint:
            return colorScheme == .dark ? Color(red: 0.08, green: 0.15, blue: 0.11) : mint
        case .sky:
            return colorScheme == .dark ? Color(red: 0.09, green: 0.13, blue: 0.19) : sky
        case .oledBlack:
            return oledBlack
        case .proRoseGold:
            return colorScheme == .dark ? Color(red: 0.18, green: 0.11, blue: 0.13) : proRoseGold
        }
    }
}

public typealias AuPiDoXTheme = MiTheme
