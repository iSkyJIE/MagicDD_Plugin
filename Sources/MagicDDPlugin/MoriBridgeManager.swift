import UIKit
import WebKit
import Capacitor
import Photos

// MARK: - Mori Native Bridge Manager
//
// Ported from Mori's iOS app (coflyn/Mori, ios/App/App/AppDelegate.swift,
// MoriBridgeManager). In Mori's app the manager attaches to the
// CAPBridgeViewController from the AppDelegate; here MoriWebViewController
// attaches it in capacitorDidLoad(), i.e. after the bridge (and its web
// view) exist but before the page loads.
//
// The bridge defines window.MoriMainBridge in the page:
//   - openSnifferBrowser(url)  -> presents MoriSnifferViewController
//   - saveToCameraRoll(path)   -> PHPhotoLibrary add-only save
//   - scanMediaFile(path)      -> same, gated on mori_save_to_photos
//   - saveSetting(key, value)  -> native theme store (NavBarTheme).
//     Mori's web app calls this itself whenever a setting changes
//     (syncSettingToNative in public/js/modules/settings/nativeSync.js):
//     mori_accent on palette tap, mori_theme on the dark toggle, and
//     mori_glassmorphism through setupCustomSelect. Without it the
//     calls fail silently (the JS wraps them in try/catch) and native
//     code never learns the theme changed.
//
// Deliberately NOT defined: httpRequestAsync. Mori's iOS app does not
// define it either; the scraper engine (public/js/scrapers/httpHelper.js)
// falls back to CapacitorHttp/fetch exactly like Mori on iOS.
//
// GPL-3.0-or-later, as part of this Mori-derived plugin.

final class MoriBridgeManager: NSObject, WKScriptMessageHandler {
    static let shared = MoriBridgeManager()
    private weak var bridgeViewController: CAPBridgeViewController?
    // The web view the handler + user script are wired into. Each
    // WKWebView has its own userContentController, so a new web view
    // (new view controller, e.g. after switching Gnoix containers and
    // back) needs wiring again; a one-time flag blocked that and the new
    // web view never got window.MoriMainBridge.
    private weak var attachedWebView: WKWebView?

    /// Wire the `moriNativeBridge` message handler and the
    /// window.MoriMainBridge user script into the bridge web view.
    /// Called from MoriWebViewController.capacitorDidLoad(). At that point
    /// loadView has already created the web view, so no view forcing is
    /// needed (unlike Mori's AppDelegate attach path). Re-runs when the
    /// view controller is recreated — same web view is skipped, a new one
    /// is wired.
    func attach(to vc: CAPBridgeViewController) {
        self.bridgeViewController = vc
        guard let webView = vc.webView else { return }
        guard attachedWebView !== webView else { return }
        attachedWebView = webView

        webView.configuration.userContentController.add(self, name: "moriNativeBridge")

        let bridgeScript = """
        (function() {
            window.MoriMainBridge = window.MoriMainBridge || {};
            window.MoriMainBridge.openSnifferBrowser = function(url) {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.moriNativeBridge) {
                    window.webkit.messageHandlers.moriNativeBridge.postMessage({ action: 'openSnifferBrowser', url: String(url || '') });
                }
            };
            window.MoriMainBridge.saveToCameraRoll = function(path) {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.moriNativeBridge) {
                    window.webkit.messageHandlers.moriNativeBridge.postMessage({ action: 'saveToCameraRoll', path: String(path || '') });
                }
            };
            window.MoriMainBridge.scanMediaFile = function(path) {
                var enabled = localStorage.getItem('mori_save_to_photos') !== 'false';
                if (enabled && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.moriNativeBridge) {
                    window.webkit.messageHandlers.moriNativeBridge.postMessage({ action: 'saveToCameraRoll', path: String(path || '') });
                }
            };
            window.MoriMainBridge.saveSetting = function(key, val) {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.moriNativeBridge) {
                    window.webkit.messageHandlers.moriNativeBridge.postMessage({ action: 'saveSetting', key: String(key || ''), value: String(val || '') });
                }
            };
        })();
        """
        let userScript = WKUserScript(source: bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        webView.configuration.userContentController.addUserScript(userScript)
        webView.evaluateJavaScript(bridgeScript, completionHandler: nil)

        // The web app only pushes saveSetting on CHANGE, never on load,
        // so read the stored theme once the page is up. A short delay
        // lets the local page load and apply its settings first; the
        // view controller also re-reads on every appear (see
        // MoriWebViewController.viewDidAppear), which covers a slow load
        // and a switch-back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak webView] in
            guard let webView = webView else { return }
            self?.readThemeSettings(from: webView)
        }
    }

