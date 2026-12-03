# MagicDD build spec — read this first (v2)

Target dir: `~/workspace/MagicDD_Plugin/` (create it; work ONLY there).
Read-only references: `~/workspace/Mori-upstream/` (Mori source), `~/workspace/Gnoix_Plugin/` (proven template — copy patterns, NOT yt-dlp code), `~/workspace/capacitor-src/` (Capacitor iOS 7.6.8 source, already downloaded).
Do NOT create any GitHub repo, do NOT upload anything, do NOT modify the reference dirs.

## Identity (exact)
- Display name: 魔力 (English: MagicDD)
- manifest id: `com.gnoix.plugin.magicdd`, version `4.7.0`, apiVersion `1`, entryClass `MagicDDPluginEntry`, binaryPath `MagicDDPlugin.framework/MagicDDPlugin`, author `iSkyJIE`, updateURL `https://api.github.com/repos/iSkyJIE/MagicDD_Plugin/releases/latest`
- Module descriptor: title 魔力, icon `arrow.down.circle`, order 10, capability `.largeCache`
- License: GPL-3.0-or-later. Copy LICENSE verbatim from `~/workspace/Mori-upstream/LICENSE`. README must credit coflyn/Mori (https://github.com/coflyn/Mori) and state the plugin is a derivative.

## v2 direction (decided 2026-12-03 — do not re-litigate)
- v1 (SwiftUI re-drawn minimal UI) was rejected by the user: it looked
  nothing like Mori ("小孩子玩泥沙的东西"). v1 files are DELETED.
- v2: the plugin is a thin native shell hosting Mori's REAL web app
  (`public/`, 3.9 MB, plain HTML/CSS/JS, `index.html` loads one module
  script `js/app.js`, `capacitor.js` injected by the native runtime) on
  the REAL Capacitor iOS 7.6.8 bridge. Interface and features ARE Mori.
- The web UI keeps Mori's own wordmark/strings (identical UI is the
  requirement); only the Gnoix module title is 魔力. No rebranding of
  the web app.
- v2 matches Mori on **iOS**: Android-only features (background download
  service, MoriSecurity native lib, APK update) do not exist in Mori iOS
  either and are not in scope.

## Verified Mori facts (checked against the clone 2026-12-03)
- `public/js/scrapers/bundle.js` (91,256 bytes, sha256 `bc8d1ce2…` at
  2026-12-03) defines `window.__MoriCoreScrapers` (IIFE). Exported:
  scrapeTikTok, scrapeYouTube, scrapeInstagram, scrapeTwitter,
  scrapeSpotify, scrapeBilibili, scrapePixiv, scrapeRedNote, scrapeDouyin,
  scrapeThreads, scrapePinterest, scrapeAppleMusic, scrapeFacebook,
  scrapeBandcamp, scrapeReddit, scrapeTeraBox, scrapeSoundCloud,
  scrapeWeibo, setTikTokSource, setYouTubeSource, setInstagramSource,
  setTwitterSource, setSpotifySource, scraperFetch, createScraperResult.
- Every scrape function takes ONE argument (URL string), returns a Promise
  of envelope `{status: true, result}` / `{status: false, message,
  statusCode?}`.
- `scraperFetch` (in `public/js/scrapers/httpHelper.js`): tries
  `window.MoriMainBridge.httpRequestAsync` first, then CapacitorHttp, then
  fetch. Mori's iOS app does NOT define `httpRequestAsync`, so on iOS the
  CapacitorHttp/fetch fallback is the live path — our port must match
  (do NOT add httpRequestAsync).
- `public/js/utils/plugins.js` is the definitive list of Capacitor plugins
  the web app reads off `window.Capacitor.Plugins` (synced on
  DOMContentLoaded / deviceready / 50/200/1000ms): CapacitorHttp,
  Filesystem, Toast, Clipboard, App, Share, NativeBiometric, Media,
  Haptics, Network. Of these, Toast / Media / StatusBar / MoriSecurity
  have NO iOS native implementation in Mori's repo and are all guarded
  with optional chaining — do not register anything for them.
