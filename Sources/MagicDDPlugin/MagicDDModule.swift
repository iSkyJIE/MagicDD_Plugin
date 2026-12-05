import SwiftUI
import GnoixPluginKit

// MARK: - MagicDD module
//
// Implements the host `GnoixModule` contract and nothing else. The module
// itself is a thin shell: its root view hosts MoriWebViewController, which
// runs Mori's REAL web app (MoriWeb/public) on a genuine Capacitor iOS
// bridge. Mori's interface, history, gallery, toolbox and settings all
// live in the web app; there is no native re-implementation here, and no
// separate settings view — the web app has its own settings page.
//
// The root view is a SwiftUI NavigationStack so the module has a NATIVE
// navigation bar (like the Novel reference plugin): the Duo's new
// interface puts the menu there. The toolbar follows Apple's "Raise the
// bar with iPhone Duo" (Tech Talk 111462) exactly:
//   - The new bar is a VERTICAL rail on the side (outer display both
//     orientations, inner display landscape); only the inner display in
//     portrait keeps horizontal bars. It only moves for container-managed
//     bars (NavigationStack/NavigationSplitView/TabView) built with the
//     iOS 27.1+ SDK — custom-drawn bars (including Mori's HTML bottom
//     nav) stay where the page puts them. That is why the menu must be a
//     native toolbar, not web UI.
//   - Back/Close goes at the top with .cancellationAction placement.
//   - The back button is dynamic: it only appears when the web app has
//     somewhere to go back to (MoriWebNavigator.canGoBack — a visible
//     in-page back button, another main page than home, or web-view
//     history). On the home page it stays hidden.
//   - The five pages are individual ToolbarItems (symbol + title), NOT
//     a custom ellipsis Menu: the ellipsis is reserved for the system's
//     own overflow menu, and items overflow bottom-to-top by visibility
//     priority. 首页/历史 are .high so they stay visible longest.
//   - The host does NOT wrap module views in a NavigationStack, so the
//     module must bring its own — see Gnoix ContentView.tabViewBody.

@MainActor
public final class MagicDDModule: GnoixModule {

    public static let descriptor = GnoixModuleDescriptor(
        id: "magicdd",
        title: "魔力",
        iconSystemName: "arrow.down.circle",
        order: 10,
        version: "4.7.0"
    )

    /// Media downloads need a large local cache.
    public static let capabilities: Set<GnoixCapability> = [.largeCache]

    /// Last context handed to a view, kept only for lifecycle logging.
    private var lastContext: GnoixModuleContext?

    public init() {}

    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        lastContext = context
        return AnyView(MagicDDRootView(context: context))
    }

    /// No native settings view: settings live inside the Mori web app.
    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        nil
    }

    public func moduleDidActivate() {
        lastContext?.logger.log("MagicDD module activated", level: .info, tag: "MagicDDPlugin")
    }

    public func moduleDidDeactivate() {
        lastContext?.logger.log("MagicDD module deactivated", level: .info, tag: "MagicDDPlugin")
    }

    public func moduleWillUnload() {
        lastContext?.logger.log("MagicDD module unloading", level: .info, tag: "MagicDDPlugin")
        lastContext = nil
    }
}

// MARK: - Root view (observes the navigator for the back button)
//
// A separate View struct so the toolbar can react to
// MoriWebNavigator.canGoBack: the back button appears only when the web
// app has somewhere to go back to, and disappears on the home page.

private struct MagicDDRootView: View {
    let context: GnoixModuleContext

    @ObservedObject private var navigator = MoriWebNavigator.shared
    @ObservedObject private var navBarTheme = NavBarTheme.shared

