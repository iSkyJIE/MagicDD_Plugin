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
            // Inset the FOREGROUND content by the safe area, so the
            // header and the last card stay visible at rest and still
            // slide under the translucent bars while scrolling (frosted
            // glass). The web view frame itself is full-bleed (the view
            // ignores the safe area), so the background still runs edge
            // to edge; only the scrollable content is inset. CSS env()
            // cannot do this: it knows the screen safe area but not the
            // host tab bar height.
            webView.scrollView.contentInsetAdjustmentBehavior = .automatic
            // The inset region (top/bottom safe-area bands) is NOT painted
            // by the page body: it shows the scroll view's own background.
            // Capacitor leaves that as systemBackground (pure white), which
            // is why the white strips came back even with a full-bleed
            // frame. Paint it the page's own background color #fffbf2 so
            // the bands blend with the page instead of showing as white.
            webView.backgroundColor = UIColor(red: 1.0, green: 251.0 / 255.0, blue: 242.0 / 255.0, alpha: 1.0)
            webView.scrollView.backgroundColor = UIColor(red: 1.0, green: 251.0 / 255.0, blue: 242.0 / 255.0, alpha: 1.0)
        }

        // window.MoriMainBridge (sniffer, save-to-camera-roll) + the
        // moriNativeBridge message handler, ported from Mori's AppDelegate.
        MoriBridgeManager.shared.attach(to: self)
    }
}
