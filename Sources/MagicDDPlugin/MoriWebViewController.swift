import Foundation
import Capacitor
import CapacitorFilesystem
import CapacitorShare
import CapacitorClipboard
import CapacitorHaptics
import CapacitorNetwork
import CapacitorApp
import CapgoCapacitorNativeBiometric

// MARK: - Mori web view controller
//
// The plugin is a thin native shell around Mori's REAL web app. This
// CAPBridgeViewController subclass hosts MoriWeb/public (staged by
// scripts/fetch-mori-web.sh from upstream main) on a genuine Capacitor iOS
// bridge, so the interface and every feature — home/resolve/download,
// history, gallery, toolbox, settings, sniffer — are Mori itself.
//
// How it fits together:
//   - instanceDescriptor() points the bridge at the framework bundle's
//     MoriWeb/public + MoriWeb/capacitor.config.json (see
//     InstanceDescriptor.init(at:configuration:cordovaConfiguration:)).
//   - loadView() (final, in Capacitor) creates the bridge with
//     autoRegisterPlugins=true. Auto-registration reads
//     Bundle.main/capacitor.config.json for a packageClassList —
//     Bundle.main is the Gnoix host app, which has none — so only the
//     4 built-ins (Http, Console, WebView, Cookies) are registered.
//   - capacitorDidLoad() (called right after bridge creation, before the
//     page loads) explicitly registers every plugin Mori's web app uses
//     via registerPluginInstance, which has no auto-register guard and
//     exports the plugin JS. It also attaches MoriBridgeManager.
//   - The MoriMainBridge wiring lives in MoriBridgeManager.attach, called
//     from capacitorDidLoad(): prepareWebView() replaces the configuration's
//     userContentController with the bridge delegation controller AFTER
//     webViewConfiguration(for:) returns, so handlers added in that
//     override would be discarded. Attaching to the live web view's
//     configuration.userContentController in capacitorDidLoad() is the
//     hook that actually survives, and it still runs before loadWebView().
//
// Plugins NOT registered, deliberately:
//   - Media (CapacitorCommunityMedia): its iOS class does not conform to
//     CAPBridgedPlugin (no jsName/pluginMethods), so it cannot be
//     registered at all — and Mori's JS never calls its methods; it only
//     reads .url/.type data properties. Mori on iOS has no Media either.
//   - Toast / StatusBar / MoriSecurity: no iOS native implementation in
//     Mori's repo; the JS guards every use with optional chaining.

// NOTE: this class is public because the module's SwiftUI view hosts it
// through UIViewControllerRepresentable (see MagicDDModule.MoriWebView).

public final class MoriWebViewController: CAPBridgeViewController {

    /// Set once the file-URL fallback below has been tried for this web
    /// view, so a still-blank page does not loop reload / file-load.
    private var didTryFileURLFallback = false

    /// The staged Mori web app root inside this framework bundle:
    /// MagicDDPlugin.framework/MoriWeb/public (folder reference, copied
    /// by the Xcode Resources phase; created by fetch-mori-web.sh).
    static func webRootURL() -> URL? {
        Bundle(for: MoriWebViewController.self).resourceURL?
            .appendingPathComponent("MoriWeb/public", isDirectory: true)
    }

    /// Mori's Capacitor config, staged next to the web app.
    static func configURL() -> URL? {
        Bundle(for: MoriWebViewController.self).resourceURL?
            .appendingPathComponent("MoriWeb/capacitor.config.json")
    }

    override public func instanceDescriptor() -> InstanceDescriptor {
        if let webRoot = Self.webRootURL(),
           FileManager.default.fileExists(atPath: webRoot.path) {
            // appStartPath stays nil, so the bridge loads index.html from
            // the web root, exactly like Mori's own iOS app.
            return InstanceDescriptor(at: webRoot,
                                      configuration: Self.configURL(),
                                      cordovaConfiguration: nil)
        }
        // MoriWeb/ missing (fetch step skipped): fall back to the default
        // descriptor so the failure surfaces as Capacitor's load error
        // instead of crashing here.
        return super.instanceDescriptor()
    }

    override public func capacitorDidLoad() {
        super.capacitorDidLoad()

        // Mori's web app reads these off window.Capacitor.Plugins
        // (public/js/utils/plugins.js, synced on DOMContentLoaded and
        // deviceready). Verified against the upstream JS: Filesystem,
        // Share, Clipboard, Haptics, Network, App, NativeBiometric.
        // CapacitorHttp/Cookies/Console/WebView are built-ins and need no
        // registration.
        if let bridge = bridge {
            bridge.registerPluginInstance(FilesystemPlugin())
            bridge.registerPluginInstance(SharePlugin())
            bridge.registerPluginInstance(ClipboardPlugin())
            bridge.registerPluginInstance(HapticsPlugin())
            bridge.registerPluginInstance(NetworkPlugin())
            bridge.registerPluginInstance(AppPlugin())
            bridge.registerPluginInstance(NativeBiometricPlugin())
        }

        // The native navigation bar (see MagicDDModule) drives the web app
        // through MoriWebNavigator; hand it the live web view. self.webView
        // is set by prepareWebView() before capacitorDidLoad() runs.
        if let webView = self.webView {
            MoriWebNavigator.shared.attach(webView: webView)
            // Novel-faithful full-bleed (see MagicDDModule): the web view
            // fills the whole screen and its content scrolls under the
            // native nav bar and the host tab bar, so both bars blur the
            // page behind them (frosted glass). Content inset is .never,
            // set explicitly here: the page starts at the top edge under
            // the bars instead of leaving a blank band, and the page's own
            // env() padding in duo.css handles the safe area. (.automatic
            // would inset the content below the bars and kill the frosted
            // effect.) The web view and its scroll view are painted the
            // page color #fffbf2 so no pure-white edge ever shows.
            webView.scrollView.contentInsetAdjustmentBehavior = .never
            webView.backgroundColor = UIColor(red: 1.0, green: 251.0 / 255.0, blue: 242.0 / 255.0, alpha: 1.0)
            webView.scrollView.backgroundColor = UIColor(red: 1.0, green: 251.0 / 255.0, blue: 242.0 / 255.0, alpha: 1.0)
        }

        // window.MoriMainBridge (sniffer, save-to-camera-roll) + the
        // moriNativeBridge message handler, ported from Mori's AppDelegate.
        MoriBridgeManager.shared.attach(to: self)
    }

