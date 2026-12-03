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
