import SwiftUI
import AppKit
import BSPCore

/// BSP-1 visual language: matte graphite hardware, warm off-white print, one signal-orange accent,
/// small uppercase monospaced labels. Inspired by minimalist, retro tech industrial design.
enum Theme {
    // Surfaces
    static let canvas      = Color(hex: 0x0C0C0D)
    static let base        = Color(hex: 0x121213)
    static let panel       = Color(hex: 0x171718)
    static let raised      = Color(hex: 0x1E1E20)
    static let key         = Color(hex: 0x242427)
    static let keyPressed  = Color(hex: 0x2E2E32)
    static let hairline    = Color(hex: 0x2A2A2D)
    static let hairlineStrong = Color(hex: 0x3A3A3E)

    // Print
    static let text        = Color(hex: 0xECE9E2)
    static let textDim     = Color(hex: 0x8D8B85)
    static let textFaint   = Color(hex: 0x5A5955)

    // Signals
    static let accent      = Color(hex: 0xFF5A1F)   // selection / primary action
    static let vertexBlue  = Color(hex: 0x4C8DFF)
    static let sectorGreen = Color(hex: 0x34C77B)
    static let thingAmber  = Color(hex: 0xFFB020)
    static let lineWhite   = Color(hex: 0xECE9E2)
    static let danger      = Color(hex: 0xFF3B4A)

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func label(_ size: CGFloat = 9.5) -> Font {
        .system(size: size, weight: .semibold, design: .monospaced)
    }

    static func display(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .default)
    }
}

/// NSColor equivalents for Core Graphics drawing in the canvas.
enum CGTheme {
    static let canvas        = NSColor(hex: 0x0C0C0D).cgColor
    static let gridMinor     = NSColor(hex: 0x1A1A1C).cgColor
    static let gridMajor     = NSColor(hex: 0x26262A).cgColor
    static let gridDot       = NSColor(hex: 0x3A3A3F).cgColor
    static let axis          = NSColor(hex: 0x34343A).cgColor
    static let oneSided      = NSColor(hex: 0xECE9E2).cgColor
    static let twoSided      = NSColor(hex: 0x6E6C67).cgColor
    static let special       = NSColor(hex: 0x4C8DFF).cgColor
    static let tagged        = NSColor(hex: 0x34C77B).cgColor
    static let vertex        = NSColor(hex: 0x4C8DFF).cgColor
    static let selection     = NSColor(hex: 0xFF5A1F).cgColor
    static let selectionFill = NSColor(hex: 0xFF5A1F, alpha: 0.18).cgColor
    static let hover         = NSColor(hex: 0xFFD2B8).cgColor
    static let hoverFill     = NSColor(hex: 0xFFFFFF, alpha: 0.06).cgColor
    static let draw          = NSColor(hex: 0xFF5A1F).cgColor
    static let text          = NSColor(hex: 0xECE9E2).cgColor
    static let textDim       = NSColor(hex: 0x8D8B85).cgColor
    static let danger        = NSColor(hex: 0xFF3B4A).cgColor
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }
}

/// Thing category colors on the map.
extension ThingCategory {
    var color: NSColor {
        switch self {
        case .players:    return NSColor(hex: 0x34C77B)
        case .monsters:   return NSColor(hex: 0xFF3B4A)
        case .weapons:    return NSColor(hex: 0xFFB020)
        case .ammo:       return NSColor(hex: 0xC9A35B)
        case .health:     return NSColor(hex: 0x4C8DFF)
        case .powerups:   return NSColor(hex: 0xB57BFF)
        case .keys:       return NSColor(hex: 0xFF5AC8)
        case .obstacles:  return NSColor(hex: 0x9A9890)
        case .lights:     return NSColor(hex: 0xFFE27A)
        case .decoration: return NSColor(hex: 0x6E6C67)
        case .other:      return NSColor(hex: 0xECE9E2)
        }
    }
}
