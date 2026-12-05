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

    /// The web view's vertical scroll offset (points). Updated by
    /// MoriWebViewController from the WKWebView's scroll view. The
    /// custom title bar slides up by this amount (clamped to its own
    /// height) so it follows the scroll: scrolling down slides the
    /// title away gradually, scrolling back to the top brings it
    /// back. The system navigation bar is hidden entirely — the
    /// title is a SwiftUI view we control, so it can move with the
    /// scroll while the rail buttons (system toolbar items) stay
    /// visible. A system nav bar cannot do this: hidesBarsOnSwipe
    /// hides the whole bar including every toolbar item, and a
    /// fixed nav bar bounces/twitches against the web view's scroll.
    @Published public var scrollOffsetY: CGFloat = 0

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

    /// The same tint as a UIColor, for the UIKit tab bar.
    private var tintUIColor: UIColor {
        let entry = Self.bgColors[accent] ?? Self.bgColors["default"]!
        let hex = (theme == "dark") ? entry.dark : entry.light
        return UIColor(hex: hex).withAlphaComponent(0.85)
    }

    /// Push the theme tint into the host's tab bar (the Duo side
    /// rail). The host sets a frosted UITabBarAppearance that
    /// SwiftUI's .toolbarBackground(for: .tabBar) cannot override,
    /// so the rail stays a fixed frosted color unless the UIKit
    /// appearance is replaced. Called whenever accent/theme changes
    /// and once at startup; also rewrites any tab bar already on
    /// screen, since the appearance proxy alone only affects tab
    /// bars created after the call.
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

    /// Re-apply the tab bar tint after a short delay, so it wins
    /// over the host's frosted appearance. A single on-appear call
    /// is NOT enough: the host re-applies its own frosted
    /// UITabBarAppearance after the plugin appears (when its
    /// TabView finishes laying out), which overwrites a tint
    /// applied only once. The delayed re-apply runs after the
    /// host's setup and sticks. Without this the rail stays white
    /// no matter how many times the tint is set on appear.
    public func applyTabBarAppearanceDelayed() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.applyTabBarAppearance()
        }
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
        if key == "mori_accent" || key == "mori_theme" {
            applyTabBarAppearance()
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

extension UIColor {
    /// Six-digit #rrggbb hex, e.g. #d2ea9c.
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
    /// All subviews of a given type, recursively.
    func subviews<T: UIView>(ofType type: T.Type) -> [T] {
        var found: [T] = []
        for sub in subviews {
            if let match = sub as? T { found.append(match) }
            found.append(contentsOf: sub.subviews(ofType: type))
        }
        return found
    }
}