    var body: some View {
        ZStack {
            // Full-screen tinted backdrop, edge to edge: this is what
            // paints the strip above the title bar on the outer
            // display. It is a separate ZStack layer (not a
            // .background on the stack), so it is NOT clipped to the
            // stack's safe-area-inset frame — a .background on a
            // safe-area-respecting stack stays inside that frame and
            // leaves the top strip showing the host's white. The
            // NavigationStack on top still respects the safe area, so
            // the title bar stays put and never shifts down.
            navBarTheme.toolbarBackground.ignoresSafeArea()
            NavigationStack {
            MoriWebView(context: context)
                .navigationTitle("魔力")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if navigator.canGoBack {
                        ToolbarItem(placement: .cancellationAction) {
                            Button {
                                MoriWebNavigator.shared.goBack()
                            } label: {
                                Label("返回", systemImage: "chevron.left")
                            }
                        }
                    }
                            // .visibilityPriority is iOS 27+ only (WWDC26);
                            // the plugin still targets iOS 16, so it must live
                            // behind #available or the build fails with
                            // "'visibilityPriority' is only available in iOS
                            // 27.0 or newer" (Build #94, Package plugin, exit 65).
                            // On iOS 27 首页/历史 stay visible longest; below
                            // that the same items appear without a priority.
                            if #available(iOS 27, *) {
                                ToolbarItem {
                                    Button { MoriWebNavigator.shared.go(to: "home") } label: {
                                        Label("首页", systemImage: "house")
                                    }
                                }
                                .visibilityPriority(.high)
                                ToolbarItem {
                                    Button { MoriWebNavigator.shared.go(to: "history") } label: {
                                        Label("历史", systemImage: "clock.arrow.circlepath")
                                    }
                                }
                                .visibilityPriority(.high)
                            } else {
                                ToolbarItem {
                                    Button { MoriWebNavigator.shared.go(to: "home") } label: {
                                        Label("首页", systemImage: "house")
                                    }
                                }
                                ToolbarItem {
                                    Button { MoriWebNavigator.shared.go(to: "history") } label: {
                                        Label("历史", systemImage: "clock.arrow.circlepath")
                                    }
                                }
                            }
                            ToolbarItem {
                                Button { MoriWebNavigator.shared.go(to: "gallery") } label: {
                                    Label("图库", systemImage: "photo")
                                }
                            }
                            ToolbarItem {
                                Button { MoriWebNavigator.shared.go(to: "tools") } label: {
                                    Label("工具箱", systemImage: "wrench.and.screwdriver")
                                }
                            }
                            ToolbarItem {
                                Button { MoriWebNavigator.shared.go(to: "settings") } label: {
                                    Label("设置", systemImage: "gear")
                                }
                            }
                        }
                        // Novel-faithful full-bleed, top and bottom only: the web
                        // view fills the screen vertically and its content scrolls
                        // under the native nav bar and the host tab bar, so both
                        // bars blur the page behind them (frosted glass, like
                        // Novel's books under its bars). The side edges are NOT
                        // ignored — the web view stays inset horizontally so the
                        // content never slides under the Duo side rail (the rail
                        // is a navigation bar, not a frosted overlay; content
                        // under it would be hidden, not blurred). The web view's
                        // contentInset is .never, so the page starts at the top
                        // edge under the bars instead of leaving a blank band.
                        .ignoresSafeArea(edges: [.top, .bottom])
                        // Theme-colored bars in EVERY Duo pose: the tint is
                        // applied to navigationBar, tabBar and bottomBar, not
                        // just the navigation bar. On iPhone Duo the system
                        // presents navigation bar, toolbar and tab bar together
                        // as a vertical rail on the side in most poses (outer
                        // display folded, inner display landscape, and some
                        // inner views); only the inner display in portrait
                        // keeps horizontal bars. The status bar rides in the
                        // rail on the closed display and sits above the nav bar
                        // on the open portrait display. Styling only the
                        // navigation bar themed just the inner-portrait top
                        // bar and left the rail (and the status bar in it)
                        // white. The tint itself is NavBarTheme's
                        // primary-container color at a fixed 0.85 opacity —
                        // translucent, not solid — and it is NOT tied to the
                        // glassmorphism setting, which is a card effect.
                        .toolbarBackground(navBarTheme.toolbarBackground, for: .navigationBar)
                        .toolbarBackground(navBarTheme.toolbarBackground, for: .tabBar)
                        .toolbarBackground(navBarTheme.toolbarBackground, for: .bottomBar)
                }
                // The stack extends to the top edge only: its nav bar and
                // background must reach the very top (the strip above the
                // title bar is the safe-area region, and a
                // safe-area-respecting stack leaves it showing the host's
                // white). Only the top edge is ignored — the bottom and
                // sides still respect the safe area, so the tab bar and
                // the Duo side rail are not disturbed. The ZStack
                // backdrop behind the stack paints the same tint, so the
                // strip and the bar read as one continuous surface.
                .ignoresSafeArea(edges: .top)
        }
        // Extend the theme background under the Duo vertical bars
        // (left/right rails): the user pointed out that the background
        // never reached the rails, and that is the main defect. The
        // rail is a frosted/translucent system bar — it shows whatever
        // background extends under it. Setting the host UITabBar's
        // appearance (applyTabBarAppearance) tints the bar itself, but
        // the background must also EXTEND under it, which is exactly
        // what backgroundExtensionEffect() does (Apple, "Preparing
        // your app for iPhone Duo": "If your view has a hero or
        // background image, extend it under a vertical bar using
        // backgroundExtensionEffect()"). Without it the tint stops at
        // the rail's edge and the rail reads as white. The effect is
        // iOS 26+, the plugin still targets iOS 16, so it is applied
        // through duoBackgroundExtension() below (no-op under 26).
        .duoBackgroundExtension()
        .onAppear {
            // Push the theme tint into the host's tab bar (the Duo
            // side rail) as soon as the plugin appears, not only when
            // a setting changes: the rail is the host's UITabBar,
            // and SwiftUI's .toolbarBackground cannot override the
            // host's frosted UITabBarAppearance. The delayed
            // re-apply is essential, not optional: the host
            // re-applies its own frosted appearance after the plugin
            // appears, so a tint set only once on appear is
            // overwritten and the rail stays white. The 0.5s
            // re-apply runs after the host's setup and sticks.
            navBarTheme.applyTabBarAppearance()
            navBarTheme.applyTabBarAppearanceDelayed()
        }
    }
}

// MARK: - Duo background extension (iOS 26+)
//
// backgroundExtensionEffect() extends a view's background under a
// Duo vertical bar (the side rail). It is iOS 26+, the plugin targets
// iOS 16, so this wrapper applies it only where available and is a
// no-op below iOS 26. The rail is frosted/translucent: without the
// extension the theme tint stops at the rail's edge and the rail
// reads as white; with it the tint shows through the rail.
extension View {
    @ViewBuilder
    func duoBackgroundExtension() -> some View {
        if #available(iOS 26, *) {
            self.backgroundExtensionEffect()
        } else {
            self
        }
    }
}

// MARK: - SwiftUI host for the Capacitor web view
//
// UIViewControllerRepresentable owns the child view-controller lifecycle
// (addChild/didMove) for us; MoriWebViewController's view is the Capacitor
// WKWebView, which fills the module's area.

public struct MoriWebView: UIViewControllerRepresentable {
    let context: GnoixModuleContext

    public init(context: GnoixModuleContext) {
        self.context = context
    }

    public func makeUIViewController(context: Context) -> MoriWebViewController {
        MoriWebViewController()
    }

    public func updateUIViewController(_ uiViewController: MoriWebViewController, context: Context) {
        // Nothing to update: the web app owns its own state.
    }
}
