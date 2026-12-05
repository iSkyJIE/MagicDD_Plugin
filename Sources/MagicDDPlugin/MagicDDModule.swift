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
        // The stack itself respects the safe area (no .ignoresSafeArea()
        // on the NavigationStack): the nav bar must stay put under the
        // top safe area. Ignoring safe area here let the title bar
        // start at the very top edge and then shift down a bit once
        // the system applied the safe area, which exposed a white gap
        // above it on the outer display. The web view still extends
        // full-bleed vertically through its own .ignoresSafeArea, and
        // the tinted background below still extends to the edges
        // through its own .ignoresSafeArea, so nothing else changes.
        .background(navBarTheme.toolbarBackground.ignoresSafeArea())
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