    // Switch-back reload: switching to another plugin and back often

    /// Last laid-out size of this controller's view. The Duo changes the
    /// container width when the user rotates, folds or unfolds (outer
    /// portrait 466pt, outer landscape 678pt, inner portrait 626pt,
    /// inner landscape 951pt), and the page's fluid layout (duo.css
    /// .app-container max-width: 100% + the 550px/750px column
    /// breakpoints) only adapts if the web view's layout viewport
    /// follows the new size. A WKWebView hosted through
    /// UIViewControllerRepresentable inside the host's TabView does not
    /// always reflow the page when its bounds change, so the layout
    /// stays stuck at the width the page first loaded at and the wider
    /// forms show a narrow column with empty margins. On every real
    /// size change, force the web view to lay out at the new bounds and
    /// tell the page the viewport changed, so the CSS media queries
    /// re-evaluate and the columns adapt. This never reloads the page,
    /// so the user's place in the app is kept.
    private var lastLayoutSize: CGSize = .zero

    override public func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0, size != lastLayoutSize else { return }
        lastLayoutSize = size
        guard let webView = webView else { return }
        webView.scrollView.setNeedsLayout()
        webView.scrollView.layoutIfNeeded()
        webView.evaluateJavaScript("window.dispatchEvent(new Event('resize'));", completionHandler: nil)
    }

    /// Rotation / fold / unfold: the system calls this with the size
    /// the view is transitioning TO, which is the one reliable hook
    /// that fires on every form change whether or not SwiftUI's
    /// update cycle runs. Force the web view to that size here (it is
    /// the size the system is moving to, so this does not fight the
    /// transition) and reflow the page once the transition completes,
    /// so the layout viewport follows the new form instead of staying
    /// at the width the page first loaded at.
    override public func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        guard size.width > 0, size.height > 0 else { return }
        guard let webView = webView else { return }
        webView.frame = CGRect(origin: .zero, size: size)
        coordinator.animate(alongsideTransition: nil) { _ in
            webView.scrollView.setNeedsLayout()
            webView.scrollView.layoutIfNeeded()
            webView.evaluateJavaScript("window.dispatchEvent(new Event('resize'));", completionHandler: nil)
        }
    }
    // leaves this web view blank. The Capacitor bridge already reloads
    // on web-content-process termination, but that does not cover every
    // blank state (a failed load, a discarded page, a view controller
    // the host recreated without a fresh load). So every time this view
    // appears, if the web view is idle (not mid-load) and the Mori app
    // root is missing from the page, reload it. The isLoading guard
    // keeps the first appearance from double-loading while the page is
    // still coming up, and a loaded page is never reloaded, so the
    // user's place in the app is preserved.
    override public func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let webView = webView else { return }
        // Re-read the theme settings on every appear, so the native nav
        // bar is in sync with the palette/glass the user picked — this
        // covers a slow first load (the delayed read in attach may have
        // fired too early) and a switch-back after the settings changed
        // elsewhere. Cheap and idempotent: unchanged values re-assign
        // the same strings.
        MoriBridgeManager.shared.readThemeSettings(from: webView)
        guard !webView.isLoading else { return }
        // Let the web view settle after re-appearing. A tab switch
        // re-attaches it to the window; checking immediately can catch
        // the JS context before it is ready, return false, and trigger
        // a needless reload — the user sees a flash and the page
        // reassembling, while a native plugin (Novel) switches
        // instantly. A short settle delay lets a loaded page report
        // itself, so only a genuinely blank page reloads.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self = self, let webView = self.webView, !webView.isLoading else { return }
            webView.evaluateJavaScript("document.querySelector('.app-container') !== null") { [weak self] result, _ in
            guard let self = self else { return }
            if (result as? Bool) == true { return }
            // Page is blank. First retry the normal load (covers the
            // transient switch-back blank on iPhone). If it is still
            // blank a moment later, the Capacitor custom-scheme handler
            // is not serving the page on this device (seen on iPad: the
            // file is in the bundle and the load is attempted, but the
            // page stays white). Fall back to loading index.html
            // straight from disk via a file URL, which bypasses the
            // scheme handler; the native bridges (Capacitor plugins +
            // MoriMainBridge) are message handlers on the web view and
            // work with a file URL, and relative assets resolve inside
            // the web root.
            self.webView?.reload()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self = self, let webView = self.webView, !webView.isLoading, !self.didTryFileURLFallback else { return }
                webView.evaluateJavaScript("document.querySelector('.app-container') !== null") { [weak self] result, _ in
                    guard let self = self, let webView = self.webView else { return }
                    if (result as? Bool) == true { return }
                    self.didTryFileURLFallback = true
                    if let webRoot = Self.webRootURL() {
                        let indexURL = webRoot.appendingPathComponent("index.html")
                        if FileManager.default.fileExists(atPath: indexURL.path) {
                            webView.loadFileURL(indexURL, allowingReadAccessTo: webRoot)
                        }
                    }
                }
            }
            }
        }
    }
}