    /// Read the theme settings the page already has (accent, theme,
    /// glass) and push them into NavBarTheme. Safe to call repeatedly:
    /// unchanged values just re-assign the same strings.
    func readThemeSettings(from webView: WKWebView) {
        let js = """
        (function() {
          var theme = localStorage.getItem('mori_theme') || 'light';
          if (theme === 'system') {
            theme = window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
          }
          return JSON.stringify({
            accent: localStorage.getItem('mori_accent') || 'default',
            theme: theme,
            glass: localStorage.getItem('mori_glassmorphism') || 'subtle'
          });
        })()
        """
        webView.evaluateJavaScript(js) { result, _ in
            guard let json = result as? String,
                  let data = json.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return }
            Task { @MainActor in
                if let accent = dict["accent"] { NavBarTheme.shared.update(key: "mori_accent", value: accent) }
                if let theme = dict["theme"] { NavBarTheme.shared.update(key: "mori_theme", value: theme) }
                if let glass = dict["glass"] { NavBarTheme.shared.update(key: "mori_glassmorphism", value: glass) }
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "moriNativeBridge",
              let dict = message.body as? [String: Any],
              let action = dict["action"] as? String else { return }

        if action == "openSnifferBrowser", let url = dict["url"] as? String {
            openSnifferBrowser(initialUrl: url)
        } else if action == "saveToCameraRoll", let path = dict["path"] as? String {
            saveToCameraRoll(rawPath: path)
        } else if action == "saveSetting", let key = dict["key"] as? String, let value = dict["value"] as? String {
            // Theme setting changed in the web app: accent, theme, or
            // glassmorphism. Forward it to the nav bar theme store so
            // the native bar recolors immediately.
            Task { @MainActor in
                NavBarTheme.shared.update(key: key, value: value)
            }
        }
    }

    private func saveToCameraRoll(rawPath: String) {
        guard let fileUrl = resolveFileURL(from: rawPath) else {
            print("[MoriBridge] saveToCameraRoll: file not found for path: \(rawPath)")
            return
        }

        let ext = fileUrl.pathExtension.lowercased()
        let isVideo = ["mp4", "mov", "m4v", "3gp"].contains(ext)
        let isPhoto = ["jpg", "jpeg", "png", "webp", "gif", "heic", "bmp"].contains(ext)

        guard isVideo || isPhoto else {
            print("[MoriBridge] saveToCameraRoll: skipping unsupported media extension: .\(ext)")
            return
        }

        func executeSave() {
            PHPhotoLibrary.shared().performChanges({
                if isVideo {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileUrl)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileUrl)
                }
            }) { success, error in
                if success {
                    print("[MoriBridge] Successfully saved \(fileUrl.lastPathComponent) to Camera Roll.")
                } else if let error = error {
                    print("[MoriBridge] Failed to save to Camera Roll: \(error.localizedDescription)")
                }
            }
        }

        if #available(iOS 14, *) {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                if status == .authorized || status == .limited {
                    executeSave()
                } else {
                    print("[MoriBridge] Photo library authorization denied/restricted: \(status.rawValue)")
                }
            }
        } else {
            PHPhotoLibrary.requestAuthorization { status in
                if status == .authorized {
                    executeSave()
                } else {
                    print("[MoriBridge] Photo library authorization denied: \(status.rawValue)")
                }
            }
        }
    }

    private func resolveFileURL(from rawPath: String) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }

        let fileManager = FileManager.default

        // 1. Direct file:// URL handling
        if trimmed.lowercased().hasPrefix("file://") {
            if let url = URL(string: trimmed), fileManager.fileExists(atPath: url.path) {
                return url
            }
            let stripped = trimmed.replacingOccurrences(of: "file://", with: "")
            let decoded = stripped.removingPercentEncoding ?? stripped
            if fileManager.fileExists(atPath: decoded) {
                return URL(fileURLWithPath: decoded)
            }
            if fileManager.fileExists(atPath: stripped) {
                return URL(fileURLWithPath: stripped)
            }
        }

        // 2. Direct absolute path handling
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        if fileManager.fileExists(atPath: decoded) {
            return URL(fileURLWithPath: decoded)
        }
        if fileManager.fileExists(atPath: trimmed) {
            return URL(fileURLWithPath: trimmed)
        }

        // 3. Sandbox standard directories fallback
        let searchDirs: [FileManager.SearchPathDirectory] = [
            .documentDirectory,
            .cachesDirectory,
            .applicationSupportDirectory
        ]

        let cleanRel = decoded.replacingOccurrences(of: "^/+", with: "", options: .regularExpression)
        for dirType in searchDirs {
            if let baseDir = fileManager.urls(for: dirType, in: .userDomainMask).first {
                let cand1 = baseDir.appendingPathComponent(cleanRel)
                if fileManager.fileExists(atPath: cand1.path) {
                    return cand1
                }
                let strippedPrefix = cleanRel.replacingOccurrences(of: "^(?i)(documents|download)/+", with: "", options: .regularExpression)
                let cand2 = baseDir.appendingPathComponent("Download").appendingPathComponent(strippedPrefix)
                if fileManager.fileExists(atPath: cand2.path) {
                    return cand2
                }
                let cand3 = baseDir.appendingPathComponent(strippedPrefix)
                if fileManager.fileExists(atPath: cand3.path) {
                    return cand3
                }
            }
        }

        return nil
    }

    private func openSnifferBrowser(initialUrl: String) {
        guard let rootVC = bridgeViewController else { return }
        let snifferVC = MoriSnifferViewController(initialUrl: initialUrl) { [weak self] resultJson in
            let js = "if (window.__moriLiveSnifferCallback) { window.__moriLiveSnifferCallback(\(resultJson)); }"
            self?.bridgeViewController?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
        snifferVC.modalPresentationStyle = .fullScreen
        rootVC.present(snifferVC, animated: true, completion: nil)
    }
}
