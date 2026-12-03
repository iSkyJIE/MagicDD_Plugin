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
