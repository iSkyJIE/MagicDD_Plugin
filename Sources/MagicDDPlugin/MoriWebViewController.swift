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

    /// KVO observation of the web view's scroll offset. Drives the
    /// custom title bar (see MagicDDRootView): as the user scrolls
    /// down, the title slides away gradually; scrolling back to the
    /// top brings it back. KVO is used instead of setting a scroll
    /// view delegate because Capacitor owns the delegate — replacing
    /// it would break the bridge's scroll handling. The observation
    /// invalidates itself when this controller is deallocated.
    private var scrollObservation: NSKeyValueObservation?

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
            // Track the scroll offset for the custom title bar: the
            // title slides up as the page scrolls down and returns
            // when the page is back at the top. Clamped to >= 0
            // (a pull-down overscroll must not push the title down).
            // Runs on the main thread; NavBarTheme is @MainActor so
            // the assignment is safe from this KVO callback.
            scrollObservation = webView.scrollView.observe(\.contentOffset, options: [.new]) { _, change in
                let y = change.newValue?.y ?? 0
                Task { @MainActor in
                    NavBarTheme.shared.scrollOffsetY = max(0, y)
                }
            }
        }

        // window.MoriMainBridge (sniffer, save-to-camera-roll) + the
        // moriNativeBridge message handler, ported from Mori's AppDelegate.
        MoriBridgeManager.shared.attach(to: self)
    }

    // Switch-back reload: switching to another plugin and back often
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
        webView.evaluateJavaScript("document.querySelector('.app-container') !== null") { [weak self] result, _ in
            if (result as? Bool) != true {
                self?.webView?.reload()
            }
        }
    }
}
