import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Models
//
// Pure-Swift data model for the MagicDD (魔力) Gnoix plugin, mirroring the
// shapes the Mori scraper bundle (`window.__MoriCoreScrapers`, coflyn/Mori)
// actually returns. See BUILD_SPEC.md for the verified engine facts.
//
// Mori result shape (defensive: every field may be missing/empty):
//   {title, author, thumbnail, type: "video"|"image"|"audio",
//    downloads: DownloadItem[], sourceUrl}
// DownloadItem:
//   {type: "MP4"|"MP3"|"PHOTO"|"IMAGE"|"720p"|... (free-form label),
//    quality?, url, thumbnail?, headers?: {[k]: string}, isMirror?}

/// What kind of media a scrape result holds.
public enum MediaKind: String, Codable, Hashable, Sendable {
    case video
    case image
    case audio
    /// Anything the bundle returns that is not one of the three known kinds.
    case unknown

    /// Lenient parser: unknown strings become `.unknown` instead of failing.
    public init(parsing rawValue: String) {
        switch rawValue.lowercased() {
        case "video": self = .video
        case "image": self = .image
        case "audio": self = .audio
        default: self = .unknown
        }
    }
}

/// One downloadable media file. Mori concept: one entry of `result.downloads`.
public struct MediaItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url }

    /// Free-form label from the bundle, e.g. "MP4", "MP3", "PHOTO", "720p".
    public let type: String
    /// Optional quality string, e.g. "720p", "128kbps".
    public let quality: String?
    /// Direct media URL.
    public let url: String
    public let thumbnail: String?
    /// Extra request headers (often Referer/Cookie) that MUST be sent with
    /// the download request when present.
    public let headers: [String: String]
    public let isMirror: Bool

    public var urlValue: URL? { URL(string: url) }

    public init(
        type: String,
        quality: String? = nil,
        url: String,
        thumbnail: String? = nil,
        headers: [String: String] = [:],
        isMirror: Bool = false
    ) {
        self.type = type
        self.quality = quality
        self.url = url
        self.thumbnail = thumbnail
        self.headers = headers
        self.isMirror = isMirror
    }
}

/// A resolved scrape result. Mori concept: the `result` of a success
/// envelope `{status: true, result: {...}}`.
public struct ScrapeResult: Identifiable, Hashable, Codable, Sendable {
    public var id: String { sourceUrl }

    public let title: String
    public let author: String
    /// Thumbnail URL, or a `data:` URI — kept as-is either way.
    public let thumbnail: String
    public let type: MediaKind
    /// Downloadable items, deduplicated by URL (see ScrapeParsing).
    public let downloads: [MediaItem]
    public let sourceUrl: String

    public var thumbnailURL: URL? {
        guard !thumbnail.isEmpty else { return nil }
        return URL(string: thumbnail)
    }

    public var sourceURL: URL? { URL(string: sourceUrl) }

    /// True when there is at least one downloadable item.
    public var hasMedia: Bool { !downloads.isEmpty }

    public init(
        title: String = "",
        author: String = "",
        thumbnail: String = "",
        type: MediaKind = .unknown,
        downloads: [MediaItem] = [],
        sourceUrl: String = ""
    ) {
        self.title = title
        self.author = author
        self.thumbnail = thumbnail
        self.type = type
        self.downloads = downloads
        self.sourceUrl = sourceUrl
    }
}

// MARK: - Platforms

/// The 18 platforms Mori's bundle can scrape. Each case knows its display
/// name, the `__MoriCoreScrapers` function to call, and the host suffixes
/// that identify it (a URL matches when its host equals a listed host or
/// ends with `.` + that host, so `www.` / subdomains are covered).
public enum MoriPlatform: String, CaseIterable, Hashable, Codable, Sendable {
    case tikTok
    case youTube
    case instagram
    case twitter
    case spotify
    case bilibili
    case pixiv
    case redNote
    case douyin
    case threads
    case pinterest
    case appleMusic
    case facebook
    case bandcamp
    case reddit
    case teraBox
    case soundCloud
    case weibo

