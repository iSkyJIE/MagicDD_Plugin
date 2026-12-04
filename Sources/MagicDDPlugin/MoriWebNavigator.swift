import Foundation
import WebKit

// MARK: - Bridge from the native navigation bar to the web app
//
// The module's root view is a SwiftUI NavigationStack whose toolbar holds
// the menu (Mori's five pages) and the back button. Those are native
// controls, so they cannot call the web app's module-scoped JS functions
// (app.js is a <script type="module">; switchPage() is not on window).
// Instead they drive the page the same way Mori's own UI does: by clicking
// its bottom-nav items (see js/app.js, which wires .nav-item clicks to
// switchPage(), and js/modules/history.js, which already clicks
// .nav-item[data-page="home"] from inside the app). Clicking preserves the
// privacy-lock flow — switchPage() still runs biometric verification for
// gallery/history/settings when the lock is on.
//
// Back: Mori has no history API (no pushState/popstate/goBack anywhere in
// its JS). "Back" inside the web app is its own in-page back buttons:
// .tool-view-back-btn (tool detail views) and .back-btn-settings (settings
// sub-pages). The native back button clicks the visible one; if none is
// visible it returns to the home page; only if the web view itself has
// back/forward history (it normally does not) it uses goBack().

@MainActor
public final class MoriWebNavigator {

    public static let shared = MoriWebNavigator()

    private weak var webView: WKWebView?

    private init() {}

    /// Called from MoriWebViewController.capacitorDidLoad(), once the
    /// Capacitor bridge has created the WKWebView. Weak: the view
    /// controller owns the web view, this only borrows it.
    public func attach(webView: WKWebView?) {
        self.webView = webView
    }

    /// Switch to one of Mori's five main pages: home, gallery, tools,
    /// history, settings. (The page id is substituted with
    /// replacingOccurrences instead of string interpolation, so this file
    /// contains no backslash — the web editor has eaten backslashes
    /// before; see the package-plugin.sh incident, 2026-12-03.)
    public func go(to page: String) {
        let js = """
        document.querySelector('.nav-item[data-page="PAGE"]')?.click();
        """.replacingOccurrences(of: "PAGE", with: page)
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    /// Mori's back, in order: (1) click the visible in-page back button
    /// (tool detail or settings sub-page), (2) return to the home page
    /// when on another main page, (3) web-view history as a last resort.
    public func goBack() {
        let js = """
        (() => {
          const buttons = document.querySelectorAll('.tool-view-back-btn, .back-btn-settings');
          for (const button of buttons) {
            if (button.offsetParent !== null) { button.click(); return 'back-button'; }
          }
          const active = document.querySelector('.nav-item.active');
          if (active && active.getAttribute('data-page') !== 'home') {
            document.querySelector('.nav-item[data-page="home"]')?.click();
            return 'home';
          }
          return 'noop';
        })()
        """
        webView?.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self = self else { return }
            if (result as? String) == "noop" {
                self.webView?.goBack()
            }
        }
    }
}