- YouTube goes through third-party sites (Ytmp3.gg etc.), NOT Innertube.
- `window.MoriMainBridge` on iOS (from `ios/App/App/AppDelegate.swift`,
  MoriBridgeManager): openSnifferBrowser, saveToCameraRoll,
  scanMediaFile (gated on localStorage `mori_save_to_photos`). The
  sniffer VC (MoriSnifferViewController) is in the same file, with
  ad-domain / media-extension filters.
- Downloads: Capacitor Filesystem `Directory.Documents` → the HOST app's
  Documents directory (the process is Gnoix). Files land in Gnoix
  Documents, findable in the Files app.

## Verified Capacitor iOS 7.6.8 facts (checked against source)
- No Package.swift: CocoaPods only. Podfile uses
  `use_frameworks! :linkage => :static` so Capacitor links statically
  INTO MagicDDPlugin.framework — except IONFilesystemLib, a dynamic
  dependency of CapacitorFilesystem, which is bundled under
  `<pluginDir>/Frameworks/` (see packaging below; the host preloads it
  before dlopen).
- `CAPBridgeViewController` is open/subclassable. Override
  `instanceDescriptor()` to return
  `InstanceDescriptor(at: <webRoot>, configuration: <configURL>,
  cordovaConfiguration: nil)` — public initializer
  (`NS_SWIFT_NAME init(at:configuration:cordovaConfiguration:)`).
  `appStartPath` nil → loads `index.html` from the web root.
- `loadView()` is final; it creates the bridge with
  `autoRegisterPlugins=true`, which reads `Bundle.main`'s
  `capacitor.config.json` for a packageClassList — Bundle.main is the
  Gnoix host (no config), so only the 4 built-ins register (Http,
  Console, WebView, Cookies).
- `capacitorDidLoad()` is called right after bridge creation, before the
  page loads: register plugins there with `registerPluginInstance`
  (NO auto-register guard, unlike `registerPluginType`), and attach
  MoriBridgeManager there.
- `prepareWebView()` REPLACES the configuration's userContentController
  with the bridge delegation controller AFTER `webViewConfiguration(for:)`
  returns — so MoriMainBridge handlers MUST be added to the live web
  view's `configuration.userContentController` in `capacitorDidLoad()`,
  NOT in the `webViewConfiguration(for:)` override.
- `JSExport.exportBridgeJS` loads `native-bridge.js` via
  `Bundle(for: Self.self)`; the Capacitor podspec declares it as a
  resource, and with static linking CocoaPods copies pod resources into
  the linking target (the plugin framework). `exportCordovaJS` only runs
  if a CDVPlugin was registered — we register none, so no cordova.js
  is needed.
- `CapacitorPlugin` = `CAPPlugin & CAPBridgedPlugin` (typealias). A plugin
  class MUST conform to `CAPBridgedPlugin` (declare `identifier`,
  `jsName`, `pluginMethods`) to be registered. MediaPlugin does NOT —
  it cannot be registered at all.

## Registered plugins (verified per npm tarball — do NOT guess)
| JS name | Swift class | Module (pod) | Version |
|---|---|---|---|
| Filesystem | FilesystemPlugin | CapacitorFilesystem | 7.1.9 |
| Share | SharePlugin | CapacitorShare | 7.0.4 |
| Clipboard | ClipboardPlugin | CapacitorClipboard | 7.0.4 |
| Haptics | HapticsPlugin | CapacitorHaptics | 7.0.5 |
| Network | NetworkPlugin (`@objc(CAPNetworkPlugin)`) | CapacitorNetwork | 7.0.4 |
| App | AppPlugin | CapacitorApp | 7.1.2 |
| NativeBiometric | NativeBiometricPlugin | CapgoCapacitorNativeBiometric | 7.6.0 |
| CapacitorHttp/Cookies/Console/WebView | built-ins | Capacitor | 7.6.8 |