    /// Human-readable name shown in the UI.
    public var displayName: String {
        switch self {
        case .tikTok: return "TikTok"
        case .youTube: return "YouTube"
        case .instagram: return "Instagram"
        case .twitter: return "X (Twitter)"
        case .spotify: return "Spotify"
        case .bilibili: return "Bilibili"
        case .pixiv: return "Pixiv"
        case .redNote: return "RedNote (小红书)"
        case .douyin: return "Douyin (抖音)"
        case .threads: return "Threads"
        case .pinterest: return "Pinterest"
        case .appleMusic: return "Apple Music"
        case .facebook: return "Facebook"
        case .bandcamp: return "Bandcamp"
        case .reddit: return "Reddit"
        case .teraBox: return "TeraBox"
        case .soundCloud: return "SoundCloud"
        case .weibo: return "Weibo (微博)"
        }
    }

    /// The `window.__MoriCoreScrapers` function name for this platform.
    /// Every scrape function takes ONE argument: the URL string.
    public var scrapeFunctionName: String {
        switch self {
        case .tikTok: return "scrapeTikTok"
        case .youTube: return "scrapeYouTube"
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

    /// Host suffixes that identify this platform (see enum doc comment).
    public var hosts: [String] {
        switch self {
        case .tikTok: return ["tiktok.com", "vt.tiktok.com", "vm.tiktok.com"]
        case .youTube: return ["youtube.com", "youtu.be", "music.youtube.com"]
        case .instagram: return ["instagram.com"]
        case .twitter: return ["twitter.com", "x.com"]
        case .spotify: return ["spotify.com"]
        case .bilibili: return ["bilibili.com", "b23.tv", "bilibili.tv"]
        case .pixiv: return ["pixiv.net"]
        case .redNote: return ["xiaohongshu.com", "rednote.com", "xhslink.com"]
        case .douyin: return ["douyin.com", "v.douyin.com"]
        case .threads: return ["threads.net"]
        case .pinterest: return ["pinterest.com", "pin.it"]
        case .appleMusic: return ["music.apple.com"]
        case .facebook: return ["facebook.com", "fb.watch"]
        case .bandcamp: return ["bandcamp.com"]
        case .reddit: return ["reddit.com", "redd.it"]
        case .teraBox: return ["terabox.com", "1024tera.com", "mirrobox.com", "1024terabox.com", "teraboxapp.com"]
        case .soundCloud: return ["soundcloud.com"]
        case .weibo: return ["weibo.com"]
        }
    }

    /// True when `host` (already lowercased) belongs to this platform.
    public func matches(host: String) -> Bool {
        hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

// MARK: - Errors

/// Errors from the Mori scraper engine (v1 used these via `MoriCore`;
/// v2 hosts Mori's web app, which surfaces its own errors — this type is
/// kept with MagicDDCore's parsing helpers).
public enum MoriError: Error, LocalizedError, Equatable, Sendable {
    /// The URL is not on any platform Mori can scrape.
    case unsupportedPlatform
    /// The scraper itself failed; carries the scraper's own message.
    case scrapeFailed(String)
    /// The scrape succeeded but returned no downloadable media.
    case noMedia
    /// The JS engine / bundle is not loaded yet.
    case engineNotReady(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "This link is not from a supported platform"
        case .scrapeFailed(let message):
            return "Scrape failed: \(message)"
        case .noMedia:
            return "No downloadable media found"
        case .engineNotReady(let detail):
            return "Scraper engine not ready: \(detail)"
        }
    }
}

// MARK: - Bundle source / update status

/// Where the currently loaded `bundle.js` came from.
public enum BundleSource: Hashable, Sendable {
    /// The copy shipped inside the plugin.
    case bundled
    /// A previously downloaded copy from the cache directory.
    case cached(String)
    /// A copy downloaded by an update check.
    case updated(String)

    /// The version string carried by the `.cached` / `.updated` cases.
    public var version: String? {
        switch self {
        case .bundled: return nil
        case .cached(let version), .updated(let version): return version
        }
    }
}

/// Outcome of a scraper bundle update check (v1 `MoriCore` API; kept
/// with MagicDDCore's version helpers).
public enum BundleUpdateStatus: Hashable, Sendable {
    /// The current bundle is already the newest release.
    case upToDate
    /// A newer bundle was downloaded and loaded; carries its version.
    case updated(String)
    /// The check failed; the current bundle is still in use.
    case failed(String)
}
