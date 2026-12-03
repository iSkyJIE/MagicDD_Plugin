import Foundation

// MARK: - Filename sanitizer
//
// Same behaviour as the template's `FilenameSanitizer` (YTDLPCore): illegal
// characters are replaced, leading/trailing dots and spaces are stripped,
// the result is length-capped, and a name that collapses to nothing (empty
// or underscores-only) becomes `"video"`. The extension is always
// preserved separately, never sanitized away.

public enum FilenameSanitizer {

    /// Characters filesystems refuse in a file name.
    private static let illegalCharacters = CharacterSet(charactersIn: "/\\:*?\"<>|")
        .union(.controlCharacters)

    /// Sanitise one path component. Never returns an empty string.
    public static func sanitize(_ name: String) -> String {
        var result = name
            .components(separatedBy: illegalCharacters)
            .joined(separator: "_")

        // Collapse runs of underscores left by consecutive illegal chars.
        while result.contains("__") {
            result = result.replacingOccurrences(of: "__", with: "_")
        }

        // Strip leading/trailing dots and spaces (hidden files and
        // trailing-dot names are invalid on some filesystems).
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        // Cap at 200 characters so title + id + ext stays well under the
        // 255-byte APFS component limit even with multi-byte characters.
        if result.count > 200 {
            result = String(result.prefix(200))
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        }

        // A name made only of illegal characters (e.g. "///") collapses
        // to "_" — treat that as empty, like an empty name.
        if result.isEmpty || result.trimmingCharacters(in: CharacterSet(charactersIn: "_")).isEmpty {
            return "video"
        }

        return result
    }

    /// File extension for a media item: the extension in its URL when it
    /// has one, otherwise inferred from its type label (`MP4` → `mp4`,
    /// `MP3` → `mp3`, `PHOTO`/`IMAGE` → `jpg`, anything else → `mp4`).
    public static func fileExtension(for item: MediaItem) -> String {
        if let url = URL(string: item.url) {
            let ext = url.pathExtension.lowercased()
            if !ext.isEmpty { return ext }
        }
        switch item.type.uppercased() {
        case "MP3", "AUDIO":
            return "mp3"
        case "PHOTO", "IMAGE":
            return "jpg"
        default:
            return "mp4"
        }
    }

    /// `"<sanitized title>.<ext>"` for a scrape result + chosen item.
    public static func filename(for result: ScrapeResult, item: MediaItem) -> String {
        let title = sanitize(result.title)
        return "\(title).\(fileExtension(for: item))"
    }

    /// `"<sanitized title>-<sanitized id>.<ext>"`, the template's
    /// `%(title)s-%(id)s.%(ext)s` shape, for callers that have an id.
    public static func filename(title: String, id: String, item: MediaItem) -> String {
        "\(sanitize(title))-\(sanitize(id)).\(fileExtension(for: item))"
    }
}
