import Foundation

// MARK: - Platform detection
//
// Maps a URL string to the Mori platform that can scrape it, using the
// host lists in `MoriPlatform.hosts` (BUILD_SPEC.md). Matching is by host
// suffix, so `www.youtube.com` matches `youtube.com` and any
// `*.bandcamp.com` subdomain matches `bandcamp.com`.

/// Detect which Mori platform can scrape `urlString`, or `nil` when the
/// URL is not from any supported platform.
///
/// Accepts URLs with or without a scheme (`www.tiktok.com/...` works);
/// anything that cannot be parsed as a URL returns `nil`.
public func supportedPlatform(for urlString: String) -> MoriPlatform? {
    let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard let url = url(from: trimmed), let host = url.host?.lowercased() else {
        return nil
    }
    return MoriPlatform.allCases.first { $0.matches(host: host) }
}

/// Parse a URL string, adding an `https://` scheme when none is present.
private func url(from string: String) -> URL? {
    if let url = URL(string: string), url.scheme != nil, url.host != nil {
        return url
    }
    // No scheme (e.g. "www.tiktok.com/@user/video/1"): try https://.
    if let url = URL(string: "https://" + string), url.host != nil {
        return url
    }
    return nil
}
