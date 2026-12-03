import Foundation
import JavaScriptCore
import GnoixPluginKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - MoriCore: JavaScriptCore bridge to Mori's scraper bundle
//
// Runs Mori's minified `bundle.js` (`window.__MoriCoreScrapers`, 18
// scrape* functions) inside a JSContext, with Swift shims for everything
// the bundle expects from its Android/Capacitor host:
//
//   * `window` (= the global object), `console` -> context.logger
//   * `localStorage` -> context.preferences (string values, raw Mori keys
//     such as `mori_request_timeout` so Settings can share them)
//   * `MoriMainBridge.httpRequestAsync/httpRequest` -> URLSession, with
//     exactly-once callback into `window.__moriNativeCallbacks[id]`
//   * `fetch` -> same URLSession path, returning a JS Promise of a
//     Response-like object ({ok, status, headers.get/forEach, text, json})
//   * `window.__moriDeps` = {utils, urlUtils, core} stub (see below)
//   * `setTimeout/clearTimeout/setInterval/clearInterval`, `atob/btoa`
//     (JavaScriptCore has no timers and no atob/btoa)
//   * Minimal `URL`/`URLSearchParams` polyfill, only installed when the
//     engine lacks them (bare JSContext has neither), plus minimal
//     `AbortController`/`AbortSignal`/`FormData`/`DOMParser` stubs so
//     fallback paths degrade instead of throwing ReferenceError.
//
// Threading: JSContext is not thread-safe. ALL JavaScript evaluation and
// every touch of a JSValue happens on one dedicated serial queue
// (`jsQueue`). Async Swift callers bridge in/out with checked
// continuations carrying plain Swift data (JSON Data / [String: Any]),
// never JSValues.
//
// __moriDeps stub surface (verified against bundle.js + upstream utils):
//   utils: getUserAgent(), CHROME_UA, CHROME_DESKTOP_UA, CHROME_MOBILE_UA,
//     SAFARI_MOBILE_UA, UA_PRESETS, serializeData, getCookiesFromHeaders,
//     decodeSnapSave, extractFinalUrl, cleanUrl, truncate, CapacitorHttp
//     (request/get/post/put/delete/patch, via window.fetch — safety net
//     only, the bundle prefers MoriMainBridge whenever it exists).
//     UA strings and function bodies are faithful ports of
//     public/js/utils/http.js. cleanUrl is also exposed on utils because
//     the bundle calls it as `utils.cleanUrl` in the Spotify path.
//   urlUtils: getCleanUrl, extractCleanUrl, cleanUrl, normalizeLooseUrl —
//     verbatim ports of public/js/utils/urlUtils.js +
//     public/js/utils/shareLink.js (firstHttpUrl, parseShareText,
//     identifyShare, captionPassword, existingPassword). Neither file
//     uses browser APIs, so the port is logic-identical.
//   core: {} — the bundle imports it once and never reads a property.
//
// Bundle loading order: bundled Resources/bundle.js, unless a cached
// updated copy exists whose stored version is newer than the bundled
// version (4.7.0), in which case the cached copy wins. Dynamic update
// (checkForBundleUpdate) fetches coflyn/Mori's latest release tag,
// downloads the new bundle.js from raw.githubusercontent.com, validates
// it (non-empty + contains `__MoriCoreScrapers`), keeps the previous
// copy as bundle.js.prev for rollback, and reloads the engine. Any
// failure keeps the current bundle and returns .failed(reason).
//
// Assumptions about the sibling MagicDDCore module (see BUILD_SPEC.md;
// reconciled 2026-12-03 against the UI files already in this directory,
// which are written against the same API — Models.swift must provide
// exactly these members for the target to compile):
//   * MoriPlatform cases: youTube, tikTok, instagram, twitter, spotify,
//     bilibili, pixiv, redNote, douyin, threads, pinterest, appleMusic,
//     facebook, bandcamp, reddit, teraBox, soundCloud, weibo;
//     plus `displayName: String`.
//   * MediaKind enum: video, image, audio, unknown.
//   * ScrapeResult memberwise init (title: String, author: String,
//     thumbnail: String, type: MediaKind, downloads: [MediaItem],
//     sourceUrl: String); computed `thumbnailURL: URL?`, `hasMedia: Bool`.
//   * MediaItem memberwise init (type: String, quality: String?,
//     url: String, thumbnail: String?, headers: [String: String],
//     isMirror: Bool); computed `urlValue: URL?`; Identifiable.
//   * MoriError cases: .unsupportedPlatform, .scrapeFailed(String),
//     .noMedia, .engineNotReady(String).
//   * FilenameSanitizer.sanitize(_:) -> String and
//     FilenameSanitizer.fileExtension(for: MediaItem) -> String.
//   * ScrapeResult init takes `thumbnail: String` (the raw string; the
//     computed `thumbnailURL: URL?` is derived from it).

public final class MoriCore {

    // MARK: Identity / persistence keys

    public static let bundledVersion = "4.7.0"
    private static let bundleVersionKey = "com.gnoix.plugin.magicdd.bundleVersion"
    private static let lastCheckKey = "com.gnoix.plugin.magicdd.lastBundleUpdateCheck"
    private static let releasesLatestURL = "https://api.github.com/repos/coflyn/Mori/releases/latest"
    private static let upstreamBundleURL = "https://raw.githubusercontent.com/coflyn/Mori/main/public/js/scrapers/bundle.js"

    private static let knownLocalStorageKeys = [
        "mori_request_timeout", "mori_header_spoofing", "mori_bypass_ssl",
        "mori_force_ipv4", "mori_doh", "mori_user_agent",
        "mori_download_path", "mori_music_path",
    ]

    // MARK: State

    private let context: GnoixModuleContext
    private let jsQueue = DispatchQueue(label: "com.gnoix.plugin.magicdd.js")

    private let stateLock = NSLock()
    private var _bundleVersion: String = bundledVersion
    private var _bundleSource: BundleSource = .bundled
    private var _lastUpdateCheck: Date?
    private var _engineReady = false
    private var _engineError: String?
    private var _autoCheckStarted = false

    /// The JSContext. Only ever read/written on `jsQueue`.
    private var jsContext: JSContext?
    /// setTimeout/setInterval work items, keyed by timer id. jsQueue only.
    private var timers: [Double: DispatchWorkItem] = [:]
    private var nextTimerID: Double = 1

    public var bundleVersion: String {
        stateLock.lock(); defer { stateLock.unlock() }
        return _bundleVersion
    }

    public var bundleSource: BundleSource {
        stateLock.lock(); defer { stateLock.unlock() }
        return _bundleSource
    }

    public var lastUpdateCheck: Date? {
        stateLock.lock(); defer { stateLock.unlock() }
        return _lastUpdateCheck
    }

