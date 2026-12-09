import SwiftUI

struct WorkspaceStyle {
    let light: Bool

    var window: Color { color(dark: 0x16191F, light: 0xF6F7F9) }
    var ledger: Color { color(dark: 0x1B1F27, light: 0xF2F4F7) }
    var paper: Color { color(dark: 0x12151B, light: 0xFAFBFD) }
    var ink: Color { color(dark: 0xF1F5F9, light: 0x0F172A) }
    var secondary: Color { color(dark: 0x8B97AA, light: 0x5B677A) }
    var linear: Color { color(dark: 0x38BDF8, light: 0x2563EB) }
    var count: Color { color(dark: 0xF59E0B, light: 0xA65305) }
    var valid: Color { color(dark: 0x22C55E, light: 0x15803D) }
    var invalid: Color { color(dark: 0xF43F5E, light: 0xBE123C) }

    private func color(dark: UInt32, light: UInt32) -> Color {
        let hex = self.light ? light : dark
        return Color(red: Double((hex >> 16) & 255) / 255,
                     green: Double((hex >> 8) & 255) / 255,
                     blue: Double(hex & 255) / 255)
    }
}