## MagicDDPlugin (Xcode target — imports GnoixPluginKit + Capacitor + SwiftUI)
- Read the template `~/workspace/Gnoix_Plugin/Sources/YTDLPPlugin/` for the
  exact host API usage (GnoixModuleContext services, ModuleRegistry
  registration, descriptor). The host API names MUST be copied from the
  template, not invented.
- `MagicDDPluginEntry.swift` (@objc NSObject, GnoixPluginEntryPoint,
  register MagicDDModule with id == manifest id). Unchanged from v1.
- `MagicDDModule.swift` (descriptor id/title/icon/order/version,
  capabilities [.largeCache], makeRootView → `MoriWebView`
  UIViewControllerRepresentable hosting MoriWebViewController;
  makeSettingsView → nil, the web app has its own settings page).
- `MoriWebViewController.swift` (CAPBridgeViewController subclass:
  instanceDescriptor override → framework `MoriWeb/public` +
  `MoriWeb/capacitor.config.json`; capacitorDidLoad → registerPluginInstance
  ×7 + MoriBridgeManager.attach).
- `MoriBridgeManager.swift` (port of Mori's MoriBridgeManager:
  moriNativeBridge handler + MoriMainBridge JS + saveToCameraRoll with
  Photos add-only authorization + resolveFileURL 3-step lookup +
  openSnifferBrowser presenting the sniffer VC; NO httpRequestAsync).
- `MoriSnifferViewController.swift` (verbatim port from AppDelegate.swift,
  incl. ad-domain / media-extension filters and the
  `__moriLiveSnifferCallback` Done path).
- NO `import MagicDDCore` in any plugin file: the Xcode target compiles ALL
  sources (core + plugin) into ONE module — core symbols are visible
  without import. (This is the exact bug that broke the template's run #35.)
- Every .swift file must be listed in the target's Sources phase in
  project.pbxproj, and the `MoriWeb` folder reference in the Resources phase.
- MagicDDCore (pure Swift, SwiftPM, Linux-safe) is KEPT and still tested,
  but v2's plugin no longer uses it (the web app does parsing/downloads
  itself). Keep `Package.swift`, `Tests/`, `scripts/build-core-linux.sh`
  and the core-linux CI job untouched.

## Project / packaging / CI
- `package.json` / `package-lock.json`: pinned `@capacitor/*` versions
  matching Mori 4.7.0 (core 7.6.11, ios 7.6.8, app 7.1.2, clipboard
  7.0.4, filesystem 7.1.9, haptics 7.0.5, network 7.0.4, share 7.0.4,
  native-biometric 7.6.0). CI runs `npm ci`. No Media package (see above).