    private var isEngineReady: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return _engineReady
    }

    private var engineErrorMessage: String? {
        stateLock.lock(); defer { stateLock.unlock() }
        return _engineError
    }

    // MARK: Init — creates the context, injects shims, loads the bundle

    public init(context: GnoixModuleContext) {
        self.context = context
        if let raw = context.preferences.string(forKey: Self.lastCheckKey),
           let interval = Double(raw) {
            _lastUpdateCheck = Date(timeIntervalSince1970: interval)
        }
        let (text, version, source) = Self.selectBundle(context: context)
        jsQueue.sync {
            self.loadEngine(bundleText: text, version: version, source: source)
        }
    }

    // MARK: Public API (BUILD_SPEC.md contract)

    public func supportedPlatform(for url: String) -> MoriPlatform? {
        guard let host = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased()
        else { return nil }
        return Self.platform(forHost: host)
    }

    public func resolve(url: String) async throws -> ScrapeResult {
        let input = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { throw MoriError.scrapeFailed("Empty URL") }
        maybeAutoUpdateCheck()
        guard isEngineReady else {
            throw MoriError.engineNotReady(engineErrorMessage ?? "Scraper engine not loaded")
        }
        guard let platform = supportedPlatform(for: input) else {
            throw MoriError.unsupportedPlatform
        }
        let functionName = Self.scrapeFunctionName(for: platform)
        let timeout = requestTimeoutSeconds()
        let envelopeData: Data = try await withCheckedThrowingContinuation { continuation in
            jsQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: MoriError.engineNotReady("Engine released"))
                    return
                }
                self.performScrape(url: input, functionName: functionName, timeout: timeout, continuation: continuation)
            }
        }
        return try Self.parseEnvelope(data: envelopeData, sourceUrl: input)
    }

    public func checkForBundleUpdate() async -> BundleUpdateStatus {
        let current = bundleVersion
        do {
            let latest = try await fetchLatestUpstreamVersion()
            recordLastCheck()
            guard Self.compareVersions(latest, current) == .orderedDescending else {
                return .upToDate
            }
            let text = try await fetchUpstreamBundle()
            let previousVersion = current
            try saveUpdatedBundle(text: text, version: latest)
            let loaded = jsQueue.sync { () -> Bool in
                self.loadEngine(bundleText: text, version: latest, source: .updated(latest))
            }
            guard loaded else {
                rollbackBundle(previousVersion: previousVersion)
                return .failed("Updated bundle failed to load; kept version \(previousVersion)")
            }
            logInfo("Scraper bundle updated to \(latest)")
            return .updated(latest)
        } catch {
            recordLastCheck()
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Platform detection (host matchers from BUILD_SPEC.md)

    private static func platform(forHost host: String) -> MoriPlatform? {
        func has(_ suffix: String) -> Bool { host == suffix || host.hasSuffix("." + suffix) }
        if has("youtube.com") || has("youtu.be") { return .youTube }
        if has("tiktok.com") { return .tikTok }
        if has("instagram.com") { return .instagram }
        if has("twitter.com") || host == "x.com" || host.hasSuffix(".x.com") { return .twitter }
        if has("spotify.com") { return .spotify }
        if has("bilibili.com") || has("b23.tv") || has("bilibili.tv") { return .bilibili }
        if has("pixiv.net") { return .pixiv }
        if has("xiaohongshu.com") || has("rednote.com") || has("xhslink.com") { return .redNote }
        if has("douyin.com") { return .douyin }
        if has("threads.net") { return .threads }
        if has("pinterest.com") || has("pin.it") { return .pinterest }
        if has("music.apple.com") { return .appleMusic }
        if has("facebook.com") || has("fb.watch") { return .facebook }
        if host.hasSuffix(".bandcamp.com") { return .bandcamp }
        if has("reddit.com") { return .reddit }
        if has("terabox.com") || has("1024tera.com") || has("mirrobox.com")
            || has("nephobox.com") || has("4funbox.com") || has("momerybox.com")
            || has("tibibox.com") { return .teraBox }
        if has("soundcloud.com") { return .soundCloud }
        if has("weibo.com") { return .weibo }
        return nil
    }

    private static func scrapeFunctionName(for platform: MoriPlatform) -> String {
        switch platform {
        case .youTube: return "scrapeYouTube"
        case .tikTok: return "scrapeTikTok"
        case .instagram: return "scrapeInstagram"
        case .twitter: return "scrapeTwitter"
        case .spotify: return "scrapeSpotify"
        case .bilibili: return "scrapeBilibili"
        case .pixiv: return "scrapePixiv"
        case .redNote: return "scrapeRedNote"
        case .douyin: return "scrapeDouyin"
        case .threads: return "scrapeThreads"
        case .pinterest: return "scrapePinterest"
        case .appleMusic: return "scrapeAppleMusic"
        case .facebook: return "scrapeFacebook"
        case .bandcamp: return "scrapeBandcamp"
        case .reddit: return "scrapeReddit"
        case .teraBox: return "scrapeTeraBox"
        case .soundCloud: return "scrapeSoundCloud"
        case .weibo: return "scrapeWeibo"
        }
    }

    // MARK: Scrape execution (jsQueue only)

    private func performScrape(
        url: String,
        functionName: String,
        timeout: Double,
        continuation: CheckedContinuation<Data, Error>
    ) {
        let box = ScrapeContinuationBox(continuation: continuation)
        // Backstop watchdog: the bundle has its own timeout (timeout + 2s),
        // but never leave a Swift caller hanging if JS never settles.
        jsQueue.asyncAfter(deadline: .now() + timeout + 15) { box.timeout() }

        guard let ctx = jsContext else {
            box.fail(MoriError.engineNotReady("Scraper engine not loaded"))
            return
        }
        ctx.exception = nil
        guard let scrapers = ctx.objectForKeyedSubscript("__MoriCoreScrapers"),
              !scrapers.isUndefined, !scrapers.isNull else {
            box.fail(MoriError.engineNotReady("__MoriCoreScrapers is missing"))
            return
        }
        guard let fn = scrapers.objectForKeyedSubscript(functionName),
              !fn.isUndefined, !fn.isNull else {
            box.fail(MoriError.scrapeFailed("Scraper \(functionName) is not available"))
            return
        }
        let promise = fn.call(withArguments: [url])
        if let exception = ctx.exception {
            ctx.exception = nil
            box.fail(MoriError.scrapeFailed(exception.toString() ?? "Scraper threw"))
            return
        }
        guard let promise, !promise.isUndefined, !promise.isNull else {
            box.fail(MoriError.scrapeFailed("Scraper \(functionName) returned nothing"))
            return
        }
        let onFulfilled: @convention(block) (JSValue) -> Void = { value in
            // Runs on jsQueue (JSC drains promise microtasks on the thread
            // that is executing JS). Parse to plain Data here, never let a
            // JSValue escape to another thread.
            guard let dict = value.toDictionary() else {
                box.fail(MoriError.scrapeFailed("Scraper returned an unreadable result"))
                return
            }
            guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []) else {
                box.fail(MoriError.scrapeFailed("Scraper returned an unserializable result"))
                return
            }
            box.succeed(data)
        }
        let onRejected: @convention(block) (JSValue) -> Void = { reason in
            box.fail(MoriError.scrapeFailed(reason.toString() ?? "Scrape failed"))
        }
        _ = promise.invokeMethod("then", withArguments: [onFulfilled, onRejected])
    }

    // MARK: Envelope parsing (pure Swift, no JSValues)

    private static func parseEnvelope(data: Data, sourceUrl: String) throws -> ScrapeResult {
        guard let raw = try? JSONSerialization.jsonObject(with: data, options: []),
              let env = raw as? [String: Any] else {
            throw MoriError.scrapeFailed("Invalid scrape response")
        }
        guard asBool(env["status"]) else {
            throw MoriError.scrapeFailed(asString(env["message"]) ?? "Scrape failed")
        }
        guard let result = asDict(env["result"]) else { throw MoriError.noMedia }
        var downloads: [MediaItem] = []
        var seenURLs = Set<String>()
        for item in asArray(result["downloads"]) ?? [] {
            guard let dict = asDict(item),
                  let mediaURL = asString(dict["url"]),
                  !mediaURL.isEmpty, !seenURLs.contains(mediaURL) else { continue }
            seenURLs.insert(mediaURL)
            var headers: [String: String] = [:]
            if let rawHeaders = asDict(dict["headers"]) {
                for (key, value) in rawHeaders {
                    if let stringValue = asString(value) { headers[key] = stringValue }
                }
            }
            let type = asString(dict["type"])
            downloads.append(MediaItem(
                type: (type?.isEmpty == false) ? type! : "MP4",
                quality: asString(dict["quality"]),
                url: mediaURL,
                thumbnail: asString(dict["thumbnail"]),
                headers: headers,
                isMirror: asBool(dict["isMirror"])
            ))
        }
        guard !downloads.isEmpty else { throw MoriError.noMedia }
        return ScrapeResult(
            title: asString(result["title"]) ?? "",
            author: asString(result["author"]) ?? "",
            thumbnail: asString(result["thumbnail"]) ?? "",
            type: Self.mediaKind(from: asString(result["type"])),
            downloads: downloads,
            sourceUrl: asString(result["sourceUrl"]) ?? sourceUrl
        )
    }

    /// Maps the envelope's free-form type string onto MediaKind;
    /// anything unrecognized becomes .unknown.
    private static func mediaKind(from raw: String?) -> MediaKind {
        switch raw?.lowercased() {
        case "video": return .video
        case "image": return .image
        case "audio": return .audio
        default: return .unknown
        }
    }

    private static func asString(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func asBool(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    private static func asDict(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private static func asArray(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    // MARK: Engine loading (jsQueue only)


    /// (Re)creates the JSContext, installs every shim, evaluates
    /// __moriDeps + the bundle, and verifies __MoriCoreScrapers.
    /// Returns true when the engine is usable. jsQueue only.
    @discardableResult
    private func loadEngine(bundleText: String?, version: String, source: BundleSource) -> Bool {
        // Cancel pending timers from the previous context.
        for (_, item) in timers { item.cancel() }
        timers.removeAll()

        let ctx = JSContext()
        guard let ctx else {
            setEngineState(ready: false, version: version, source: source, error: "Could not create JSContext")
            return false
        }
        ctx.exceptionHandler = { [weak self] _, exception in
            self?.logError("JS exception: \(exception?.toString() ?? "unknown")")
        }
        jsContext = ctx

        ctx.evaluateScript("var window = this; var self = this;")
        installNativeBlocks(into: ctx)
        ctx.evaluateScript(Self.consoleShimScript)
        ctx.evaluateScript(Self.localStorageShimScript)
        ctx.evaluateScript(Self.fetchShimScript)
        ctx.evaluateScript(Self.timerShimScript)
        installBridge(into: ctx)
        ctx.evaluateScript(Self.moriDepsStubScript)

        guard let bundleText, !bundleText.isEmpty else {
            setEngineState(ready: false, version: version, source: source, error: "Scraper bundle is empty or missing")
            return false
        }
        ctx.evaluateScript(bundleText)
        if let exception = ctx.exception {
            ctx.exception = nil
            setEngineState(ready: false, version: version, source: source,
                           error: "Bundle failed to load: \(exception.toString() ?? "unknown error")")
            return false
        }
        guard let scrapers = ctx.objectForKeyedSubscript("__MoriCoreScrapers"),
              !scrapers.isUndefined, !scrapers.isNull,
              let probe = scrapers.objectForKeyedSubscript("scrapeYouTube"),
              !probe.isUndefined, !probe.isNull else {
            setEngineState(ready: false, version: version, source: source,
                           error: "__MoriCoreScrapers is missing after loading the bundle")
            return false
        }
        setEngineState(ready: true, version: version, source: source, error: nil)
        logInfo("Scraper engine ready (bundle \(version), \(sourceDescription(source)))")
        return true
    }

    private func sourceDescription(_ source: BundleSource) -> String {
        switch source {
        case .bundled: return "bundled"
        case .cached(let v): return "cached \(v)"
        case .updated(let v): return "updated \(v)"
        }
    }

    private func setEngineState(ready: Bool, version: String, source: BundleSource, error: String?) {
        stateLock.lock()
        _engineReady = ready
        _bundleVersion = version
        _bundleSource = source
        _engineError = error
        stateLock.unlock()
        if let error { logError(error) }
    }

    /// Picks the bundle text to load: the cached updated copy wins when it
    /// is valid and its stored version is newer than the bundled one;
    /// otherwise the copy shipped in Resources.
    private static func selectBundle(context: GnoixModuleContext) -> (text: String?, version: String, source: BundleSource) {
        let bundled = bundledBundleText()
        if let cacheURL = cachedBundleURL(context: context),
           let cachedText = try? String(contentsOf: cacheURL, encoding: .utf8),
           !cachedText.isEmpty, cachedText.contains("__MoriCoreScrapers"),
           let cachedVersion = context.preferences.string(forKey: bundleVersionKey),
           compareVersions(cachedVersion, bundledVersion) == .orderedDescending {
            return (cachedText, cachedVersion, .cached(cachedVersion))
        }
        return (bundled, bundledVersion, .bundled)
    }

    private static func bundledBundleText() -> String? {
        for bundle in [Bundle(for: MoriCore.self), Bundle.main] {
            if let path = bundle.path(forResource: "bundle", ofType: "js"),
               let text = try? String(contentsOfFile: path, encoding: .utf8),
               !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private static func cachedBundleURL(context: GnoixModuleContext) -> URL? {
        // NOTE: only `dataDirectory` is a verified GnoixModuleContext.storage
        // API (the template uses it); there is no verified `cacheDirectory`,
        // so the bundle cache lives under dataDirectory/Cache.
        context.storage.dataDirectory.appendingPathComponent("Cache", isDirectory: true).appendingPathComponent("bundle.js")
    }

    private static func cachedPrevBundleURL(context: GnoixModuleContext) -> URL? {
        context.storage.dataDirectory.appendingPathComponent("Cache", isDirectory: true).appendingPathComponent("bundle.js.prev")
    }

    // MARK: Native blocks + bridge (installed into the JSContext)

    private func installNativeBlocks(into ctx: JSContext) {
        // --- preferences-backed localStorage primitives ---
        let prefsGet: @convention(block) (String) -> String = { [weak self] key in
            guard let self else { return "" }
            return self.context.preferences.string(forKey: key) ?? ""
        }
        ctx.setObject(prefsGet, forKeyedSubscript: "__moriPrefsGet" as NSString)

        let prefsSet: @convention(block) (String, String) -> Void = { [weak self] key, value in
            self?.context.preferences.set(value, forKey: key)
        }
        ctx.setObject(prefsSet, forKeyedSubscript: "__moriPrefsSet" as NSString)

        let prefsRemove: @convention(block) (String) -> Void = { [weak self] key in
            self?.context.preferences.removeObject(forKey: key)
        }
        ctx.setObject(prefsRemove, forKeyedSubscript: "__moriPrefsRemove" as NSString)

        let prefsClear: @convention(block) () -> Void = { [weak self] in
            guard let self else { return }
            for key in Self.knownLocalStorageKeys {
                self.context.preferences.removeObject(forKey: key)
            }
        }
        ctx.setObject(prefsClear, forKeyedSubscript: "__moriPrefsClear" as NSString)

        // --- console ---
        let consoleLog: @convention(block) (String, String) -> Void = { [weak self] level, message in
            switch level {
            case "warn": self?.logWarn(message)
            case "error": self?.logError(message)
            default: self?.logInfo(message)
            }
        }
        ctx.setObject(consoleLog, forKeyedSubscript: "__moriConsoleLog" as NSString)

        // --- atob / btoa (JavaScriptCore has neither) ---
        let atobBlock: @convention(block) (String) -> String = { input in
            var base64 = input
                .replacingOccurrences(of: "\n", with: "")
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: " ", with: "")
            while base64.count % 4 != 0 { base64 += "=" }
            guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return "" }
            return String(data: data, encoding: .isoLatin1) ?? ""
        }
        ctx.setObject(atobBlock, forKeyedSubscript: "atob" as NSString)

        let btoaBlock: @convention(block) (String) -> String = { input in
            var bytes: [UInt8] = []
            bytes.reserveCapacity(input.utf16.count)
            for unit in input.utf16 {
                guard unit <= 0xFF else { return "" }
                bytes.append(UInt8(unit))
            }
            return Data(bytes).base64EncodedString()
        }
        ctx.setObject(btoaBlock, forKeyedSubscript: "btoa" as NSString)

        // --- fetch native leg ---
        let fetchNative: @convention(block) (String, String, JSValue) -> Void = { [weak self] urlString, optionsJSON, callback in
            self?.performFetch(urlString: urlString, optionsJSON: optionsJSON, callback: callback)
        }
        ctx.setObject(fetchNative, forKeyedSubscript: "__moriFetchNative" as NSString)

        // --- timers ---
        let setTimeoutBlock: @convention(block) (JSValue, Double, Bool) -> Double = { [weak self] fn, delayMs, repeats in
            guard let self else { return 0 }
            // Blocks are invoked on jsQueue already; schedule from there.
            return self.scheduleTimer(fn: fn, delayMs: delayMs, repeats: repeats)
        }
        ctx.setObject(setTimeoutBlock, forKeyedSubscript: "__moriSetTimeout" as NSString)

        let clearTimerBlock: @convention(block) (Double) -> Void = { [weak self] timerID in
            self?.cancelTimer(id: timerID)
        }
        ctx.setObject(clearTimerBlock, forKeyedSubscript: "__moriClearTimer" as NSString)
    }

    private func installBridge(into ctx: JSContext) {
        guard let bridge = ctx.evaluateScript("({})") else { return }
        let httpRequestAsync: @convention(block) (JSValue, JSValue) -> Void = { [weak self] optionsValue, callbackIDValue in
            guard let self else { return }
            let optionsJSON = optionsValue.toString() ?? ""
            let callbackID = callbackIDValue.toString() ?? ""
            guard !callbackID.isEmpty else { return }
            self.performBridgeRequest(optionsJSON: optionsJSON) { [weak self] resultJSON in
                self?.invokeNativeCallback(id: callbackID, jsonString: resultJSON)
            }
        }
        bridge.setObject(httpRequestAsync, forKeyedSubscript: "httpRequestAsync" as NSString)

        // Sync fallback (the bundle only uses it when httpRequestAsync is
        // absent, which never happens here). Blocks the JS queue for at
        // most the request timeout — same semantics, JSON string back.
        let httpRequest: @convention(block) (JSValue) -> String = { [weak self] optionsValue in
            guard let self else { return "{\"status\":0,\"error\":\"Engine released\"}" }
            let optionsJSON = optionsValue.toString() ?? ""
            let semaphore = DispatchSemaphore(value: 0)
            var result = "{\"status\":0,\"error\":\"Request timed out\"}"
            self.performBridgeRequest(optionsJSON: optionsJSON) { json in
                result = json
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + self.requestTimeoutSeconds() + 5)
            return result
        }
        bridge.setObject(httpRequest, forKeyedSubscript: "httpRequest" as NSString)

        ctx.setObject(bridge, forKeyedSubscript: "MoriMainBridge" as NSString)
    }

    // MARK: Timers (jsQueue only)

    private func scheduleTimer(fn: JSValue, delayMs: Double, repeats: Bool) -> Double {
        let id = nextTimerID
        nextTimerID += 1
        let item = DispatchWorkItem { [weak self] in
            self?.fireTimer(id: id, fn: fn, delayMs: delayMs, repeats: repeats)
        }
        timers[id] = item
        jsQueue.asyncAfter(deadline: .now() + max(0, delayMs) / 1000, execute: item)
        return id
    }

    private func fireTimer(id: Double, fn: JSValue, delayMs: Double, repeats: Bool) {
        guard timers[id] != nil else { return } // cancelled
        fn.call(withArguments: [])
        if repeats, timers[id] != nil {
            let item = DispatchWorkItem { [weak self] in
                self?.fireTimer(id: id, fn: fn, delayMs: delayMs, repeats: repeats)
            }
            timers[id] = item
            jsQueue.asyncAfter(deadline: .now() + max(0, delayMs) / 1000, execute: item)
        } else {
            timers.removeValue(forKey: id)
        }
    }

    private func cancelTimer(id: Double) {
        timers[id]?.cancel()
        timers.removeValue(forKey: id)
    }

    // MARK: Bridge networking

    /// Parses a MoriMainBridge options JSON string
    /// {url, method, headers, responseType, data, params} into a request.
    /// The bundle already computed UA/Referer/Accept headers — they are
    /// sent exactly as given; only a missing Accept gets a default.
    private func buildBridgeRequest(optionsJSON: String) -> URLRequest? {
        guard let data = optionsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let options = obj as? [String: Any],
              let urlString = options["url"] as? String,
              var components = URLComponents(string: urlString) else {
            return nil
        }
        if let params = options["params"] as? [String: Any], !params.isEmpty {
            var items = components.queryItems ?? []
            for (key, value) in params {
                items.append(URLQueryItem(name: key, value: Self.asString(value) ?? ""))
            }
            components.queryItems = items
        }
        guard let finalURL = components.url else { return nil }
        var request = URLRequest(url: finalURL)
        let method = (options["method"] as? String ?? "GET").uppercased()
        request.httpMethod = method.isEmpty ? "GET" : method
        if let headers = options["headers"] as? [String: Any] {
            for (key, value) in headers {
                if let stringValue = Self.asString(value) {
                    request.setValue(stringValue, forHTTPHeaderField: key)
                }
            }
        }
        if request.value(forHTTPHeaderField: "Accept") == nil {
            request.setValue("*/*", forHTTPHeaderField: "Accept")
        }
        if let body = options["data"] as? String {
            request.httpBody = body.data(using: .utf8)
        }
        request.timeoutInterval = requestTimeoutSeconds()
        return request
    }

    private func bridgeResultJSON(status: Int, headers: [String: String], data: Data, url: String) -> String {
        let body = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let payload: [String: Any] = ["status": status, "headers": headers, "data": body, "url": url]
        guard let json = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let string = String(data: json, encoding: .utf8) else {
            return "{\"status\":0,\"error\":\"Failed to encode bridge response\"}"
        }
        return string
    }

    private func bridgeErrorJSON(message: String, url: String) -> String {
        let payload: [String: Any] = ["status": 0, "data": "", "error": message, "url": url]
        guard let json = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let string = String(data: json, encoding: .utf8) else {
            return "{\"status\":0,\"error\":\"Request failed\"}"
        }
        return string
    }

    /// Runs one bridge request on URLSession and delivers the result JSON
    /// to `completion` exactly once (dataTask completion fires once).
    private func performBridgeRequest(optionsJSON: String, completion: @escaping (String) -> Void) {
        guard let request = buildBridgeRequest(optionsJSON: optionsJSON) else {
            completion("{\"status\":0,\"error\":\"Invalid bridge request\"}")
            return
        }
        let urlString = request.url?.absoluteString ?? ""
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                completion(self.bridgeErrorJSON(message: error.localizedDescription, url: urlString))
                return
            }
            let httpResponse = response as? HTTPURLResponse
            let status = httpResponse?.statusCode ?? 0
            var headers: [String: String] = [:]
            if let rawHeaders = httpResponse?.allHeaderFields {
                for (key, value) in rawHeaders {
                    headers[String(describing: key)] = String(describing: value)
                }
            }
            let finalURL = response?.url?.absoluteString ?? urlString
            completion(self.bridgeResultJSON(status: status, headers: headers, data: data ?? Data(), url: finalURL))
        }
        task.resume()
    }

    /// Calls `window.__moriNativeCallbacks[id](jsonString)` on jsQueue,
    /// falling back to `__moriShareCallbacks`, then deletes the entry
    /// (mirrors Android's MoriMainBridge, which deletes after invoke).
    private func invokeNativeCallback(id: String, jsonString: String) {
        jsQueue.async { [weak self] in
            guard let self, let ctx = self.jsContext else { return }
            var invoked = false
            for key in ["__moriNativeCallbacks", "__moriShareCallbacks"] {
                guard let callbacks = ctx.objectForKeyedSubscript(key),
                      !callbacks.isUndefined, !callbacks.isNull,
                      let fn = callbacks.objectForKeyedSubscript(id),
                      !fn.isUndefined, !fn.isNull else { continue }
                fn.call(withArguments: [jsonString])
                invoked = true
                break
            }
            if invoked {
                ctx.evaluateScript("delete window.__moriNativeCallbacks[\"\(id)\"];")
                ctx.evaluateScript("delete window.__moriShareCallbacks[\"\(id)\"];")
            }
        }
    }

    /// The fetch shim's native leg: (url, optionsJSON, callback).
    /// Callback receives the same bridge result JSON string; the JS side
    /// builds the Response-like object and resolves/rejects the Promise.
    private func performFetch(urlString: String, optionsJSON: String, callback: JSValue) {
        var options: [String: Any] = ["url": urlString]
        if let data = optionsJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
           let dict = parsed as? [String: Any] {
            if let method = dict["method"] as? String { options["method"] = method }
            if let headers = dict["headers"] { options["headers"] = headers }
            if let body = dict["body"] as? String { options["data"] = body }
        }
        guard let requestJSON = try? JSONSerialization.data(withJSONObject: options, options: []),
              let requestJSONString = String(data: requestJSON, encoding: .utf8) else {
            let errorJSON = bridgeErrorJSON(message: "Invalid fetch request", url: urlString)
            jsQueue.async { callback.call(withArguments: [errorJSON]) }
            return
        }
        performBridgeRequest(optionsJSON: requestJSONString) { [weak self] resultJSON in
            guard let self else { return }
            self.jsQueue.async { callback.call(withArguments: [resultJSON]) }
        }
    }

    // MARK: Dynamic bundle update

    private func fetchLatestUpstreamVersion() async throws -> String {
        guard let url = URL(string: Self.releasesLatestURL) else {
            throw MoriError.scrapeFailed("Invalid update URL")
        }
        var request = URLRequest(url: url)
        request.setValue("MagicDD", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let (data, response) = try await Self.moriFetchData(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {

            throw MoriError.scrapeFailed("GitHub API returned HTTP \(http.statusCode)")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []),
              let json = obj as? [String: Any],
              var tag = json["tag_name"] as? String, !tag.isEmpty else {
            throw MoriError.scrapeFailed("GitHub API response has no tag_name")
        }
        if tag.hasPrefix("v") { tag.removeFirst() }
        return tag
    }

    private func fetchUpstreamBundle() async throws -> String {
        guard let url = URL(string: Self.upstreamBundleURL) else {
            throw MoriError.scrapeFailed("Invalid bundle URL")
        }
        var request = URLRequest(url: url)
        request.setValue("MagicDD", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 60
        let (data, response) = try await Self.moriFetchData(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw MoriError.scrapeFailed("Bundle download returned HTTP \(http.statusCode)")
        }
        guard let text = String(data: data, encoding: .utf8),
              !text.isEmpty, text.contains("__MoriCoreScrapers") else {
            throw MoriError.scrapeFailed("Downloaded bundle failed validation")
        }
        return text
    }

    private func saveUpdatedBundle(text: String, version: String) throws {
        guard let cacheDir = Self.cachedBundleURL(context: context)?.deletingLastPathComponent(),
              let bundleFile = Self.cachedBundleURL(context: context),
              let prevFile = Self.cachedPrevBundleURL(context: context) else {
            throw MoriError.scrapeFailed("No cache directory")
        }
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: bundleFile.path) {
            try? FileManager.default.removeItem(at: prevFile)
            try FileManager.default.moveItem(at: bundleFile, to: prevFile)
        }
        try text.write(to: bundleFile, atomically: true, encoding: .utf8)
        context.preferences.set(version, forKey: Self.bundleVersionKey)
    }

    private func rollbackBundle(previousVersion: String) {
        guard let bundleFile = Self.cachedBundleURL(context: context),
              let prevFile = Self.cachedPrevBundleURL(context: context) else { return }
        try? FileManager.default.removeItem(at: bundleFile)
        if FileManager.default.fileExists(atPath: prevFile.path) {
            try? FileManager.default.moveItem(at: prevFile, to: bundleFile)
        }
        context.preferences.set(previousVersion, forKey: Self.bundleVersionKey)
        let (text, version, source) = Self.selectBundle(context: context)
        jsQueue.sync { self.loadEngine(bundleText: text, version: version, source: source) }
    }

    private func recordLastCheck() {
        let now = Date()
        stateLock.lock()
        _lastUpdateCheck = now
        stateLock.unlock()
        context.preferences.set(String(now.timeIntervalSince1970), forKey: Self.lastCheckKey)
    }

    /// Fire-and-forget update check on first resolve, only if the bundle
    /// was never checked. Never blocks resolve.
    private func maybeAutoUpdateCheck() {
        stateLock.lock()
        let shouldCheck = _lastUpdateCheck == nil && !_autoCheckStarted
        if shouldCheck { _autoCheckStarted = true }
        stateLock.unlock()
        guard shouldCheck else { return }
        Task { [weak self] in _ = await self?.checkForBundleUpdate() }
    }

    // MARK: Helpers

    /// Request timeout in seconds from `mori_request_timeout` (5–180,
    /// default 30 — same rule as the bundle's getRequestTimeout()).
    private func requestTimeoutSeconds() -> Double {
        if let raw = context.preferences.string(forKey: "mori_request_timeout"),
           let seconds = Int(raw), seconds >= 5, seconds <= 180 {
            return Double(seconds)
        }
        return 30
    }

    /// dataTask + checked continuation (same pattern as the template's
    /// URLSession+Compat fetchData; the async data(for:) API does not
    /// exist in swift-corelibs-foundation).
    private static func moriFetchData(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, let response else {
                    continuation.resume(throwing: MoriError.scrapeFailed("Empty response"))
                    return
                }
                continuation.resume(returning: (data, response))
            }
            task.resume()
        }
    }

    /// Numeric per-component version compare; "v" prefix tolerated.
    /// "4.7.0" < "4.8.1"; missing components count as 0.
    private static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let cleanL = lhs.hasPrefix("v") ? String(lhs.dropFirst()) : lhs
        let cleanR = rhs.hasPrefix("v") ? String(rhs.dropFirst()) : rhs
        let partsL = cleanL.split(separator: ".").map { Int($0) ?? 0 }
        let partsR = cleanR.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(partsL.count, partsR.count) {
            let a = index < partsL.count ? partsL[index] : 0
            let b = index < partsR.count ? partsR[index] : 0
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
        }
        return .orderedSame
    }

    private func logInfo(_ message: String) {
        context.logger.log(message, level: .info, tag: "MagicDD")
    }

    private func logWarn(_ message: String) {
        context.logger.log(message, level: .warn, tag: "MagicDD")
    }

    private func logError(_ message: String) {
        context.logger.log(message, level: .error, tag: "MagicDD")
    }
}

// MARK: - Scrape continuation box (exactly-once resume)

/// Holds a resolve continuation so the JS promise handlers and the
/// watchdog can each try to settle it, but only the first one wins.
private final class ScrapeContinuationBox {
    private let lock = NSLock()
    private var settled = false
    private let continuation: CheckedContinuation<Data, Error>

    init(continuation: CheckedContinuation<Data, Error>) {
        self.continuation = continuation
    }

    func succeed(_ data: Data) {
        settle { continuation.resume(returning: data) }
    }

    func fail(_ error: Error) {
        settle { continuation.resume(throwing: error) }
    }

    func timeout() {
        fail(MoriError.scrapeFailed("Scrape timed out"))
    }

    private func settle(_ action: () -> Void) {
        lock.lock()
        guard !settled else { lock.unlock(); return }
        settled = true
        lock.unlock()
        action()
    }
}

// MARK: - JS shim scripts

extension MoriCore {

    /// console.log/warn/error/info/debug -> __moriConsoleLog(level, text).
    static let consoleShimScript = """
        window.console = {
          log: function(){ __moriConsoleLog('info', Array.prototype.slice.call(arguments).map(function(a){ try { return typeof a === 'string' ? a : JSON.stringify(a); } catch(e){ return String(a); } }).join(' ')); },
          info: function(){ __moriConsoleLog('info', Array.prototype.slice.call(arguments).map(function(a){ try { return typeof a === 'string' ? a : JSON.stringify(a); } catch(e){ return String(a); } }).join(' ')); },
          warn: function(){ __moriConsoleLog('warn', Array.prototype.slice.call(arguments).map(function(a){ try { return typeof a === 'string' ? a : JSON.stringify(a); } catch(e){ return String(a); } }).join(' ')); },
          error: function(){ __moriConsoleLog('error', Array.prototype.slice.call(arguments).map(function(a){ try { return typeof a === 'string' ? a : JSON.stringify(a); } catch(e){ return String(a); } }).join(' ')); },
          debug: function(){ __moriConsoleLog('info', Array.prototype.slice.call(arguments).map(function(a){ try { return typeof a === 'string' ? a : JSON.stringify(a); } catch(e){ return String(a); } }).join(' ')); }
        };
        """

    /// localStorage backed by context.preferences via the native
    /// __moriPrefsGet/Set/Remove/Clear blocks. Empty string means
    /// "missing" (all Mori reads use || defaults or =="false" checks).
    static let localStorageShimScript = """
        window.localStorage = {
          getItem: function(k){ var v = __moriPrefsGet(String(k)); return (v === undefined || v === null || v === '') ? null : String(v); },
          setItem: function(k, v){ __moriPrefsSet(String(k), String(v)); },
          removeItem: function(k){ __moriPrefsRemove(String(k)); },
          clear: function(){ __moriPrefsClear(); },
          key: function(i){ return null; },
          length: 0
        };
        """

    /// fetch(url, init) -> Promise<Response-like>. The native leg
    /// __moriFetchNative(url, optionsJSON, callbackJSON) does the
    /// URLSession request and calls back with the bridge result JSON.
    static let fetchShimScript = """
        (function(){
          function MoriResponse(status, headers, body, url) {
            this.status = status;
            this.ok = status >= 200 && status < 300;
            this.url = url || '';
            var lower = {};
            Object.keys(headers || {}).forEach(function(k){ lower[String(k).toLowerCase()] = String(headers[k]); });
            this.headers = {
              get: function(n){ var v = lower[String(n).toLowerCase()]; return v === undefined ? null : v; },
              has: function(n){ return lower[String(n).toLowerCase()] !== undefined; },
              forEach: function(cb){ Object.keys(lower).forEach(function(k){ cb(lower[k], k); }); }
            };
            this._body = body || '';
          }
          MoriResponse.prototype.text = function(){ return Promise.resolve(this._body); };
          MoriResponse.prototype.json = function(){ var b = this._body; return Promise.resolve(JSON.parse(b)); };
          MoriResponse.prototype.arrayBuffer = function(){ return Promise.resolve(new ArrayBuffer(0)); };
          MoriResponse.prototype.clone = function(){ return this; };
          window.fetch = function(input, init) {
            var url = typeof input === 'string' ? input : (input && input.url) || String(input);
            init = init || {};
            return new Promise(function(resolve, reject){
              __moriFetchNative(url, JSON.stringify(init), function(resultJson){
                try {
                  var r = JSON.parse(resultJson);
                  if (!r || r.status === 0 || r.status === undefined) { reject(new Error((r && r.error) || 'Network error')); return; }
                  resolve(new MoriResponse(r.status, r.headers || {}, typeof r.data === 'string' ? r.data : JSON.stringify(r.data), r.url || url));
                } catch (e) { reject(e); }
              });
            });
          };
        })();
        """

    /// setTimeout/setInterval -> Swift DispatchWorkItem on the JS queue
    /// (JavaScriptCore provides no timers). Repeats re-schedule via
    /// fireTimer, so cancellation is a single dictionary removal.
    static let timerShimScript = """
        window.setTimeout = function(fn, ms){ return __moriSetTimeout(fn, Number(ms) || 0, false); };
        window.clearTimeout = function(id){ __moriClearTimer(Number(id) || 0); };
        window.setInterval = function(fn, ms){ return __moriSetTimeout(fn, Number(ms) || 0, true); };
        window.clearInterval = function(id){ __moriClearTimer(Number(id) || 0); };
        """

    // MARK: __moriDeps stub (ports of upstream public/js/utils/*)
    //
    // Sources, all read verbatim on 2026-12-03:
    //   shareLink.js: firstHttpUrl, parseShareText, identifyShare,
    //     captionPassword, existingPassword, normalizeLooseUrl
    //   urlUtils.js: extractCleanUrl, getCleanUrl, cleanUrl
    //   http.js: CHROME_UA, CHROME_DESKTOP_UA, CHROME_MOBILE_UA,
    //     SAFARI_MOBILE_UA, UA_PRESETS, getUserAgent,
    //     getCookiesFromHeaders, serializeData, decodeSnapSave,
    //     extractFinalUrl, truncate
    // media.js contributes nothing: its helpers need document/canvas.
    // A URL/URLSearchParams polyfill is installed first, only when the
    // engine lacks them (bare JSContext has neither). Minimal
    // AbortController/AbortSignal/FormData/DOMParser stubs keep fallback
    // paths from throwing ReferenceError; they are never on the hot path.

    static let moriDepsStubScript = #"""
        (function(){
          'use strict';
          // ---------- URLSearchParams polyfill (only if missing) ----------
          if (typeof URLSearchParams === 'undefined') {
            var MoriURLSearchParams = function(init) {
              this._pairs = [];
              var self = this;
              var add = function(k, v){ self._pairs.push([String(k), String(v)]); };
              if (typeof init === 'string') {
                var q = init.charAt(0) === '?' ? init.slice(1) : init;
                if (q) q.split('&').forEach(function(part){
                  if (!part) return;
                  var eq = part.indexOf('=');
                  var k = eq >= 0 ? part.slice(0, eq) : part;
                  var v = eq >= 0 ? part.slice(eq + 1) : '';
                  try { k = decodeURIComponent(k.replace(/\+/g, ' ')); } catch (e) {}
                  try { v = decodeURIComponent(v.replace(/\+/g, ' ')); } catch (e) {}
                  add(k, v);
                });
              } else if (init && typeof init === 'object') {
                if (Object.prototype.toString.call(init) === '[object Array]') {
                  init.forEach(function(p){ add(p[0], p[1]); });
                } else {
                  Object.keys(init).forEach(function(k){ add(k, init[k]); });
                }
              }
            };
            MoriURLSearchParams.prototype.get = function(name){ name = String(name); for (var i = 0; i < this._pairs.length; i++) { if (this._pairs[i][0] === name) return this._pairs[i][1]; } return null; };
            MoriURLSearchParams.prototype.getAll = function(name){ name = String(name); var out = []; for (var i = 0; i < this._pairs.length; i++) { if (this._pairs[i][0] === name) out.push(this._pairs[i][1]); } return out; };
            MoriURLSearchParams.prototype.has = function(name){ return this.get(name) !== null; };
            MoriURLSearchParams.prototype.set = function(name, value){
              name = String(name); value = String(value);
              var found = false, kept = [];
              for (var i = 0; i < this._pairs.length; i++) {
                if (this._pairs[i][0] === name) { if (!found) { kept.push([name, value]); found = true; } }
                else kept.push(this._pairs[i]);
              }
              if (!found) kept.push([name, value]);
              this._pairs = kept;
            };
            MoriURLSearchParams.prototype.append = function(name, value){ this._pairs.push([String(name), String(value)]); };
            MoriURLSearchParams.prototype.delete = function(name){
              name = String(name);
              this._pairs = this._pairs.filter(function(p){ return p[0] !== name; });
            };
            MoriURLSearchParams.prototype.toString = function(){
              return this._pairs.map(function(p){ return encodeURIComponent(p[0]) + '=' + encodeURIComponent(p[1]); }).join('&');
            };
            MoriURLSearchParams.prototype.forEach = function(cb, thisArg){
              for (var i = 0; i < this._pairs.length; i++) { cb.call(thisArg, this._pairs[i][1], this._pairs[i][0], this); }
            };
            window.URLSearchParams = MoriURLSearchParams;
          }
          // ---------- URL polyfill (only if missing) ----------
          if (typeof URL === 'undefined') {
            var MoriURL = function(url, base) {
              var input = String(url);
              if (base !== undefined && base !== null && !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(input)) {
                var b = new MoriURL(String(base));
                if (input.charAt(0) === '/') input = b.protocol + '//' + b.host + input;
                else { var path = b.pathname, slash = path.lastIndexOf('/'); input = b.protocol + '//' + b.host + path.slice(0, slash + 1) + input; }
              }
              var m = input.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:)?(\/\/([^\/?#]*))?([^?#]*)(\?[^#]*)?(#.*)?$/);
              if (!m) throw new TypeError('Invalid URL');
              this._protocol = (m[1] || 'https:').toLowerCase();
              var hostport = m[3] || '';
              var atIdx = hostport.lastIndexOf('@');
              if (atIdx >= 0) hostport = hostport.slice(atIdx + 1);
              this._host = hostport;
              this._hostname = hostport.split(':')[0];
              this._pathname = m[4] || '/';
              if (this._pathname.charAt(0) !== '/') this._pathname = '/' + this._pathname;
              this._search = m[5] || '';
              this._hash = m[6] || '';
              var self = this;
              this._params = new URLSearchParams(this._search);
              ['set', 'append', 'delete'].forEach(function(method){
                var orig = self._params[method];
                self._params[method] = function(){ var r = orig.apply(self._params, arguments); self._search = self._params.toString() ? '?' + self._params.toString() : ''; return r; };
              });
            };
            MoriURL.prototype._reparse = function(href){
              var fresh = new MoriURL(href);
              this._protocol = fresh._protocol; this._host = fresh._host; this._hostname = fresh._hostname;
              this._pathname = fresh._pathname; this._search = fresh._search; this._hash = fresh._hash;
              this._params = fresh._params;
            };
            Object.defineProperties(MoriURL.prototype, {
              href: { get: function(){ return this._protocol + '//' + this._host + this._pathname + this._search + this._hash; },
                      set: function(v){ this._reparse(String(v)); }, enumerable: true },
              protocol: { get: function(){ return this._protocol; }, set: function(v){ this._protocol = String(v); }, enumerable: true },
              host: { get: function(){ return this._host; }, set: function(v){ this._host = String(v); this._hostname = String(v).split(':')[0]; }, enumerable: true },
              hostname: { get: function(){ return this._hostname; }, set: function(v){ var port = this._host.split(':')[1]; this._hostname = String(v); this._host = port ? String(v) + ':' + port : String(v); }, enumerable: true },
              pathname: { get: function(){ return this._pathname; }, set: function(v){ this._pathname = String(v); }, enumerable: true },
              search: { get: function(){ return this._search; }, set: function(v){ v = String(v); if (v && v.charAt(0) !== '?') v = '?' + v; this._search = v; this._params = new URLSearchParams(v); }, enumerable: true },
              hash: { get: function(){ return this._hash; }, set: function(v){ this._hash = String(v); }, enumerable: true },
              origin: { get: function(){ return this._protocol + '//' + this._host; }, enumerable: true },
              searchParams: { get: function(){ return this._params; }, enumerable: true }
            });
            window.URL = MoriURL;
          }
          // ---------- minimal stubs for fallback-only globals ----------
          if (typeof AbortController === 'undefined') {
            window.AbortController = function(){ this.signal = { aborted: false }; this.abort = function(){}; };
            window.AbortSignal = { timeout: function(){ return { aborted: false }; }, abort: function(){ return { aborted: true }; } };
          }
          if (typeof FormData === 'undefined') { window.FormData = function(){}; }
          if (typeof DOMParser === 'undefined') {
            var MoriDOMParser = function(){};
            MoriDOMParser.prototype.parseFromString = function(str, type){
              return { querySelector: function(){ return null; }, querySelectorAll: function(){ return []; },
                       getElementById: function(){ return null; }, getElementsByTagName: function(){ return []; },
                       documentElement: null, body: null, title: '' };
            };
            window.DOMParser = MoriDOMParser;
          }
          // ---------- shareLink.js (verbatim logic, imports inlined) ----------
          var TRAILING_PUNCT = /[。，,；;）】、！？…」』)\]\}"']+$/u;
          var TEXT_PASSWORD = /(?:提取码|访问码|密码|pwd)\s*[：:]\s*([A-Za-z0-9]{3,8})/i;
          var PASSWORD_PARAM = /^(?:pwd|pass|passcode|password)$/i;
          function firstHttpUrl(text) {
            if (!text || typeof text !== "string") return "";
            var match = text.match(/https?:\/\/[^\s]+/i);
            if (!match) return "";
            var url = match[0].replace(/[\u200B-\u200D\uFEFF]/g, "");
            var previous = "";
            while (url && url !== previous) { previous = url; url = url.replace(TRAILING_PUNCT, ""); }
            return url;
          }
          function captionPassword(text, url) {
            var at = text.indexOf(url);
            if (at < 0) { var m = text.match(TEXT_PASSWORD); return m ? m[1] : ""; }
            var afterRaw = text.slice(at + url.length);
            var nextUrl = afterRaw.search(/https?:\/\//i);
            var after = afterRaw.slice(0, nextUrl >= 0 ? Math.min(nextUrl, 80) : 80);
            var before = text.slice(Math.max(0, at - 40), at);

            var afterMatch = after.match(TEXT_PASSWORD);
            if (afterMatch) return afterMatch[1];
            var beforeMatch = before.match(TEXT_PASSWORD);
            return beforeMatch ? beforeMatch[1] : "";
          }
          function existingPassword(urlObject) {
            var found = "";
            urlObject.searchParams.forEach(function(value, key){ if (!found && PASSWORD_PARAM.test(key)) found = value; });
            return found.replace(TRAILING_PUNCT, "");
          }
          function identifyShare(host, rawUrl) {
            var match = rawUrl.match(/115(?:cdn|rc)?\.com\/(sw[A-Za-z0-9]{8,})-([A-Za-z0-9]{4,8})/i);
            if (match) return { platform: "115", shareId: match[1], pathPassword: match[2], passwordParam: null };
            match = rawUrl.match(/115(?:cdn|rc)?\.com\/s\/(sw[A-Za-z0-9]+)/i);
            if (match) return { platform: "115", shareId: match[1], pathPassword: "", passwordParam: "password" };
            var rules = [
              { platform: "quark", host: /(^|\.)pan\.quark\.cn$/i, id: /\/s\/([A-Za-z0-9]+)/i, passwordParam: "pwd" },
              { platform: "uc", host: /(^|\.)drive\.uc\.cn$/i, id: /\/s\/([A-Za-z0-9]+)/i, passwordParam: "pwd" },
              { platform: "xunlei", host: /(^|\.)pan\.xunlei\.com$/i, id: /\/s\/([A-Za-z0-9_-]+)/i, passwordParam: "pwd" },
              { platform: "baidu", host: /(^|\.)pan\.baidu\.com$/i, id: /\/s\/(1[A-Za-z0-9_-]+)/i, passwordParam: "pwd" },
              { platform: "139", host: /(^|\.)yun\.139\.com$/i, id: /\/w\/i\/([A-Za-z0-9_-]+)/i, passwordParam: "pwd" },
              { platform: "guangya", host: /(^|\.)guangyapan\.com$/i, id: /\/s\/([A-Za-z0-9_-]+)/i, passwordParam: "pwd" },
              { platform: "aliyun", host: /(^|\.)(?:alipan|aliyundrive)\.com$/i, id: /\/s\/([A-Za-z0-9]+)/i, passwordParam: "pwd" }
            ];
            for (var i = 0; i < rules.length; i++) {
              var rule = rules[i];
              if (!rule.host.test(host)) continue;
              var idMatch = rawUrl.match(rule.id);
              if (!idMatch) return null;
              return { platform: rule.platform, shareId: idMatch[1], pathPassword: "", passwordParam: rule.passwordParam };
            }
            if (/(^|\.)ilanzou\.(?:com|net|org|cn)$/i.test(host)) {
              var lz = rawUrl.match(/\/s\/([A-Za-z0-9_-]+)/i);
              if (!lz) return null;
              return { platform: "ilanzou", shareId: lz[1], pathPassword: "", passwordParam: "pwd" };
            }
            if (/(^|\.)(?:lanzou[a-z0-9-]*|lan[zs]o[ux])\.(?:com|net|org|cn)$/i.test(host)) {
              var pathname = "";
              try { pathname = new URL(rawUrl).pathname; } catch (e) { pathname = ""; }
              var lz2 = pathname.match(/\/([A-Za-z0-9]+)\/?$/i);
              if (!lz2) return null;
              return { platform: "lanzou", shareId: lz2[1], pathPassword: "", passwordParam: "pwd" };
            }
            if (/(^|\.)123(?:865|pan|684|912)\.(?:com|cn)$/i.test(host)) {
              var m123 = rawUrl.match(/\/s\/([A-Za-z0-9]+-[A-Za-z0-9]+)/i);
              if (m123) return { platform: "123", shareId: m123[1], pathPassword: "", passwordParam: "pwd" };
            }
            if (/(^|\.)share\.123pan\.cn$/i.test(host)) {
              var sp = rawUrl.match(/\/123pan\/([A-Za-z0-9-]+)/i);
              if (sp) return { platform: "123", shareId: sp[1], pathPassword: "", passwordParam: "pwd" };
            }
            if (/123pan/i.test(host)) {
              var sk = rawUrl.match(/[?&]sk=([A-Za-z0-9-]+)/i);
              if (sk) return { platform: "123", shareId: sk[1], pathPassword: "", passwordParam: "pwd" };
            }
            return null;
          }
          function parseShareText(text) {
            if (!text || typeof text !== "string") return null;
            var rawUrl = firstHttpUrl(text);
            if (!rawUrl) return null;
            var parsed;
            try { parsed = new URL(rawUrl); } catch (e) { return null; }
            var host = parsed.hostname.toLowerCase();
            var identified = identifyShare(host, rawUrl);
            if (!identified) return null;
            var captionCode = captionPassword(text, rawUrl);
            var password = identified.pathPassword || "";
            if (!password) {
              password = existingPassword(parsed);
              if (!password && captionCode && identified.passwordParam) {
                password = captionCode;
                parsed.searchParams.set(identified.passwordParam, captionCode);
              }
            }
            return { platform: identified.platform, shareId: identified.shareId, password: password, url: parsed.href.replace(/\/$/, "") };
          }
          function normalizeLooseUrl(text) {
            if (!text || typeof text !== "string") return "";
            var share = parseShareText(text);
            if (share) return share.url;
            return firstHttpUrl(text);
          }
          // ---------- urlUtils.js (verbatim logic) ----------
          function extractCleanUrl(text) {
            if (!text || typeof text !== "string") return "";
            var share = parseShareText(text);
            if (share) return share.url;
            var first = firstHttpUrl(text);
            var clean = first || text.trim();
            if (!clean) return "";
            if (!clean.startsWith("http://") && !clean.startsWith("https://")) clean = "https://" + clean;
            return cleanUrl(clean);
          }
          function getCleanUrl(text) { return extractCleanUrl(text); }
          function cleanUrl(url) {
            if (!url) return "";
            try {
              var u = new URL(url);
              var trackerParams = ["igsh", "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "s", "t", "si", "feature"];
              trackerParams.forEach(function(p){ u.searchParams.delete(p); });
              if (u.hostname.includes("tiktok.com") || u.hostname.includes("tt.site")) {
                u.search = "";
              } else if (u.hostname.includes("youtube.com") || u.hostname.includes("youtu.be")) {
                var shortsMatch = u.pathname.match(/\/shorts\/([^"&?/\s]{11})/i);
                if (shortsMatch) return "https://www.youtube.com/watch?v=" + shortsMatch[1];
                if (u.hostname.includes("youtube.com") && u.searchParams.has("v")) {
                  var v = u.searchParams.get("v");
                  u.search = "";
                  u.searchParams.set("v", v);
                }
              } else if (u.hostname.includes("xiaohongshu.com") || u.hostname.includes("rednote.com") || u.hostname.includes("xhslink.com") || u.hostname.includes("xhslink.cn")) {
                // Keep xsec_token for Xiaohongshu / RedNote security validation
              } else if (u.hostname.includes("bilibili.com") || u.hostname.includes("bilibili.tv")) {
                var part = u.searchParams.get("p");
                u.search = "";
                if (part) u.searchParams.set("p", part);
              } else if (u.hostname.includes("terabox") || u.hostname.includes("1024tera") || u.hostname.includes("nephobox") || u.hostname.includes("4funbox") || u.hostname.includes("mirrobox") || u.hostname.includes("momerybox") || u.hostname.includes("tibibox")) {
                // Keep query parameters (e.g. surl) for TeraBox
              } else if (!u.hostname.includes("facebook.com")) {
                if (!u.searchParams.has("id") && !u.searchParams.has("story_fbid")) u.search = "";
              }
              return u.href.replace(/\/$/, "");
            } catch (e) {
              return url.split("?")[0].replace(/\/$/, "");
            }
          }
          // ---------- http.js (verbatim values + logic) ----------
          var CHROME_DESKTOP_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36";
          var CHROME_MOBILE_UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";
          var CHROME_UA = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/116.0.0.0 Mobile Safari/537.36";
          var UA_PRESETS = { default: CHROME_UA, chrome: CHROME_UA, safari: CHROME_MOBILE_UA, desktop: CHROME_DESKTOP_UA };
          var SAFARI_MOBILE_UA = UA_PRESETS.safari;
          function getUserAgent() {
            var mode = localStorage.getItem("mori_user_agent") || "default";
            return UA_PRESETS[mode] || UA_PRESETS.default;
          }
          function getCookiesFromHeaders(headers) {
            var raw = headers["Set-Cookie"] || headers["set-cookie"] || "";
            if (!raw) return "";
            if (Array.isArray(raw)) return raw.map(function(c){ return c.split(";")[0]; }).join("; ");
            return raw.split(/,(?=\s*[^;,=]+=[^;]*)/).map(function(c){ return c.trim().split(";")[0]; }).filter(function(c){ return c && c.includes("="); }).join("; ");
          }
          function serializeData(obj) {
            return Object.keys(obj).map(function(key){ return encodeURIComponent(key) + "=" + encodeURIComponent(obj[key]); }).join("&");
          }
          function decodeSnapSave(data) {
            try {
              var regex = /eval\(function\(h,u,n,t,e,r\)\{.*?\}\(\"(.*?)\",(\d+),\"(.*?)\",(\d+),(\d+),(\d+)\)\)/;
              var match = data.match(regex);
              if (match) {
                var h = match[1], u = parseInt(match[2]), n = match[3], t = parseInt(match[4]), e = parseInt(match[5]);
                var delimiter = n[e], parts = h.split(delimiter);
                var decoded = "";
                for (var _i = 0; _i < parts.length; _i++) {
                  var s = parts[_i];
                  if (s === "") continue;
                  var val = 0;
                  for (var j = 0; j < s.length; j++) val += n.indexOf(s[j]) * Math.pow(e, s.length - 1 - j);
                  decoded += String.fromCharCode(val - t);
                }
                return decodeURIComponent(escape(decoded));
              }
              return data;
            } catch (err) { return data; }
          }
          function extractFinalUrl(input) {
            if (!input) return null;
            var raw = input.trim().replace(/^["'\\]+|["'\\]+$/g, ""), isRender = false;
            if (raw.includes("get_progressApi") || raw.includes("get_progress")) {
              isRender = true;
              var tokenMatch = raw.match(/token=([^&'"]+)/);
              if (tokenMatch) raw = tokenMatch[1];
            }
            if (raw.includes(".") && !raw.startsWith("http")) {
              try {
                var payloadPart = raw.split(".")[1];
                if (payloadPart) {
                  var payload = JSON.parse(atob(payloadPart));
                  if (payload.video_url) return { url: payload.video_url, isRender: true };
                  if (payload.url) return { url: payload.url, isRender: false };
                }
              } catch (e) {}
            }
            if (raw.startsWith("//")) return { url: "https:" + raw, isRender: isRender };
            if (raw.startsWith("/")) return { url: "https://snapsave.app" + raw, isRender: isRender };
            return { url: raw, isRender: isRender };
          }
          function truncate(str, num) {
            if (!str) return "";
            num = num || 80;
            return str.length > num ? str.slice(0, num) + "..." : str;
          }
          // ---------- CapacitorHttp safety net (bundle prefers MoriMainBridge) ----------
          var CapacitorHttp = {
            request: function(options) {
              options = options || {};
              var url = options.url || "";
              if (options.params) {
                var qs = new URLSearchParams(options.params).toString();
                if (qs) url += (url.indexOf("?") >= 0 ? "&" : "?") + qs;
              }
              return window.fetch(url, { method: options.method || "GET", headers: options.headers || {}, body: options.data }).then(function(res){
                return res.text().then(function(body){
                  var headers = {};
                  try { res.headers.forEach(function(v, k){ headers[k] = v; }); } catch (e) {}
                  return { status: res.status, headers: headers, data: body, url: res.url || url };
                });
              });
            },
            get: function(o){ o = o || {}; o.method = "GET"; return this.request(o); },
            post: function(o){ o = o || {}; o.method = "POST"; return this.request(o); },
            put: function(o){ o = o || {}; o.method = "PUT"; return this.request(o); },
            delete: function(o){ o = o || {}; o.method = "DELETE"; return this.request(o); },
            patch: function(o){ o = o || {}; o.method = "PATCH"; return this.request(o); }
          };
          // ---------- the stub the bundle imports ----------
          window.__moriDeps = {
            utils: { getUserAgent: getUserAgent, CHROME_UA: CHROME_UA, CHROME_DESKTOP_UA: CHROME_DESKTOP_UA, CHROME_MOBILE_UA: CHROME_MOBILE_UA, SAFARI_MOBILE_UA: SAFARI_MOBILE_UA, UA_PRESETS: UA_PRESETS, serializeData: serializeData, getCookiesFromHeaders: getCookiesFromHeaders, decodeSnapSave: decodeSnapSave, extractFinalUrl: extractFinalUrl, cleanUrl: cleanUrl, truncate: truncate, CapacitorHttp: CapacitorHttp },
            urlUtils: { getCleanUrl: getCleanUrl, extractCleanUrl: extractCleanUrl, cleanUrl: cleanUrl, normalizeLooseUrl: normalizeLooseUrl },
            core: {}
          };
        })();
        """#
}
