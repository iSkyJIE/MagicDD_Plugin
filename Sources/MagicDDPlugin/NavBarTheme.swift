import SwiftUI

// MARK: - Native nav bar theme, following Mori's own settings
//
// Mori's web app lets the user pick a color palette (mori_accent: default,
// mint, olive, rose, ocean, lavender, amber, slate) and a glassmorphism
// level (mori_glassmorphism: off, subtle, deep), plus light/dark
// (mori_theme). The native navigation bar must follow those settings
// dynamically instead of using one fixed color.
//
// How the values reach native code: the web app already calls
// window.MoriMainBridge.saveSetting(key, value) whenever the accent,
// the theme, or a dropdown setting (including glassmorphism, through
// setupCustomSelect) changes. MoriBridgeManager implements saveSetting
// and forwards each change here. On first load there is no change event,
// so the bridge also reads the three stored values once the page is up
// (MoriBridgeManager.readThemeSettings).
//
// The bar color is the accent's visible tint (--primary-container
// from public/css/variables.css) at a FIXED 0.85 opacity — translucent,
// not solid. The tint stays clearly visible (default warm beige,
// mint light green, ocean light blue) while the content behind shows
// through dimmed, the way a frosted bar should look. The opacity is
// fixed on purpose: the glassmorphism setting (mori_glassmorphism)
// is a CARD effect in Mori, it styles the web app's cards, so it does
// not drive the nav bar. (The first version used --bg-color, which is
// near-white for every accent, so the bar read as plain white. The
// second version used a solid tint, which the user rejected — a bar
// must not be a flat solid color.)
//
// The same tint is applied to EVERY bar placement (navigationBar,
// tabBar, bottomBar — see MagicDDModule), because on iPhone Duo the
// bars do not stay in one place: the system presents navigation bar,
// toolbar and tab bar together as a vertical rail on the side in most
// poses (outer display folded, inner display landscape, and some
// inner views), and only the inner display in portrait keeps
// horizontal bars. The status bar rides in the rail on the closed
// display and sits above the nav bar on the open portrait display,
// so tinting every bar tints the status bar area too.

@MainActor
public final class NavBarTheme: ObservableObject {

    public static let shared = NavBarTheme()

    /// Mori accent id: default, mint, olive, rose, ocean, lavender,
    /// amber, slate. Stored in localStorage as mori_accent.
    @Published public var accent: String = "default"

    /// Mori theme: light or dark. Stored as mori_theme.
    @Published public var theme: String = "light"

    /// Mori glassmorphism: off, subtle, deep. Stored as
    /// mori_glassmorphism.
    @Published public var glass: String = "subtle"

    private init() {}

    /// Accent tint per accent, from public/css/variables.css:
    /// light is the [data-accent] --primary-container, dark is the
    /// [data-theme="dark"][data-accent] --primary-container.
    private static let bgColors: [String: (light: String, dark: String)] = [
        "default": ("#e6e1d3", "#2e2c27"),
        "mint": ("#b9e8d7", "#1f4f40"),
        "olive": ("#d2ea9c", "#394d0e"),
        "rose": ("#ffd9de", "#6b2934"),
        "ocean": ("#cce5fa", "#164266"),
        "lavender": ("#e1d9fc", "#3d2f78"),
        "amber": ("#ffdcc2", "#66340c"),
        "slate": ("#d3e0ea", "#293945"),
    ]

    /// The toolbar background: the current accent's visible tint at a
    /// fixed 0.85 opacity — translucent, not solid. Unknown accents
    /// fall back to default.
    public var toolbarBackground: Color {
        let entry = Self.bgColors[accent] ?? Self.bgColors["default"]!
        let hex = (theme == "dark") ? entry.dark : entry.light
        return Color(hex: hex).opacity(0.85)
    }

    /// Apply one setting pushed from the web app (mori_accent,
    /// mori_theme, mori_glassmorphism). Anything else is ignored.
    public func update(key: String, value: String) {
        switch key {
        case "mori_accent": accent = value
        case "mori_theme": theme = value
        case "mori_glassmorphism": glass = value
        default: break
        }
    }
}

extension Color {
    /// Six-digit #rrggbb hex, e.g. #fffbf2.
    init(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        Scanner(string: digits).scanHexInt64(&rgb)
        let r = Double((rgb >> 16) & 0xff) / 255.0
        let g = Double((rgb >> 8) & 0xff) / 255.0
        let b = Double(rgb & 0xff) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