- `Podfile`: platform :ios, '16.0'; `use_frameworks! :linkage => :static`;
  target 'MagicDDPlugin' with Capacitor, CapacitorCordova,
  CapacitorApp, CapacitorClipboard, CapacitorFilesystem, CapacitorHaptics,
  CapacitorNetwork, CapacitorShare, CapgoCapacitorNativeBiometric — each
  `:path => 'node_modules/<pkg>'` (mirror Mori's ios/App/Podfile);
  post_install assertDeploymentTarget via
  `node_modules/@capacitor/ios/scripts/pods_helpers`. CI runs `pod install`
  AFTER `npm ci`; it creates MagicDDPlugin.xcworkspace and wires Pods
  xcconfigs — do NOT pre-reference them in the pbxproj.
- `MoriWeb/`: NOT committed (3.9 MB, ~100 files). `scripts/fetch-mori-web.sh`
  downloads the upstream main tarball from codeload, extracts `public/` +
  `capacitor.config.json` into `MoriWeb/`, validates index.html +
  bundle.js (non-empty + contains `__MoriCoreScrapers`) and prints the
  bundle sha256. CI runs it before packaging. Reference sha256 for main
  at 2026-12-03: `bc8d1ce2…` (see docs/MORI-MAPPING.md).
- `MagicDDPlugin.xcodeproj/project.pbxproj`: keep GnoixPluginKit.framework
  reference (path $(GNOIX_PATH)/GnoixPluginKit.framework), INFOPLIST_FILE
  GnoixPlugin-Info.plist, IPHONEOS_DEPLOYMENT_TARGET 16.0, SWIFT_VERSION 5.0.
  Sources phase: 6 MagicDDCore + 5 MagicDDPlugin files. Resources phase:
  `MoriWeb` folder reference. Frameworks phase: GnoixPluginKit +
  WebKit (JavaScriptCore is gone with v1). Committed shared scheme
  `MagicDDPlugin.xcscheme` unchanged.
- `scripts/package-plugin.sh`: xcodebuild -workspace
  MagicDDPlugin.xcworkspace -scheme MagicDDPlugin …; assemble
  build/MagicDD.gnoixplugin with framework + manifest.json;
  overwrite framework Info.plist with GnoixPlugin-Info.plist; copy
  IONFilesystemLib.framework (vendored XCFramework device slice from
  Pods/IONFilesystemLib/IONFilesystemLib.xcframework/ios-arm64/ — the
  plugin links it via @rpath, CapacitorFilesystem dependency) into
  build/MagicDD.gnoixplugin/Frameworks/ (the host preloads
  Frameworks/*.framework before dlopen; without it the load fails with
  Library not loaded — 2026-12-03 first device test); verify
  MoriWeb/public/index.html + capacitor.config.json + bundle.js +
  native-bridge.js inside the framework (fail loudly if missing); zip to
  build/MagicDD-4.7.0.gnoixplugin.zip.
- `.github/workflows/build.yml`: core-linux unchanged (ubuntu-24.04 +
  swift 5.10 build/test); plugin-ios macos-15-intel (was macos-15; the
  arm64 pool is capacity-starved since Nov 2026 — Build #72 attempts 1-2
  were cancelled without ever running; macos-15-intel is a separate pool
  and the generic iOS build is arm64 either way): checkout host
  iSkyJIE/Gnoix, `npm ci`, `pod install` (host), generated shared scheme for
  GnoixPluginKit, build framework, `pod install` (plugin), `bash
  scripts/fetch-mori-web.sh`, `bash scripts/package-plugin.sh` — NOT ./ —
  upload artifact `MagicDD-gnoixplugin`, retention 14 days. Keep ALL
  the CI lessons from v1 (ubuntu-24.04 pin, macos-15, bash not ./).
- `.gitignore`: MoriWeb/, node_modules/, Pods/, *.xcworkspace, build/
  are all generated and never committed.
- `README.md`: zh + English. What it is (Mori itself in Gnoix), install
  (unzip, copy .gnoixplugin to Gnoix Documents/Plugins, restart Gnoix),
  credit to coflyn/Mori + GPL-3.0-or-later, honest limits (third-party
  sites break until upstream ships a new bundle; bundle.js is a minified
  black box; no login/cookies/age-gate bypass; no DRM; foreground
  downloads only; downloads land in Gnoix Documents).
- `docs/MORI-MAPPING.md`: web app contents, bridge design, registered
  plugin table with verified class names, MoriMainBridge port notes,
  file locations, known risks.

## Scope decisions (already made — do not re-litigate)
- v2 ships Mori's full web app: home, history, gallery, toolbox,
  settings, sniffer. No native UI of our own, no separate settings view.
- No video compression / FPS / PDF / background service / lock / bubble /
  share / APK update beyond what Mori's iOS web app already has.
- MagicDDCore stays as a tested-but-unused library; do not delete it
  (its tests are the only Linux-verifiable part of the repo).
