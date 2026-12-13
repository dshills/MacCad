import AppKit
import SwiftUI

/// An application preference. Model colors, drawing sheets and Studio materials
/// belong to the document and deliberately don't use these palettes.
enum WorkspaceTheme: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    case graphite, midnight, titanium, carbon, blueprint, nord, copper, alabaster, parchment, highContrast

    static let defaultsKey = "workspaceTheme"
    static var current: Self {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    var id: Self { self }
    var title: String { self == .highContrast ? "High Contrast" : rawValue.capitalized }

    fileprivate var fixedLight: Bool? {
        switch self {
        case .system: nil
        case .light, .alabaster, .parchment: true
        default: false
        }
    }

    /// Keep the macOS scheme available for export and the System swatch even
    /// while AppKit is displaying an explicit local override.
    @MainActor static var systemIsLight: Bool {
        if NSApp.appearance == nil {
            return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") != "Dark"
    }

    @MainActor func applyAppearance() {
        let name: NSAppearance.Name?
        switch self {
        case .system: name = nil
        case .highContrast: name = .accessibilityHighContrastDarkAqua
        default: name = fixedLight == true ? .aqua : .darkAqua
        }
        NSApp.appearance = name.flatMap { NSAppearance(named: $0) }
    }
}

/// Each SwiftUI host, including floating panels, observes the preference even
/// when two palettes share the same system color scheme.
@propertyWrapper
struct CurrentWorkspaceStyle: DynamicProperty {
    @AppStorage(WorkspaceTheme.defaultsKey) private var theme: WorkspaceTheme = .system
    @Environment(\.colorScheme) private var scheme

    var wrappedValue: WorkspaceStyle { WorkspaceStyle(theme: theme, light: scheme == .light) }
}

struct WorkspaceStyle: Equatable, Sendable {
    let theme: WorkspaceTheme
    let light: Bool
    private let palette: Palette

    init(theme: WorkspaceTheme = .system, light: Bool) {
        self.theme = theme
        self.light = theme.fixedLight ?? light
        palette = Palette.resolve(theme, light: self.light)
    }

    /// System, Light and Dark retain the user's macOS control accent.
    var controlTint: Color? {
        switch theme {
        case .system, .light, .dark: nil
        default: linear
        }
    }

    var window: Color { color(palette.window) }
    var ledger: Color { color(palette.ledger) }
    var paper: Color { color(palette.paper) }
    var ink: Color { color(palette.ink) }
    var secondary: Color { color(palette.secondary) }
    var linear: Color { color(palette.linear) }
    var count: Color { color(palette.count) }
    var valid: Color { color(palette.valid) }
    var invalid: Color { color(palette.invalid) }

    // Share sRGB components with Metal without resolving SwiftUI colors on the GPU path.
    var windowRGB: SIMD3<Float> { rgb(palette.window) }
    var ledgerRGB: SIMD3<Float> { rgb(palette.ledger) }
    var paperRGB: SIMD3<Float> { rgb(palette.paper) }
    var inkRGB: SIMD3<Float> { rgb(palette.ink) }
    var secondaryRGB: SIMD3<Float> { rgb(palette.secondary) }
    var linearRGB: SIMD3<Float> { rgb(palette.linear) }
    var countRGB: SIMD3<Float> { rgb(palette.count) }

    private func rgb(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(Float(hex >> 16), Float((hex >> 8) & 255), Float(hex & 255)) / 255
    }

    private func color(_ hex: UInt32) -> Color {
        let value = rgb(hex)
        return Color(red: Double(value.x), green: Double(value.y), blue: Double(value.z))
    }

    private struct Palette: Equatable, Sendable {
        let window, ledger, paper, ink, secondary: UInt32
        let linear, count, valid, invalid: UInt32

        static func resolve(_ theme: WorkspaceTheme, light: Bool) -> Self {
            switch theme {
            case .system, .light, .dark:
                if light {
                    return Self(window: 0xF6F7F9, ledger: 0xF2F4F7, paper: 0xFAFBFD, ink: 0x0F172A, secondary: 0x5B677A,
                                linear: 0x2563EB, count: 0xA65305, valid: 0x15803D, invalid: 0xBE123C)
                }
                return Self(window: 0x16191F, ledger: 0x1B1F27, paper: 0x12151B, ink: 0xF1F5F9, secondary: 0x8B97AA,
                            linear: 0x38BDF8, count: 0xF59E0B, valid: 0x22C55E, invalid: 0xF43F5E)
            case .graphite:
                return Self(window: 0x14171C, ledger: 0x20242C, paper: 0x101319, ink: 0xF0F5FA, secondary: 0xA6B0C1,
                            linear: 0x58C7FF, count: 0xFFC46A, valid: 0x4ADE92, invalid: 0xFF7787)
            case .midnight:
                return Self(window: 0x090E1A, ledger: 0x111C30, paper: 0x060C19, ink: 0xE6EFFF, secondary: 0xA1B4D4,
                            linear: 0x6DABFF, count: 0xFFBF70, valid: 0x52E7BA, invalid: 0xFF829E)
            case .titanium:
                return Self(window: 0x292D32, ledger: 0x363B41, paper: 0x22262B, ink: 0xF4F5F6, secondary: 0xB9C2CB,
                            linear: 0xFFB84D, count: 0x80DAFF, valid: 0x72E7A4, invalid: 0xFF9295)
            case .carbon:
                return Self(window: 0x0C0C0E, ledger: 0x19191C, paper: 0x09090B, ink: 0xF3F5EF, secondary: 0xACB3A4,
                            linear: 0xBAF649, count: 0x89C6FF, valid: 0x44E3C8, invalid: 0xFF747D)
            case .blueprint:
                return Self(window: 0x102C4C, ledger: 0x183C63, paper: 0x0C2642, ink: 0xF1FBFF, secondary: 0xAFCEE8,
                            linear: 0x64E8FF, count: 0xFFCF77, valid: 0x70F2BE, invalid: 0xFFA299)
            case .nord:
                return Self(window: 0x2E3440, ledger: 0x3B4252, paper: 0x272E39, ink: 0xECEFF4, secondary: 0xC1CDDF,
                            linear: 0x94D5E5, count: 0xF6CB77, valid: 0xABE4AA, invalid: 0xFFA4AD)
            case .copper:
                return Self(window: 0x211C19, ledger: 0x302824, paper: 0x1C1613, ink: 0xFFF1E5, secondary: 0xCAB5A6,
                            linear: 0xFFA975, count: 0x68DFDC, valid: 0xA2DE8D, invalid: 0xFF869D)
            case .alabaster:
                return Self(window: 0xF5F5F2, ledger: 0xE9EAE7, paper: 0xFEFEFB, ink: 0x1C2736, secondary: 0x566272,
                            linear: 0x164EC0, count: 0x904601, valid: 0x106C48, invalid: 0xAF2140)
            case .parchment:
                return Self(window: 0xF4EFE4, ledger: 0xE8E1D3, paper: 0xFFF9EE, ink: 0x35291D, secondary: 0x6A5947,
                            linear: 0x85470D, count: 0x165876, valid: 0x326432, invalid: 0xA22135)
            case .highContrast:
                return Self(window: 0x000000, ledger: 0x171717, paper: 0x000000, ink: 0xFFFFFF, secondary: 0xE1E1E1,
                            linear: 0xFFED00, count: 0x5FFFFF, valid: 0x73FF98, invalid: 0xFF9CB0)
            }
        }
    }
}
