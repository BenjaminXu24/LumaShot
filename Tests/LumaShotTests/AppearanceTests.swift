import XCTest
@testable import LumaShot

final class AppearanceTests: XCTestCase {
    func testDefaultPreferenceFollowsTheSystemAndPersistsExplicitChoices() {
        let suite = "LumaShotAppearanceTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(AppearanceStore.load(from: defaults), .system)

        AppearanceStore.save(.dark, to: defaults)
        XCTAssertEqual(AppearanceStore.load(from: defaults), .dark)
        XCTAssertEqual(defaults.string(forKey: AppearanceStore.preferenceKey), "dark")

        AppearanceStore.save(.light, to: defaults)
        XCTAssertEqual(AppearanceStore.load(from: defaults), .light)

        defaults.set("sepia", forKey: AppearanceStore.preferenceKey)
        XCTAssertEqual(AppearanceStore.load(from: defaults), .system)

        AppearanceStore.save(.system, to: defaults)
        XCTAssertEqual(AppearanceStore.load(from: defaults), .system)
        XCTAssertTrue(AppearanceStore.resolvedIsDark(preference: .system, systemIsDark: true))
        XCTAssertFalse(AppearanceStore.resolvedIsDark(preference: .system, systemIsDark: false))
        XCTAssertFalse(AppearanceStore.resolvedIsDark(preference: .light, systemIsDark: true))
        XCTAssertTrue(AppearanceStore.resolvedIsDark(preference: .dark, systemIsDark: false))
    }

    func testLightAndDarkTokensKeepBodyAndSecondaryContrastAndAvoidPureBlack() {
        assertPalette(AppearanceTokens.light, name: "light")
        assertPalette(AppearanceTokens.dark, name: "dark")
        XCTAssertFalse(AppearanceTokens.dark.background.isPureBlack)
        XCTAssertFalse(AppearanceTokens.dark.sidebar.isPureBlack)
        XCTAssertFalse(AppearanceTokens.dark.surface.isPureBlack)
        XCTAssertFalse(AppearanceTokens.dark.elevated.isPureBlack)
        XCTAssertFalse(AppearanceTokens.dark.canvas.isPureBlack)
        XCTAssertNotEqual(AppearanceTokens.dark.background, AppearanceTokens.dark.surface)
        XCTAssertNotEqual(AppearanceTokens.dark.surface, AppearanceTokens.dark.elevated)
    }

    private func assertPalette(_ palette: AppearanceTokens.PaletteRGB, name: String) {
        let surfaces = [palette.background, palette.sidebar, palette.surface, palette.elevated, palette.canvas]
        for surface in surfaces {
            let body = ContrastMath.ratio(palette.ink, surface)
            let secondary = ContrastMath.ratio(palette.muted, surface)
            XCTAssertGreaterThanOrEqual(body, 7.0, "\(name) body contrast \(body) on \(surface)")
            XCTAssertGreaterThanOrEqual(secondary, AppearanceTokens.preferredSecondaryContrast, "\(name) secondary contrast \(secondary) on \(surface)")
            XCTAssertGreaterThanOrEqual(secondary, AppearanceTokens.minimumBodyContrast)
        }
        XCTAssertGreaterThanOrEqual(ContrastMath.ratio(palette.onAccent, palette.accent), AppearanceTokens.minimumBodyContrast)
        XCTAssertGreaterThanOrEqual(ContrastMath.ratio(palette.onAccent, palette.recordRed), AppearanceTokens.minimumBodyContrast)
        XCTAssertGreaterThanOrEqual(ContrastMath.ratio(palette.accentText, palette.surface), AppearanceTokens.minimumBodyContrast)
        XCTAssertGreaterThanOrEqual(ContrastMath.ratio(palette.success, palette.surface), AppearanceTokens.minimumBodyContrast)
        XCTAssertGreaterThanOrEqual(ContrastMath.ratio(palette.accentText, palette.background), AppearanceTokens.minimumBodyContrast)
    }
}
