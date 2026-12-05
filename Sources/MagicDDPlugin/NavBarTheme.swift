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
// The bar color is the accent's --primary-container (from
// public/css/variables.css), at a fixed 0.85 opacity — translucent,
// not solid. --primary-container is the VISIBLE tint the palette cards
// show; --bg-color is near-white for every accent, so using it made the
// bar read as white (the #125 bug). The glass setting is a CARD effect
// (it controls card backgrounds and blur in the web app); it must NOT
// control the nav bar, so the bar opacity is a fixed 0.85, not the
// glass opacity.
//
// The Duo side rail is the host's UITabBar, and SwiftUI's
// .toolbarBackground cannot override the host's frosted
// UITabBarAppearance — so the tint is pushed into the host tab bar with
// UIKit (applyTabBarAppearance), and re-applied 0.5s later
// (applyTabBarAppearanceDelayed) because the host re-applies its own
// frosted appearance after the plugin appears and overwrites a tint
// set only once.

@MainActor
public final class NavBarTheme: ObservableObject {

    public static let shared = NavBarTheme()

    /// Mori accent id: default, mint, olive, rose, ocean, lavender,
    /// amber, slate. Stored in localStorage as mori_accent.
    @Published public var accent: String = "default"

    /// Mori theme: light or dark. Stored as mori_theme.
    @Published public var theme: String = "light"

    /// Mori glassmorphism: off, subtle, deep. Stored as
    /// mori_glassmorphism. Tracked here because the bridge reports it,
    /// but the nav bar does NOT use it — glass is a card effect.
    @Published public var glass: String = "subtle"

    private init() {}

    /// Primary-container color per accent, from public/css/variables.css:
    /// light is the [data-accent] --primary-container, dark is the
    /// [data-theme="dark"][data-accent] --primary-container. This is
    /// the visible tint the palette cards show — the color the bar
    /// must use. (--bg-color is near-white for every accent and made
    /// the bar read as white; never use it for the bar.)
    private static let containerColors: [String: (light: String, dark: String)] = [
        "default": ("#e6e1d3", "#2e2c27"),
        "mint": ("#b9e8d7", "#1f4f40"),
        "olive": ("#d2ea9c", "#394d0e"),
        "rose": ("#ffd9de", "#6b2934"),
        "ocean": ("#cce5fa", "#164266"),
        "lavender": ("#e1d9fc", "#3d2f78"),
        "amber": ("#ffdcc2", "#66340c"),
        "slate": ("#d3e0ea", "#293945"),
    ]

    /// The current accent's primary-container hex for the current theme.
    /// Unknown accents fall back to default.
    private var containerHex: String {
        let entry = Self.containerColors[accent] ?? Self.containerColors["default"]!
        return (theme == "dark") ? entry.dark : entry.light
    }

    /// The toolbar background: the current accent's primary-container
    /// color at a FIXED 0.85 opacity — translucent, not solid, and
    /// NOT tied to the glassmorphism setting (glass is a card effect).
    public var toolbarBackground: Color {
        let hex = containerHex
        return Color(hex: hex).opacity(0.85)
    }

    /// The same tint as a UIColor, at 0.85 alpha, for the host tab bar.
    private var tintUIColor: UIColor {
        UIColor(hex: containerHex).withAlphaComponent(0.85)
    }

    /// Push the theme tint into the host's tab bar (the Duo side rail).
    /// SwiftUI's .toolbarBackground cannot override the host's frosted
    /// UITabBarAppearance, so this sets the appearance with UIKit and
    /// also rewrites the appearance of any UITabBar already on screen.
    public func applyTabBarAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = tintUIColor
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                for tabBar in window.subviews(ofType: UITabBar.self) {
                    tabBar.standardAppearance = appearance
                    tabBar.scrollEdgeAppearance = appearance
                }
            }
        }
    }

    /// Re-apply the tab bar tint 0.5s later: the host re-applies its
    /// own frosted UITabBarAppearance after the plugin appears, so a
    /// tint set only once on appear is overwritten and the rail stays
    /// white. The delayed re-apply runs after the host's setup and
    /// sticks.
    public func applyTabBarAppearanceDelayed() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.applyTabBarAppearance()
        }
    }

    /// Apply one setting pushed from the web app (mori_accent,
    /// mori_theme, mori_glassmorphism). Anything else is ignored. An
    /// accent or theme change re-pushes the tint into the host tab bar
    /// immediately, so the rail follows the palette.
    public func update(key: String, value: String) {
        switch key {
        case "mori_accent":
            accent = value
            applyTabBarAppearance()
        case "mori_theme":
            theme = value
            applyTabBarAppearance()
        case "mori_glassmorphism":
            glass = value
        default: break
        }
    }
}

extension Color {
    /// Six-digit #rrggbb hex, e.g. #e6e1d3.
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

extension UIColor {
    /// Six-digit #rrggbb hex, e.g. #e6e1d3.
    convenience init(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        Scanner(string: digits).scanHexInt64(&rgb)
        let r = CGFloat((rgb >> 16) & 0xff) / 255.0
        let g = CGFloat((rgb >> 8) & 0xff) / 255.0
        let b = CGFloat(rgb & 0xff) / 255.0
        self.init(red: r, green: g, blue: b, alpha: 1.0)
    }
}

extension UIView {
    /// All descendant views of the given type, recursively.
    func subviews<T: UIView>(ofType type: T.Type) -> [T] {
        var found: [T] = []
        for subview in subviews {
            if let match = subview as? T {
                found.append(match)
            }
            found.append(contentsOf: subview.subviews(ofType: type))
        }
        return found
    }
}
