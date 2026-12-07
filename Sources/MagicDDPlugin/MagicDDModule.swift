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
// bar with iPhone Duo" (Tech Talk 111462) exactly.
//   - The bar has NO title: the user asked for the title bar to be
//     removed (Mori's own interface already has a title), but the
//     navigation bar itself — with its buttons — and the status bar
//     stay. So no title modifier is set on the web view here.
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
        version: "4.8.0"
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

    var body: some View {
        // GeometryReader makes the container size an explicit input to
        // the web view. #169 tried to reflow from
        // viewDidLayoutSubviews, but that never fired with a new size:
        // SwiftUI does not reliably resize a
        // UIViewControllerRepresentable's view when the Duo folds,
        // unfolds or rotates, so the WKWebView's bounds stayed at the
        // width the page first loaded at (outer portrait) and the
        // layout viewport never updated — the page, the classic nav
        // bar and the floating buttons all stayed stuck at the narrow
        // width on every wider form. With the size as an input,
        // SwiftUI calls updateUIViewController whenever it changes,
        // and the controller's view is forced to the container size,
        // so the viewport follows and the CSS media queries
        // re-evaluate. The reader itself ignores the safe area, so
        // geo.size is the full container size (the web view's
        // background must still extend under the bars; the content
        // stays in the safe area via CSS env()).
        GeometryReader { geo in
            NavigationStack {
                MoriWebView(context: context, size: geo.size)
                    // Size the representable explicitly from the
                    // GeometryReader: SwiftUI's layout system is the
                    // source of truth for the hosting view's frame, and
                    // an explicit frame makes it resize the view
                    // controller's view when the container changes
                    // (fold/unfold/rotate) instead of leaving it at
                    // the size it was created with. updateUIViewController
                    // still forces the frame as a second trigger.
                    .frame(width: geo.size.width, height: geo.size.height)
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
                // WeChat 原则：只让背景延伸，内容不延伸。web view 全边
                // 铺满屏幕，它的背景色（#fffbf2）一直延伸到导航栏、
                // 状态栏和 Duo 侧栏下面；内容靠 CSS 的
                // env(safe-area-inset-*) 内边距留在安全区里，不会滑到
                // 栏下面被遮住（侧栏是导航栏不是磨砂盖，内容在下面是
                // 被遮住不是被模糊）。contentInset 是 .never，页面从
                // 顶边开始，顶部的留白只由 CSS 的 env() 内边距给。
                .ignoresSafeArea()
                // No toolbar background: the top bar is empty in every
                // form (the title is gone and the buttons live in the
                // side rail), so a frosted background here only paints
                // a leftover empty strip where the title bar used to
                // be. Hiding it removes the strip; the buttons stay in
                // the rail.
                .toolbarBackground(.hidden, for: .navigationBar)
        }
        // The stack's frame extends into the safe area and its #fffbf2
        // background paints behind the web view, so no band ever shows
        // the host's pure white.
        .ignoresSafeArea()
        .background(
            Color(red: 1.0, green: 251.0 / 255.0, blue: 242.0 / 255.0)
                .ignoresSafeArea()
        )
        }
        .ignoresSafeArea()
    }
}

// MARK: - SwiftUI host for the Capacitor web view
//
// UIViewControllerRepresentable owns the child view-controller lifecycle
// (addChild/didMove) for us; MoriWebViewController's view is the Capacitor
// WKWebView, which fills the module's area.

public struct MoriWebView: UIViewControllerRepresentable {
    let context: GnoixModuleContext
    /// Container size from the GeometryReader in MagicDDRootView.
    /// Making it an input is the point: SwiftUI calls
    /// updateUIViewController whenever it changes (fold/unfold/
    /// rotate), which is the only reliable hook to resize the
    /// controller's view.
    let size: CGSize

    public init(context: GnoixModuleContext, size: CGSize) {
        self.context = context
        self.size = size
    }

    public func makeUIViewController(context: Context) -> MoriWebViewController {
        MoriWebViewController()
    }

    public func updateUIViewController(_ uiViewController: MoriWebViewController, context: Context) {
        // Force the controller's view (the WKWebView) to the container
        // size. SwiftUI does not reliably resize a
        // UIViewControllerRepresentable's view on its own, so without
        // this the web view keeps the bounds it was created with and
        // the layout viewport stays at the first-loaded width. The
        // frame set here IS the size SwiftUI computed for this view,
        // so it does not fight the layout system; the guard skips
        // redundant work. The #169 viewDidLayoutSubviews reflow stays
        // as a second trigger for resizes that come through UIKit.
        guard size.width > 0, size.height > 0 else { return }
        guard let view = uiViewController.view else { return }
        guard view.bounds.size != size else { return }
        view.frame = CGRect(origin: .zero, size: size)
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }
}
