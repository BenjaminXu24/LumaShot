import AppKit
import SwiftUI

/// Integer sRGB used by palette tokens and contrast checks.
struct SRGB: Equatable, Sendable {
    var r: Int
    var g: Int
    var b: Int

    var red: Double { Double(r) / 255 }
    var green: Double { Double(g) / 255 }
    var blue: Double { Double(b) / 255 }

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    var color: Color { Color(nsColor: nsColor) }

    var isPureBlack: Bool { r == 0 && g == 0 && b == 0 }
}

enum ContrastMath {
    static func relativeLuminance(_ color: SRGB) -> Double {
        func channel(_ value: Int) -> Double {
            let c = Double(value) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(color.r) + 0.7152 * channel(color.g) + 0.0722 * channel(color.b)
    }

    static func ratio(_ first: SRGB, _ second: SRGB) -> Double {
        let lighter = max(relativeLuminance(first), relativeLuminance(second))
        let darker = min(relativeLuminance(first), relativeLuminance(second))
        return (lighter + 0.05) / (darker + 0.05)
    }
}

enum AppearancePreference: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum AppearanceStore {
    static let preferenceKey = "appearancePreference"

    static func load(from defaults: UserDefaults = .standard) -> AppearancePreference {
        guard let raw = defaults.string(forKey: preferenceKey),
              let value = AppearancePreference(rawValue: raw) else {
            return .system
        }
        return value
    }

    static func save(_ preference: AppearancePreference, to defaults: UserDefaults = .standard) {
        defaults.set(preference.rawValue, forKey: preferenceKey)
    }

    @MainActor
    static func apply(_ preference: AppearancePreference) {
        NSApplication.shared.appearance = preference.nsAppearance
    }

    static func resolvedIsDark(preference: AppearancePreference, systemIsDark: Bool) -> Bool {
        switch preference {
        case .system: return systemIsDark
        case .light: return false
        case .dark: return true
        }
    }
}

/// Light and dark chrome tokens. Dark surfaces stay off pure black.
enum AppearanceTokens {
    struct PaletteRGB: Equatable, Sendable {
        var background: SRGB
        var sidebar: SRGB
        var surface: SRGB
        var elevated: SRGB
        var canvas: SRGB
        var ink: SRGB
        var muted: SRGB
        var border: SRGB
        var accent: SRGB
        var accentText: SRGB
        var success: SRGB
        var recordRed: SRGB
        var onAccent: SRGB
    }

    static let light = PaletteRGB(
        background: SRGB(r: 247, g: 248, b: 251),
        sidebar: SRGB(r: 249, g: 249, b: 252),
        surface: SRGB(r: 255, g: 255, b: 255),
        elevated: SRGB(r: 255, g: 255, b: 255),
        canvas: SRGB(r: 243, g: 243, b: 247),
        ink: SRGB(r: 31, g: 36, b: 56),
        muted: SRGB(r: 96, g: 99, b: 116),
        border: SRGB(r: 230, g: 232, b: 240),
        accent: SRGB(r: 117, g: 92, b: 232),
        accentText: SRGB(r: 92, g: 70, b: 196),
        success: SRGB(r: 18, g: 112, b: 74),
        recordRed: SRGB(r: 196, g: 48, b: 62),
        onAccent: SRGB(r: 255, g: 255, b: 255)
    )

    static let dark = PaletteRGB(
        background: SRGB(r: 28, g: 30, b: 38),
        sidebar: SRGB(r: 24, g: 26, b: 33),
        surface: SRGB(r: 37, g: 40, b: 50),
        elevated: SRGB(r: 44, g: 47, b: 58),
        canvas: SRGB(r: 32, g: 34, b: 43),
        ink: SRGB(r: 230, g: 232, b: 238),
        muted: SRGB(r: 176, g: 180, b: 194),
        border: SRGB(r: 58, g: 62, b: 76),
        accent: SRGB(r: 117, g: 92, b: 232),
        accentText: SRGB(r: 164, g: 150, b: 250),
        success: SRGB(r: 110, g: 196, b: 154),
        recordRed: SRGB(r: 196, g: 48, b: 62),
        onAccent: SRGB(r: 255, g: 255, b: 255)
    )

    static let minimumBodyContrast = 4.5
    static let preferredSecondaryContrast = 5.0
}

extension Color {
    static func adaptive(light: SRGB, dark: SRGB) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return (isDark ? dark : light).nsColor
        }))
    }
}

extension NSColor {
    static func adaptive(light: SRGB, dark: SRGB) -> NSColor {
        NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return (isDark ? dark : light).nsColor
        })
    }
}

enum Palette {
    static let accent = Color.adaptive(light: AppearanceTokens.light.accent, dark: AppearanceTokens.dark.accent)
    static let accentText = Color.adaptive(light: AppearanceTokens.light.accentText, dark: AppearanceTokens.dark.accentText)
    static let ink = Color.adaptive(light: AppearanceTokens.light.ink, dark: AppearanceTokens.dark.ink)
    /// Secondary text. Light RGB 96/99/116 and dark RGB 176/180/194 stay ≥ 5.0:1 on their surfaces.
    static let muted = Color.adaptive(light: AppearanceTokens.light.muted, dark: AppearanceTokens.dark.muted)
    static let background = Color.adaptive(light: AppearanceTokens.light.background, dark: AppearanceTokens.dark.background)
    static let sidebar = Color.adaptive(light: AppearanceTokens.light.sidebar, dark: AppearanceTokens.dark.sidebar)
    static let surface = Color.adaptive(light: AppearanceTokens.light.surface, dark: AppearanceTokens.dark.surface)
    static let elevated = Color.adaptive(light: AppearanceTokens.light.elevated, dark: AppearanceTokens.dark.elevated)
    static let canvas = Color.adaptive(light: AppearanceTokens.light.canvas, dark: AppearanceTokens.dark.canvas)
    static let border = Color.adaptive(light: AppearanceTokens.light.border, dark: AppearanceTokens.dark.border)
    static let success = Color.adaptive(light: AppearanceTokens.light.success, dark: AppearanceTokens.dark.success)
    static let recordRed = Color.adaptive(light: AppearanceTokens.light.recordRed, dark: AppearanceTokens.dark.recordRed)
    static let onAccent = Color.adaptive(light: AppearanceTokens.light.onAccent, dark: AppearanceTokens.dark.onAccent)
    static let toast = Color.adaptive(light: AppearanceTokens.light.ink, dark: AppearanceTokens.dark.elevated)

    static let backgroundNSColor = NSColor.adaptive(light: AppearanceTokens.light.background, dark: AppearanceTokens.dark.background)
    static let canvasNSColor = NSColor.adaptive(light: AppearanceTokens.light.canvas, dark: AppearanceTokens.dark.canvas)
    static let surfaceNSColor = NSColor.adaptive(light: AppearanceTokens.light.surface, dark: AppearanceTokens.dark.surface)
    static let accentNSColor = NSColor.adaptive(light: AppearanceTokens.light.accent, dark: AppearanceTokens.dark.accent)
}

struct FocusVisibleModifier: ViewModifier {
    var cornerRadius: CGFloat = 8
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Palette.accentText, lineWidth: focused ? 2 : 0)
                    .padding(-2)
            )
    }
}

extension View {
    func focusVisible(cornerRadius: CGFloat = 8) -> some View {
        modifier(FocusVisibleModifier(cornerRadius: cornerRadius))
    }
}
