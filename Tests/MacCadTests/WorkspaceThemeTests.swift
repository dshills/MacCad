import XCTest
@testable import MacCad

final class WorkspaceThemeTests: XCTestCase {
    func testOnlySystemFollowsChangeOfColorScheme() {
        for light in [false, true] {
            let automatic = WorkspaceStyle(theme: .system, light: light)
            let fixed = WorkspaceStyle(theme: light ? .light : .dark, light: !light)
            XCTAssertEqual(automatic.light, light)
            XCTAssertEqual(automatic.windowRGB, fixed.windowRGB)
            XCTAssertEqual(automatic.paperRGB, fixed.paperRGB)
            XCTAssertEqual(automatic.linearRGB, fixed.linearRGB)
        }
        for theme in WorkspaceTheme.allCases where theme != .system {
            XCTAssertEqual(WorkspaceStyle(theme: theme, light: false), WorkspaceStyle(theme: theme, light: true))
        }
    }

    func testLegibilityOfWorkspaceLabelsAndDimensionColors() {
        func luminance(_ color: SIMD3<Float>) -> Double {
            func channel(_ value: Float) -> Double {
                let s = Double(value)
                return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(color.x) + 0.7152 * channel(color.y) + 0.0722 * channel(color.z)
        }

        for theme in WorkspaceTheme.allCases where theme != .system {
            let style = WorkspaceStyle(theme: theme, light: false)
            let text = [style.inkRGB, style.secondaryRGB, style.linearRGB, style.countRGB]
            for background in [style.windowRGB, style.ledgerRGB, style.paperRGB] {
                for foreground in text {
                    let a = luminance(foreground), b = luminance(background)
                    let contrast = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                    XCTAssertGreaterThanOrEqual(contrast, theme == .highContrast ? 7 : 4.5,
                                                "\(theme.title) \(foreground) on \(background)")
                }
            }
            // The same pair distinguishes target and tool in the solid viewport.
            let delta = style.linearRGB - style.countRGB
            XCTAssertGreaterThan(max(abs(delta.x), abs(delta.y), abs(delta.z)), 0.4, theme.title)
        }
    }
}
