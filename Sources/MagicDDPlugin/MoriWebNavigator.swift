import Combine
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
//
// The back button is dynamic (canGoBack): the toolbar shows it only when
// the page has somewhere to go back to. The web app never tells native
// code when it navigates (in-page navigation fires no event the bridge
// sees), so the state is re-read from the page on a short poll plus
// right after every native-driven navigation.

@MainActor
public final class MoriWebNavigator: ObservableObject {

    public static let shared = MoriWebNavigator()

    /// Whether the native back button should be shown. True when the web
    /// app has somewhere to go back to; false on the home page.
    @Published public var canGoBack = false

    /// Whether the native navigation bar should show a title. True only
    /// once the web app's own header title has scrolled out of view;
    /// while the web header is visible the native title stays hidden, so
    /// the two never duplicate. The web header is global (outside the
    /// page divs), so this works on every page.
    @Published public var showNavTitle = false

    /// The current main page's title for the native navigation bar, so
    /// the bar shows the page you are on (图库 / 工具箱 / 历史 / 设置)
    /// instead of the app name on every page. Home shows the app name.
    @Published public var currentPageTitle = "魔力"

    /// Whether the native navigation bar should be hidden. On compact
    /// screens (the Duo outer screen and regular iPhones) the bar hides
    /// while scrolling down and reappears when scrolling up or at the
    /// top, so the content gets the full screen instead of the bar
    /// always occupying the top.
    @Published public var isNavBarHidden = false

    private var lastScrollY: Double = 0

    private weak var webView: WKWebView?
    private var pollTimer: Timer?

    private init() {}

    /// Called from MoriWebViewController.capacitorDidLoad(), once the
    /// Capacitor bridge has created the WKWebView. Weak: the view
    /// controller owns the web view, this only borrows it.
    public func attach(webView: WKWebView?) {
        pollTimer?.invalidate()
        pollTimer = nil
        self.webView = webView
        refreshCanGoBack()
        refreshHeaderVisibility()
        refreshCurrentPage()
        refreshScrollDirection()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshCanGoBack()
            self?.refreshHeaderVisibility()
            self?.refreshCurrentPage()
            self?.refreshScrollDirection()
        }
    }

    /// Re-read the back state from the page: a visible in-page back
    /// button, or a main page other than home. Web-view history counts
    /// too (it normally has none — Mori is a SPA).
    public func refreshCanGoBack() {
        guard let webView = webView else {
            canGoBack = false
            return
        }
        let js = """
        (() => {
          const buttons = document.querySelectorAll('.tool-view-back-btn, .back-btn-settings');
          for (const button of buttons) {
            if (button.offsetParent !== null) { return true; }
          }
          const active = document.querySelector('.nav-item.active');
          if (active && active.getAttribute('data-page') !== 'home') { return true; }
          return false;
        })()
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self = self else { return }
            self.canGoBack = (result as? Bool) == true || (self.webView?.canGoBack == true)
        }
    }

    /// Re-read whether the web header title is still visible: the native
    /// title takes over only once the web h1 has scrolled fully past the
    /// top of the viewport.
    public func refreshHeaderVisibility() {
        guard let webView = webView else {
            showNavTitle = false
            return
        }
        let js = """
        (() => {
          const title = document.querySelector('header.mori-header h1');
          if (title === null) { return false; }
          return title.getBoundingClientRect().bottom <= 0;
        })()
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self = self else { return }
            self.showNavTitle = (result as? Bool) == true
        }
    }

    /// Re-read which main page is active, so the native title can show
    /// the current page name instead of the app name on every page.
    public func refreshCurrentPage() {
        guard let webView = webView else {
            currentPageTitle = "魔力"
            return
        }
        let js = """
        (() => {
          const active = document.querySelector('.nav-item.active');
          if (active === null) { return 'home'; }
          return active.getAttribute('data-page') || 'home';
        })()
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self = self else { return }
            let page = (result as? String) ?? "home"
            switch page {
            case "gallery": self.currentPageTitle = "图库"
            case "tools": self.currentPageTitle = "工具箱"
            case "history": self.currentPageTitle = "历史"
            case "settings": self.currentPageTitle = "设置"
            default: self.currentPageTitle = "魔力"
            }
        }
    }

    /// Re-read the scroll position and update the bar visibility: hide
    /// while scrolling down, show when scrolling up or at the top. A
    /// small threshold keeps tiny scroll jitter from flickering the bar.
    public func refreshScrollDirection() {
        guard let webView = webView else {
            isNavBarHidden = false
            return
        }
        webView.evaluateJavaScript("window.scrollY") { [weak self] result, _ in
            guard let self = self else { return }
            let y = (result as? Double) ?? 0
            if y <= 0 {
                self.isNavBarHidden = false
            } else if y > self.lastScrollY + 8 {
                self.isNavBarHidden = true
            } else if y < self.lastScrollY - 8 {
                self.isNavBarHidden = false
            }
            self.lastScrollY = y
        }
    }

    /// Re-check shortly after a navigation, once the DOM has settled.
    /// The poll would catch it anyway; this just makes the button
    /// appear/disappear promptly after a menu tap or a back tap.
    private func scheduleRefresh() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.refreshCanGoBack()
            self?.refreshHeaderVisibility()
            self?.refreshCurrentPage()
            self?.refreshScrollDirection()
        }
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
        scheduleRefresh()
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
        scheduleRefresh()
    }
}
